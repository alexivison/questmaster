package hooks

import (
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func claudeEventEntries(t *testing.T, c *ClaudeInstaller, event string) []interface{} {
	t.Helper()
	hooks, _ := readSettings(t, c)["hooks"].(map[string]interface{})
	arr, _ := hooks[event].([]interface{})
	return arr
}

func TestClaudeEntrySupport(t *testing.T) {
	gated := claudeEntry{Since: claudeInterruptSince}
	for version, want := range map[string]claudeEventSupport{
		"2.1.334 (Claude Code)\n": claudeEventUnsupported,
		"2.0.999 (Claude Code)\n": claudeEventUnsupported,
		"2.1.335 (Claude Code)\n": claudeEventSupported,
		"2.2.0 (Claude Code)\n":   claudeEventSupported,
		"3.0.0":                   claudeEventSupported,
		"":                        claudeEventUnknown,
		"not a version":           claudeEventUnknown,
	} {
		if got := gated.support(version); got != want {
			t.Errorf("support(%q) = %v, want %v", version, got, want)
		}
	}
	if got := (claudeEntry{}).support(""); got != claudeEventSupported {
		t.Errorf("an ungated event = %v, want supported", got)
	}
}

// Claude opens a dialog at every start for a hook event it does not know, so Interrupt
// follows the installed version: added, removed, or left as it is when unknown.
func TestClaudeInterruptFollowsTheClaudeVersion(t *testing.T) {
	const old, current, unknown = "2.1.334 (Claude Code)", "2.1.356 (Claude Code)", ""
	for _, tc := range []struct {
		name    string
		before  string // version at an earlier install, "-" for none
		version string
		stale   bool // status before this install
		want    bool // Interrupt entry after it
	}{
		{"new", "-", current, true, true},
		{"old", "-", old, true, false},
		{"unknown", "-", unknown, true, false},
		{"upgraded Claude", old, current, true, true},
		{"downgraded Claude", current, old, true, false},
		{"unknown keeps it", current, unknown, false, true},
		{"unknown does not add it", old, unknown, false, false},
		{"still old", old, old, false, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			c := newTestClaudeInstaller(t)
			version := tc.before
			c.Version = func() string { return version }
			if tc.before != "-" {
				if err := c.Install(); err != nil {
					t.Fatal(err)
				}
			}
			version = tc.version
			if got := c.Status().Status; (got != StatusCurrent) != tc.stale {
				t.Errorf("status before = %v, want stale = %v", got, tc.stale)
			}
			if err := c.Install(); err != nil {
				t.Fatal(err)
			}
			if got := c.Status(); got.Status != StatusCurrent {
				t.Errorf("status after = %+v", got)
			}
			if got := commandPresent(claudeEventEntries(t, c, "Interrupt"), "questmaster-state.sh interrupted"); got != tc.want {
				t.Errorf("Interrupt installed = %v, want %v", got, tc.want)
			}
			if !commandPresent(claudeEventEntries(t, c, "StopFailure"), "questmaster-state.sh failed") {
				t.Error("StopFailure is not installed")
			}
			hooks, _ := readSettings(t, c)["hooks"].(map[string]interface{})
			if _, key := hooks["Interrupt"]; key != tc.want {
				t.Errorf("the Interrupt key is present = %v, want %v: the name alone opens the dialog", key, tc.want)
			}
		})
	}
}

// Settings from before these events, with the user's own hooks on them.
func TestClaudeTurnEndHooksUpgradeAndUninstall(t *testing.T) {
	c := newTestClaudeInstaller(t)
	c.Version = func() string { return "2.1.356 (Claude Code)" }
	if err := c.Install(); err != nil {
		t.Fatal(err)
	}
	settings := readSettings(t, c)
	hooks := settings["hooks"].(map[string]interface{})
	mine := []interface{}{map[string]interface{}{"hooks": []interface{}{map[string]interface{}{"type": "command", "command": "~/mine.sh"}}}}
	delete(hooks, "StopFailure")
	hooks["Interrupt"] = mine
	data, _ := json.MarshalIndent(settings, "", "  ")
	if err := os.WriteFile(c.settingsPath(), data, 0o644); err != nil {
		t.Fatal(err)
	}
	if got := c.Status().Status; got != StatusOutdated {
		t.Fatalf("status of an older install = %v", got)
	}
	if err := c.Install(); err != nil {
		t.Fatal(err)
	}
	if got := c.Status(); got.Status != StatusCurrent {
		t.Fatalf("status after the upgrade = %+v", got)
	}
	if got := claudeEventEntries(t, c, "Interrupt"); len(got) != 2 || !commandPresent(got, "~/mine.sh") {
		t.Fatalf("Interrupt = %v, want the user's hook and ours", got)
	}
	// An older Claude: ours goes, the user's stays.
	c.Version = func() string { return "2.1.334 (Claude Code)" }
	if err := c.Install(); err != nil {
		t.Fatal(err)
	}
	if got := claudeEventEntries(t, c, "Interrupt"); len(got) != 1 || !commandPresent(got, "~/mine.sh") {
		t.Fatalf("Interrupt = %v, want only the user's hook", got)
	}
	c.Version = func() string { return "2.1.356 (Claude Code)" }
	if err := c.Install(); err != nil {
		t.Fatal(err)
	}
	if err := c.Uninstall(); err != nil {
		t.Fatal(err)
	}
	left, _ := os.ReadFile(c.settingsPath())
	if strings.Contains(string(left), "questmaster-") || !strings.Contains(string(left), "~/mine.sh") {
		t.Fatalf("settings after uninstall:\n%s", left)
	}
}

func TestClaudeVersionRunsTheBinary(t *testing.T) {
	bin := filepath.Join(t.TempDir(), "claude")
	write := func(body string) {
		t.Helper()
		if err := os.WriteFile(bin, []byte("#!/bin/sh\n"+body+"\n"), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	write(`[ "$1" = --version ] && echo "2.1.400 (Claude Code)"`)
	if got := ClaudeVersion(bin); got != "2.1.400 (Claude Code)\n" {
		t.Errorf("version = %q", got)
	}
	write("echo 2.1.400; exit 1")
	for _, path := range []string{bin, "", filepath.Join(t.TempDir(), "missing")} {
		if got := ClaudeVersion(path); got != "" {
			t.Errorf("ClaudeVersion(%q) = %q, want unknown", path, got)
		}
	}
}

func TestCodexInterruptIsInstalledAndTrusted(t *testing.T) {
	c := newTestCodexInstaller(t)
	writeCodexConfig(t, c, true)
	if err := c.Install(); err != nil {
		t.Fatal(err)
	}
	if !slices.Contains(codexEvents, codexEntry{Event: "Interrupt", HookKey: "interrupt", Action: "interrupted"}) {
		t.Fatal("Interrupt is not a Codex event")
	}
	doc := readCodexHooks(t, c)
	delete(codexHookMap(t, doc), "Interrupt")
	writeCodexHooks(t, c, doc)
	if got := c.Status().Status; got != StatusOutdated {
		t.Fatalf("status with no Interrupt = %v", got)
	}
	if err := c.Install(); err != nil {
		t.Fatal(err)
	}
	if got := c.Status(); got.Status != StatusCurrent {
		t.Fatalf("status after the upgrade = %+v", got)
	}
	trusted := false
	for key, hash := range readCodexTrustState(t, c) {
		trusted = trusted || strings.HasSuffix(key, ":interrupt:0:0") && strings.HasPrefix(hash, "sha256:")
	}
	if !trusted {
		t.Fatal("the Interrupt hook has no trust entry")
	}
}
