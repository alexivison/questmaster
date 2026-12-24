//go:build linux || darwin

package claudeusage

import (
	"bufio"
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
)

const (
	fakeModeEnv = "FAKE_CLAUDE_MODE"
	fakePIDEnv  = "FAKE_CLAUDE_PIDS"
)

// TestMain lets the test binary stand in for claude: with fakeModeEnv set, it
// answers on stdin and stdout as the mode says and exits.
func TestMain(m *testing.M) {
	if mode := os.Getenv(fakeModeEnv); mode != "" {
		fakeClaude(mode)
		os.Exit(0)
	}
	os.Exit(m.Run())
}

const fakeWindows = `{"rate_limits_available":true,"rate_limits":{` +
	`"five_hour":{"utilization":42,"resets_at":"2030-01-07T18:00:00+00:00","utilization_precise":41.6},` +
	`"seven_day":{"utilization":7,"resets_at":"2030-01-11T09:30:00.5+00:00"},"seven_day_opus":null}}`

func fakeClaude(mode string) {
	line, _ := bufio.NewReader(os.Stdin).ReadString('\n')
	if line != request {
		fmt.Fprintf(os.Stderr, "unexpected request %q", line)
		os.Exit(1)
	}
	reply := func(subtype, extra string) {
		fmt.Printf(`{"type":"control_response","response":{"subtype":%q,"request_id":%q,%s}}`+"\n", subtype, requestID, extra)
	}
	switch mode {
	case "windows":
		fmt.Println(`{"type":"system","subtype":"init"}`)
		reply("success", `"response":`+fakeWindows)
	case "inspect":
		cwd, _ := os.Getwd()
		if !slices.Equal(os.Args[1:], args) || os.Getenv("WANT_CWD") != cwd {
			os.Exit(1)
		}
		var kept []string
		for _, kv := range os.Environ() {
			key, _, _ := strings.Cut(kv, "=")
			if strings.HasPrefix(key, "QUESTMASTER_") || strings.HasPrefix(key, "TMUX") || strings.HasPrefix(key, "CLAUDE") {
				kept = append(kept, key)
			}
		}
		slices.Sort(kept)
		if strings.Join(kept, " ") != "CLAUDE_CODE_OAUTH_TOKEN CLAUDE_CONFIG_DIR" || os.Getenv("PATH") != "/example/bin" {
			os.Exit(1)
		}
		reply("success", `"response":`+fakeWindows)
	case "weekly only":
		reply("success", `"response":{"rate_limits":{"five_hour":{"utilization":3,"resets_at":null},"seven_day":{"utilization":7,"resets_at":"2030-01-11T09:00:00Z"}}}`)
	case "signed out":
		reply("success", `"response":{"rate_limits_available":false,"rate_limits":null}`)
	case "no windows":
		reply("success", `"response":{"rate_limits_available":true}`)
	case "another shape":
		reply("success", `"response":{"rate_limits":"none"}`)
	case "unsupported":
		reply("error", `"error":"Unsupported control request subtype: get_usage"`)
	case "other error":
		reply("error", `"error":"boom"`)
	case "silent":
		os.Exit(1)
	case "too much":
		fmt.Println(strings.Repeat("x", maxReplyBytes+1))
		reply("success", `"response":`+fakeWindows)
	case "hangs", "answers then hangs":
		// A child of its own that holds stdout, as a helper Claude started would.
		child := exec.Command("/bin/sleep", "60")
		child.Stdout = os.Stdout
		if err := child.Start(); err != nil {
			os.Exit(1)
		}
		pids := fmt.Sprintf("%d %d", os.Getpid(), child.Process.Pid)
		if err := os.WriteFile(os.Getenv(fakePIDEnv), []byte(pids), 0o600); err != nil {
			os.Exit(1)
		}
		if mode == "answers then hangs" {
			reply("success", `"response":`+fakeWindows)
		}
		time.Sleep(60 * time.Second)
	}
}

func fetchFake(t *testing.T, mode string, timeout time.Duration, env ...string) (string, error) {
	t.Helper()
	// A test binary built with -race can take seconds to start under load.
	if timeout == 0 {
		timeout = 30 * time.Second
	}
	reading, err := Fetch(context.Background(), Options{
		Binary:  os.Args[0],
		Path:    "/example/bin",
		Dir:     t.TempDir(),
		Env:     append([]string{fakeModeEnv + "=" + mode}, env...),
		Timeout: timeout,
	})
	var got []string
	if s := reading.FiveHour; s != nil {
		got = append(got, fmt.Sprintf("5h %v %d", s.UsedPercent, s.ResetsAt))
	}
	if s := reading.Weekly; s != nil {
		got = append(got, fmt.Sprintf("wk %v %d", s.UsedPercent, s.ResetsAt))
	}
	return strings.Join(got, ", "), err
}

