package hooks

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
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
