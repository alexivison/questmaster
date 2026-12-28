package hooks

import (
	"errors"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
)

func TestClaudeInstallsThePromptHook(t *testing.T) {
	t.Parallel()
	c := newTestClaudeInstaller(t)
	if err := c.Install(); err != nil {
		t.Fatal(err)
	}
	body, err := os.ReadFile(c.promptScriptPath())
	if err != nil || string(body) != RenderPromptScript("claude") {
		t.Fatalf("prompt script: %v", err)
	}
	hooks, _ := readSettings(t, c)["hooks"].(map[string]interface{})
	arr, _ := hooks["PermissionRequest"].([]interface{})
	if found, current := claudeBlockState(arr, claudeBlocks[1]); !found || !current {
		t.Fatalf("PermissionRequest = %v", arr)
	}
	if got := c.Status().Status; got != StatusCurrent {
		t.Fatalf("status = %v", got)
	}

	if err := os.Remove(c.promptScriptPath()); err != nil {
		t.Fatal(err)
	}
	if got := c.Status().Status; got != StatusOutdated {
		t.Fatalf("status without the script = %v", got)
	}
	if err := c.Uninstall(); err != nil {
		t.Fatal(err)
	}
	if hooks := readSettings(t, c)["hooks"]; hooks != nil {
		t.Fatalf("hooks left: %v", hooks)
	}
}

// runPromptScript runs the rendered prompt script as Claude does.
func runPromptScript(t *testing.T, session string, env ...string) (stdout, log string) {
	t.Helper()
	dir := t.TempDir()
	root := filepath.Join(dir, "state")
	script := filepath.Join(dir, claudePromptScriptName)
	if err := os.WriteFile(script, []byte(RenderPromptScript("claude")), 0o755); err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command("/bin/sh", script)
	cmd.Env = append([]string{"PATH=/usr/bin:/bin", "HOME=" + dir, "QUESTMASTER_STATE_ROOT=" + root, "QUESTMASTER_SESSION=" + session}, env...)
	cmd.Stdin = strings.NewReader(`{"tool_name":"AskUserQuestion"}`)
	out, err := cmd.Output()
	if err != nil {
		t.Fatalf("prompt script failed: %v", err)
	}
	data, err := os.ReadFile(filepath.Join(root, session, "hook-errors.log"))
	if err != nil && !os.IsNotExist(err) {
		t.Fatal(err)
	}
	return string(out), string(data)
}

func TestPromptScript(t *testing.T) {
	t.Parallel()
	bin := writeFakeBinary(t, `printf '%s ' "$@"; cat`)
	if out, log := runPromptScript(t, "", "QUESTMASTER_BIN="+bin); out != "" || log != "" {
		t.Errorf("outside a session: stdout %q, log %q", out, log)
	}
	if out, log := runPromptScript(t, "qm-prompttest"); out != "" || !strings.Contains(log, "binary not found") {
		t.Errorf("without a binary: stdout %q, log %q", out, log)
	}
	want := `hook --session qm-prompttest claude prompt {"tool_name":"AskUserQuestion"}`
	if out, _ := runPromptScript(t, "qm-prompttest", "QUESTMASTER_BIN="+bin); out != want {
		t.Errorf("stdout = %q, want %q", out, want)
	}
}

// Claude reads exit 2 as a denial, so no way the binary dies may reach it.
func TestPromptScriptNeverFails(t *testing.T) {
	t.Parallel()
	for name, body := range map[string]string{
		"a Go fatal error": "exit 2",
		"killed":           "kill -KILL $$",
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			out, log := runPromptScript(t, "qm-prompttest", "QUESTMASTER_BIN="+writeFakeBinary(t, body))
			if out != "" || !strings.Contains(log, "hook exited") {
				t.Errorf("stdout %q, log %q", out, log)
			}
		})
	}
}

// The script tells the hook which process to look for Claude above.
func TestPromptScriptNamesItsParent(t *testing.T) {
	t.Parallel()
	bin := writeFakeBinary(t, `printf %s "$QUESTMASTER_HOOK_PARENT"`)
	if out, _ := runPromptScript(t, "qm-prompttest", "QUESTMASTER_BIN="+bin); out != strconv.Itoa(os.Getpid()) {
		t.Errorf("parent = %q, want %d", out, os.Getpid())
	}
}