func unix(value string) int64 {
	at, err := time.Parse(time.RFC3339, value)
	if err != nil {
		panic(err)
	}
	return at.Unix()
}

func TestFetchReadsTheReply(t *testing.T) {
	t.Parallel()
	both := fmt.Sprintf("5h 42 %d, wk 7 %d", unix("2030-01-07T18:00:00Z"), unix("2030-01-11T09:30:00Z"))
	cases := []struct {
		mode, want, wantErr string
	}{
		{mode: "windows", want: both},
		{mode: "weekly only", want: fmt.Sprintf("wk 7 %d", unix("2030-01-11T09:00:00Z"))},
		{mode: "signed out", wantErr: "claude has no plan usage to report; is it signed in to a plan?"},
		{mode: "no windows", wantErr: "claude reported no usage figures"},
		{mode: "another shape", wantErr: "claude's usage reply could not be read"},
		{mode: "unsupported", wantErr: "this claude cannot report usage; it may need an update"},
		{mode: "other error", wantErr: "claude could not read the usage"},
		{mode: "silent", wantErr: "claude exited without answering; it may need an update"},
		{mode: "too much", wantErr: "claude exited without answering; it may need an update"},
	}
	for _, tc := range cases {
		t.Run(tc.mode, func(t *testing.T) {
			t.Parallel()
			got, err := fetchFake(t, tc.mode, 0)
			if message := errorText(err); message != tc.wantErr || got != tc.want {
				t.Fatalf("got %q, error %q; want %q, error %q", got, message, tc.want, tc.wantErr)
			}
		})
	}
}

func errorText(err error) string {
	if err == nil {
		return ""
	}
	return err.Error()
}

func TestFetchChildIsNoSession(t *testing.T) {
	// The child's cwd is reported with symlinks resolved.
	dir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	// The child must see these only where the list says so.
	_, err = Fetch(context.Background(), Options{
		Binary: os.Args[0],
		Path:   "/example/bin",
		Dir:    dir,
		Env: []string{
			fakeModeEnv + "=inspect", "WANT_CWD=" + dir, "PATH=/usr/bin",
			"QUESTMASTER_SESSION=qm-demo", "QUESTMASTER_STATE_ROOT=/example/state", "TMUX=/tmp/example", "TMUX_PANE=%1",
			"CLAUDECODE=1", "CLAUDE_CODE_SESSION_ID=example", "CLAUDE_CODE_MESSAGING_SOCKET=/tmp/example.sock",
			"CLAUDE_CONFIG_DIR=/example/claude", "CLAUDE_CODE_OAUTH_TOKEN=example",
		},
		Timeout: 30 * time.Second,
	})
	if err != nil {
		t.Fatalf("fetch: %v", err)
	}
}

func TestFetchKillsAndReapsAChildThatStays(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		mode, wantErr string
		wantReading   bool
	}{
		{mode: "hangs", wantErr: "claude did not answer in 5s"},
		{mode: "answers then hangs", wantReading: true},
	} {
		t.Run(tc.mode, func(t *testing.T) {
			t.Parallel()
			pidFile := t.TempDir() + "/pids"
			got, err := fetchFake(t, tc.mode, 5*time.Second, fakePIDEnv+"="+pidFile)
			if errorText(err) != tc.wantErr || (got != "") != tc.wantReading {
				t.Fatalf("got %q, error %v", got, err)
			}
			data, err := os.ReadFile(pidFile)
			if err != nil {
				t.Fatalf("fake claude did not start: %v", err)
			}
			for i, field := range strings.Fields(string(data)) {
				pid, err := strconv.Atoi(field)
				if err != nil {
					t.Fatal(err)
				}
				// The child is reaped by Fetch; its own child once init takes it.
				deadline := time.Now().Add(5 * time.Second)
				for syscall.Kill(pid, 0) == nil && i > 0 && time.Now().Before(deadline) {
					time.Sleep(10 * time.Millisecond)
				}
				if err := syscall.Kill(pid, 0); err != syscall.ESRCH {
					t.Fatalf("process %d of %q is still there: %v", i, data, err)
				}
			}
		})
	}
}

func TestFetchReportsAClaudeThatCannotStart(t *testing.T) {
	t.Parallel()
	_, err := Fetch(context.Background(), Options{Binary: t.TempDir() + "/claude", Dir: t.TempDir()})
	if err == nil || !strings.HasPrefix(err.Error(), "claude could not be started: ") {
		t.Fatalf("error = %v", err)
	}
}
