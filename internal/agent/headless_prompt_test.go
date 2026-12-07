//go:build linux || darwin

package agent

import (
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

// shellHostileNote is instructions text the shell would mangle if the launch
// command quoted it wrongly: quotes of both kinds, a variable, a command
// substitution, a backslash, a blank line, non-ASCII text and a line ending
// with a space.
const shellHostileNote = "Don't use \"fmt.Println\" in services; run $HOME/bin/lint and `date`.\n\nPath C:\\temp\\x, naïve café 日本語 \nLast line."

// argvStubEnv names the file the test binary writes its arguments to when it is
// run as the stand-in for a binary a launch command execs.
const argvStubEnv = "QM_TEST_ARGV_OUT"

// TestMain makes this test binary the stand-in for the harness and launcher
// binaries a launch command execs. A script written during the test is not used:
// exec of a file another goroutine's fork still holds open for writing fails
// with ETXTBSY, which parallel tests make likely enough to show up on Linux.
func TestMain(m *testing.M) {
	if out := os.Getenv(argvStubEnv); out != "" {
		data := strings.Join(os.Args[1:], "\x00") + "\x00"
		if err := os.WriteFile(out, []byte(data), 0o600); err != nil {
			os.Exit(2)
		}
		os.Exit(0)
	}
	os.Exit(m.Run())
}

// runLaunchCommand runs a harness's launch command in a real shell, with the
// test binary standing in for each binary the command can exec, and returns the
// arguments of the one it reached. A headless launch execs the launcher; a TUI
// launch execs the harness binary (Claude, Pi) or the launcher (Codex).
func runLaunchCommand(t *testing.T, a Agent, opts CmdOpts) []string {
	t.Helper()
	out := filepath.Join(t.TempDir(), "argv")
	stub, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	opts.Binary, opts.LauncherBinary, opts.AgentPath = stub, stub, "/usr/bin:/bin"
	cmd := exec.CommandContext(t.Context(), "/bin/sh", "-c", a.BuildCmd(opts))
	cmd.Env = append(os.Environ(), argvStubEnv+"="+out)
	if output, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("launch command failed: %v\n%s", err, output)
	}
	data, err := os.ReadFile(out)
	if err != nil {
		t.Fatalf("launch command did not reach the stub: %v", err)
	}
	return strings.Split(strings.TrimSuffix(string(data), "\x00"), "\x00")
}

// systemPromptArgs returns the system prompt text the harness is handed in
// argv: every --append-system-prompt value for Claude and Pi, the
// developer_instructions override for Codex.
func systemPromptArgs(t *testing.T, harness string, argv []string) []string {
	t.Helper()
	var prompts []string
	for i := 0; i+1 < len(argv); i++ {
		switch {
		case harness != "codex" && argv[i] == "--append-system-prompt":
			prompts = append(prompts, argv[i+1])
		case harness == "codex" && argv[i] == "--config" && strings.HasPrefix(argv[i+1], "developer_instructions="):
			text, err := strconv.Unquote(strings.TrimPrefix(argv[i+1], "developer_instructions="))
			if err != nil {
				t.Fatalf("developer_instructions is not a quoted string: %v", err)
			}
			prompts = append(prompts, text)
		}
	}
	return prompts
}
