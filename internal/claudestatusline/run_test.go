//go:build linux || darwin

package claudestatusline

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
)

const input = `{"workspace":{"project_dir":"/nowhere"},"rate_limits":{"five_hour":{"used_percentage":44,"resets_at":4102444800},"seven_day":{"used_percentage":16,"resets_at":4102448400}}}`

// dirs makes a home, a config directory and a project, and points the process
// at them.
func dirs(t *testing.T) (config, project string) {
	t.Helper()
	config, project = t.TempDir(), t.TempDir()
	t.Setenv("HOME", t.TempDir())
	t.Setenv("CLAUDE_CONFIG_DIR", config)
	t.Setenv("CLAUDE_PROJECT_DIR", project)
	t.Setenv(runningEnv, "")
	return config, project
}

func writeSettings(t *testing.T, path, settings string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(settings), 0o600); err != nil {
		t.Fatal(err)
	}
}

func line(command string) string {
	data, _ := json.Marshal(map[string]any{"statusLine": map[string]any{"type": "command", "command": command}})
	return string(data)
}

func run(t *testing.T, stdin, root string) (string, string, int) {
	t.Helper()
	var stdout, stderr bytes.Buffer
	code := Run(strings.NewReader(stdin), &stdout, &stderr, root)
	return stdout.String(), stderr.String(), code
}

func TestRunRecordsAndPassesTheUsersLineThrough(t *testing.T) {
	config, _ := dirs(t)
	writeSettings(t, filepath.Join(config, "settings.json"), line(`cat; echo "warn" >&2; exit 3`))
	root := t.TempDir()

	stdout, stderr, code := run(t, input, root)

	if stdout != input || stderr != "warn\n" || code != 3 {
		t.Fatalf("stdout %q stderr %q code %d", stdout, stderr, code)
	}
	accounts, err := state.LoadUsageLimits(root)
	if err != nil {
		t.Fatal(err)
	}
	account := accounts[state.UsageAccountClaude]
	if account.FiveHour == nil || account.FiveHour.UsedPercent != 44 || account.Weekly == nil || account.Weekly.ResetsAt.Unix() != 4102448400 {
		t.Fatalf("account = %+v", account)
	}
}

func TestRunStaysSilentWhenRecordingFails(t *testing.T) {
	config, _ := dirs(t)
	writeSettings(t, filepath.Join(config, "settings.json"), line("echo mine"))
	blocked := filepath.Join(t.TempDir(), "file")
	writeSettings(t, blocked, "not a directory")

	stdout, stderr, code := run(t, input, blocked)

	if stdout != "mine\n" || stderr != "" || code != 0 {
		t.Fatalf("stdout %q stderr %q code %d", stdout, stderr, code)
	}
}

func TestRunToleratesInputItCannotRead(t *testing.T) {
	config, _ := dirs(t)
	writeSettings(t, filepath.Join(config, "settings.json"), line("cat"))
	for _, stdin := range []string{
		"not json",
		`{"rate_limits":null}`,
		`{"rate_limits":"later"}`,
		`{"rate_limits":{"five_hour":{"used_percentage":1}}}`,
		strings.Repeat("x", maxInputBytes+10),
	} {
		root := t.TempDir()
		stdout, _, code := run(t, stdin, root)
		if stdout != stdin || code != 0 {
			t.Fatalf("input %.40q: stdout %.40q code %d", stdin, stdout, code)
		}
		if accounts, _ := state.LoadUsageLimits(root); len(accounts) != 0 {
			t.Fatalf("input %.40q recorded %+v", stdin, accounts)
		}
	}
}

func TestRunPrintsNothingWithoutAUserLine(t *testing.T) {
	dirs(t)

	stdout, stderr, code := run(t, input, t.TempDir())

	if stdout != "" || stderr != "" || code != 0 {
		t.Fatalf("stdout %q stderr %q code %d", stdout, stderr, code)
	}
}

func TestRunNeverRunsItself(t *testing.T) {
	config, _ := dirs(t)
	writeSettings(t, filepath.Join(config, "settings.json"), line("echo mine"))
	t.Setenv(runningEnv, "1")

	stdout, _, code := run(t, input, t.TempDir())

	if stdout != "" || code != 0 {
		t.Fatalf("stdout %q code %d", stdout, code)
	}
}

func TestUserCommandFollowsSettingsPrecedence(t *testing.T) {
	config, _ := dirs(t)
	repoRoot := t.TempDir()
	// A linked worktree, whose local settings Claude keeps at the main checkout.
	worktree := filepath.Join(t.TempDir(), "wt")
	gitDir := filepath.Join(repoRoot, ".git", "worktrees", "wt")
	writeSettings(t, filepath.Join(gitDir, "commondir"), "../..\n")
	writeSettings(t, filepath.Join(worktree, ".git"), "gitdir: "+gitDir+"\n")

	steps := []struct {
		path, settings, want string
	}{
		{filepath.Join(config, "settings.json"), line("user"), "user"},
		{filepath.Join(worktree, ".claude", "settings.json"), line("project"), "project"},
		{filepath.Join(worktree, ".claude", "settings.json"), `{"model":"x"}`, "user"},
		{filepath.Join(worktree, ".claude", "settings.json"), `{broken`, "user"},
		{filepath.Join(worktree, ".claude", "settings.json"), line("project"), "project"},
		{filepath.Join(worktree, ".claude", "settings.local.json"), line("local"), "local"},
		{filepath.Join(repoRoot, ".claude", "settings.local.json"), line("main-checkout"), "main-checkout"},
		{filepath.Join(repoRoot, ".claude", "settings.local.json"), `{"statusLine":null}`, ""},
	}
	for _, step := range steps {
		writeSettings(t, step.path, step.settings)
		if got := userCommand(worktree); got != step.want {
			t.Fatalf("after %s = %q: command %q, want %q", step.path, step.settings, got, step.want)
		}
	}
}

func TestLaunchSettingKeepsTheUsersOtherFields(t *testing.T) {
	config, project := dirs(t)
	writeSettings(t, filepath.Join(config, "settings.json"),
		`{"statusLine":{"type":"command","command":"mine","padding":2,"refreshInterval":5}}`)

	got, err := json.Marshal(LaunchSetting(project, "/opt/it's/qm"))
	if err != nil {
		t.Fatal(err)
	}

	want := `{"command":"'/opt/it'\"'\"'s/qm' agent statusline","padding":2,"refreshInterval":5,"type":"command"}`
	if string(got) != want {
		t.Fatalf("setting = %s, want %s", got, want)
	}
}