// promptScript starts the rendered script and leaves its stdin to the caller.
func promptScript(t *testing.T, session string, env ...string) (*exec.Cmd, io.WriteCloser) {
	t.Helper()
	dir := t.TempDir()
	script := filepath.Join(dir, claudePromptScriptName)
	if err := os.WriteFile(script, []byte(RenderPromptScript("claude")), 0o755); err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command("/bin/sh", script)
	cmd.Env = append([]string{"PATH=/usr/bin:/bin", "HOME=" + dir, "QUESTMASTER_STATE_ROOT=" + filepath.Join(dir, "state"), "QUESTMASTER_SESSION=" + session}, env...)
	stdin, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	return cmd, stdin
}

// The signal Claude ends a hook with reaches the process waiting, which is gone
// when the script is.
func TestPromptScriptForwardsSignals(t *testing.T) {
	t.Parallel()
	for _, sig := range []syscall.Signal{syscall.SIGTERM, syscall.SIGINT, syscall.SIGHUP, syscall.SIGQUIT} {
		t.Run(sig.String(), func(t *testing.T) {
			t.Parallel()
			dir := t.TempDir()
			ready, ended := filepath.Join(dir, "ready"), filepath.Join(dir, "ended")
			bin := writeFakeBinary(t, `trap 'echo yes > "`+ended+`"; exit 0' TERM
echo $$ > "`+ready+`.tmp"
mv "`+ready+`.tmp" "`+ready+`"
i=0
while [ $i -lt 200 ]; do sleep 0.05; i=$((i + 1)); done`)
			cmd, stdin := promptScript(t, "qm-prompttest", "QUESTMASTER_BIN="+bin)
			defer stdin.Close()
			var child int
			for deadline := time.Now().Add(10 * time.Second); child == 0; time.Sleep(5 * time.Millisecond) {
				if data, err := os.ReadFile(ready); err == nil {
					child, _ = strconv.Atoi(strings.TrimSpace(string(data)))
				}
				if time.Now().After(deadline) {
					t.Fatal("the hook did not start")
				}
			}
			if err := cmd.Process.Signal(sig); err != nil {
				t.Fatal(err)
			}
			done := make(chan error, 1)
			go func() { done <- cmd.Wait() }()
			select {
			case err := <-done:
				if err != nil {
					t.Fatalf("script: %v", err)
				}
			case <-time.After(10 * time.Second):
				t.Fatal("the script did not end")
			}
			if _, err := os.Stat(ended); err != nil {
				t.Error("the signal did not reach the hook")
			}
			if err := syscall.Kill(child, 0); !errors.Is(err, syscall.ESRCH) {
				t.Errorf("hook %d is still running: %v", child, err)
			}
		})
	}
}

// Input over the pipe's buffer is read even where the hook does nothing.
func TestPromptScriptDrainsInput(t *testing.T) {
	t.Parallel()
	for name, session := range map[string]string{"outside a session": "", "without a binary": "qm-prompttest"} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			cmd, stdin := promptScript(t, session)
			_, writeErr := stdin.Write(make([]byte, 1<<20))
			stdin.Close()
			if err := cmd.Wait(); err != nil || writeErr != nil {
				t.Errorf("wait: %v, write: %v", err, writeErr)
			}
		})
	}
}

// The hook is told its script's process: what orders the prompts, and what it
// must not outlive.
func TestPromptScriptNamesItself(t *testing.T) {
	t.Parallel()
	seen := filepath.Join(t.TempDir(), "seen")
	bin := writeFakeBinary(t, `printf '%s %s' "$QUESTMASTER_HOOK_SCRIPT" "$PPID" > "`+seen+`"`)
	cmd, stdin := promptScript(t, "qm-prompttest", "QUESTMASTER_BIN="+bin)
	stdin.Close()
	if err := cmd.Wait(); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(seen)
	if want := strconv.Itoa(cmd.Process.Pid); err != nil || string(data) != want+" "+want {
		t.Fatalf("seen %q, %v; want the script %s twice", data, err, want)
	}
}
