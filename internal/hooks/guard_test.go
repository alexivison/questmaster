package hooks

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func claudePreToolUse(t *testing.T, c *ClaudeInstaller) []interface{} {
	t.Helper()
	hooks, _ := readSettings(t, c)["hooks"].(map[string]interface{})
	arr, _ := hooks["PreToolUse"].([]interface{})
	return arr
}

func TestClaudeInstallWritesTheGuardScriptAndEntry(t *testing.T) {
	c := newTestClaudeInstaller(t)
	if err := c.Install(); err != nil {
		t.Fatal(err)
	}
	body, err := os.ReadFile(c.guardScriptPath())
	if err != nil || string(body) != RenderGuardScript("claude") {
		t.Fatalf("guard script body mismatch (err %v)", err)
	}
	if info, err := os.Stat(c.guardScriptPath()); err != nil || info.Mode()&0o111 == 0 {
		t.Fatalf("guard script is not executable (err %v)", err)
	}
	if !strings.Contains(string(body), "--agent claude") || strings.Contains(string(body), "__AGENT__") {
		t.Fatalf("guard script is not rendered for claude:\n%s", body)
	}

	var guard []map[string]interface{}
	for _, raw := range claudePreToolUse(t, c) {
		block, _ := raw.(map[string]interface{})
		inner, _ := block["hooks"].([]interface{})
		for _, ih := range inner {
			hook, _ := ih.(map[string]interface{})
			if cmd, _ := hook["command"].(string); strings.Contains(cmd, claudeGuardToken) {
				guard = append(guard, block)
				if cmd != "~/.claude/hooks/questmaster-guard.sh" || hook["timeout"] != float64(5) || hook["type"] != "command" {
					t.Errorf("guard hook = %+v", hook)
				}
				if _, async := hook["async"]; async {
					t.Error("the guard hook must be synchronous: its verdict decides the call")
				}
			}
		}
	}
	if len(guard) != 1 || guard[0]["matcher"] != "Bash|Read|Grep" {
		t.Fatalf("guard blocks = %+v, want one with matcher Bash|Read|Grep", guard)
	}
	// The state hook stays a separate no-matcher block.
	if n := len(questmasterInnerHooks(t, c, "PreToolUse")); n != 1 {
		t.Fatalf("state hooks under PreToolUse = %d, want 1", n)
	}
	if got := c.Status(); got.Status != StatusCurrent {
		t.Fatalf("status = %+v, want current", got)
	}
}

func TestClaudeInstallIsIdempotentWithTheGuard(t *testing.T) {
	c := newTestClaudeInstaller(t)
	if err := c.Install(); err != nil {
		t.Fatal(err)
	}
	before, _ := os.ReadFile(c.settingsPath())
	if err := c.Install(); err != nil {
		t.Fatal(err)
	}
	after, _ := os.ReadFile(c.settingsPath())
	if !bytes.Equal(before, after) {
		t.Fatalf("a second install changed settings.json:\n%s\n---\n%s", before, after)
	}
}

func TestClaudeStatusNeedsTheGuardScriptAndEntry(t *testing.T) {
	c := newTestClaudeInstaller(t)
	if err := c.Install(); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(c.guardScriptPath()); err != nil {
		t.Fatal(err)
	}
	if got := c.Status(); got.Status != StatusOutdated {
		t.Fatalf("status without the guard script = %+v, want outdated", got)
	}
	if err := c.Install(); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(c.guardScriptPath(), []byte("#!/bin/sh\necho '{}'\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	if got := c.Status(); got.Status != StatusOutdated {
		t.Fatalf("status with an edited guard script = %+v, want outdated", got)
	}
	if err := c.Install(); err != nil {
		t.Fatal(err)
	}
	if got := c.Status(); got.Status != StatusCurrent {
		t.Fatalf("status after reinstall = %+v, want current", got)
	}
}

// An install from before the guard has the state hooks only: status says so and
// install adds the guard without touching them.
func TestClaudeInstallAddsTheGuardToAnOlderInstall(t *testing.T) {
	c := newTestClaudeInstaller(t)
	if err := c.Install(); err != nil {
		t.Fatal(err)
	}
	settings := readSettings(t, c)
	hooks, _ := settings["hooks"].(map[string]interface{})
	hooks["PreToolUse"] = dropEntries(hooks["PreToolUse"].([]interface{}), claudeGuardToken)
	data, _ := json.MarshalIndent(settings, "", "  ")
	if err := os.WriteFile(c.settingsPath(), append(data, '\n'), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(c.guardScriptPath()); err != nil {
		t.Fatal(err)
	}
	if got := c.Status(); got.Status != StatusOutdated {
		t.Fatalf("status of a pre-guard install = %+v, want outdated", got)
	}
	if err := c.Install(); err != nil {
		t.Fatal(err)
	}
	if got := c.Status(); got.Status != StatusCurrent {
		t.Fatalf("status after install = %+v, want current", got)
	}
}

func TestClaudeStaleGuardEntryIsRewritten(t *testing.T) {
	for _, tc := range []struct {
		name string
		edit func(block, hook map[string]interface{})
	}{
		{"widened matcher", func(block, _ map[string]interface{}) { block["matcher"] = "Bash|Read|Grep|Write" }},
		{"lost matcher", func(block, _ map[string]interface{}) { delete(block, "matcher") }},
		{"old timeout", func(_, hook map[string]interface{}) { hook["timeout"] = float64(30) }},
		{"async", func(_, hook map[string]interface{}) { hook["async"] = true }},
		{"absolute path", func(_, hook map[string]interface{}) {
			hook["command"] = "/home/example/.claude/hooks/questmaster-guard.sh"
		}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			c := newTestClaudeInstaller(t)
			if err := c.Install(); err != nil {
				t.Fatal(err)
			}
			settings := readSettings(t, c)
			hooks, _ := settings["hooks"].(map[string]interface{})
			for _, raw := range hooks["PreToolUse"].([]interface{}) {
				block, _ := raw.(map[string]interface{})
				inner, _ := block["hooks"].([]interface{})
				hook, _ := inner[0].(map[string]interface{})
				if cmd, _ := hook["command"].(string); strings.Contains(cmd, claudeGuardToken) {
					tc.edit(block, hook)
				}
			}
			data, _ := json.MarshalIndent(settings, "", "  ")
			if err := os.WriteFile(c.settingsPath(), append(data, '\n'), 0o644); err != nil {
				t.Fatal(err)
			}
			if got := c.Status(); got.Status != StatusOutdated {
				t.Fatalf("status with a stale guard entry = %+v, want outdated", got)
			}
			if err := c.Install(); err != nil {
				t.Fatal(err)
			}
			if got := c.Status(); got.Status != StatusCurrent {
				t.Fatalf("status after reinstall = %+v, want current", got)
			}
			n := 0
			for _, raw := range claudePreToolUse(t, c) {
				block, _ := raw.(map[string]interface{})
				if strings.Contains(commandsOf(block), claudeGuardToken) {
					n++
				}
			}
			if n != 1 {
				t.Fatalf("guard blocks after reinstall = %d, want 1", n)
			}
		})
	}
}

func commandsOf(block map[string]interface{}) string {
	var out []string
	inner, _ := block["hooks"].([]interface{})
	for _, ih := range inner {
		hook, _ := ih.(map[string]interface{})
		cmd, _ := hook["command"].(string)
		out = append(out, cmd)
	}
	return strings.Join(out, "\n")
}

func TestClaudeGuardLeavesUserHooksAlone(t *testing.T) {
	c := newTestClaudeInstaller(t)
	if err := os.MkdirAll(c.Home, 0o755); err != nil {
		t.Fatal(err)
	}
	seeded := `{"hooks":{"PreToolUse":[{"matcher":"Bash|Read|Grep","hooks":[{"type":"command","command":"~/.claude/hooks/user-gate.sh","timeout":9}]}]}}`
	if err := os.WriteFile(c.settingsPath(), []byte(seeded), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := c.Install(); err != nil {
		t.Fatal(err)
	}
	pre := claudePreToolUse(t, c)
	if !commandPresent(pre, "user-gate.sh") || !commandPresent(pre, claudeGuardToken) {
		t.Fatalf("PreToolUse after install = %+v", pre)
	}
	if err := c.Uninstall(); err != nil {
		t.Fatal(err)
	}
	pre = claudePreToolUse(t, c)
	if !commandPresent(pre, "user-gate.sh") || commandPresent(pre, claudeGuardToken) || commandPresent(pre, claudeScriptCommandToken) {
		t.Fatalf("PreToolUse after uninstall = %+v", pre)
	}
	for _, path := range []string{c.scriptPath(), c.guardScriptPath()} {
		if _, err := os.Stat(path); !os.IsNotExist(err) {
			t.Errorf("%s survived uninstall (err %v)", path, err)
		}
	}
	if got := c.Status(); got.Status != StatusNotInstalled {
		t.Fatalf("status after uninstall = %+v", got)
	}
}

type guardScriptRun struct {
	stdout, log string
}

// runGuardScript runs the rendered guard script as a harness does: the tool
// call on stdin, the session in the environment.
func runGuardScript(t *testing.T, agent, session string, env ...string) guardScriptRun {
	t.Helper()
	dir := t.TempDir()
	root := filepath.Join(dir, "state")
	script := filepath.Join(dir, "questmaster-guard.sh")
	if err := os.WriteFile(script, []byte(RenderGuardScript(agent)), 0o755); err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command("/bin/sh", script)
	cmd.Env = append([]string{"PATH=/usr/bin:/bin", "HOME=" + dir, "QUESTMASTER_STATE_ROOT=" + root}, env...)
	if session != "" {
		cmd.Env = append(cmd.Env, "QUESTMASTER_SESSION="+session)
	}
	cmd.Stdin = strings.NewReader(`{"tool_name":"Bash","tool_input":{"command":"ls"}}`)
	var stdout bytes.Buffer
	cmd.Stdout = &stdout
	if err := cmd.Run(); err != nil {
		t.Fatalf("guard script failed, but it must always exit 0: %v", err)
	}
	log, err := os.ReadFile(filepath.Join(root, session, "hook-errors.log"))
	if err != nil && !os.IsNotExist(err) {
		t.Fatal(err)
	}
	return guardScriptRun{stdout: stdout.String(), log: string(log)}
}

func TestGuardScriptSkipsAnythingOutsideASession(t *testing.T) {
	marker := filepath.Join(t.TempDir(), "ran")
	bin := writeFakeBinary(t, "echo ran > '"+marker+"'")
	for _, session := range []string{"", "not-a-session"} {
		run := runGuardScript(t, "claude", session, "QUESTMASTER_BIN="+bin)
		if strings.TrimSpace(run.stdout) != "{}" {
			t.Errorf("session %q: stdout = %q, want {}", session, run.stdout)
		}
	}
	if _, err := os.Stat(marker); err == nil {
		t.Fatal("the guard binary ran outside a Questmaster session")
	}
}

func TestGuardScriptLogsMissingBinary(t *testing.T) {
	run := runGuardScript(t, "claude", "qm-guardtest")
	if strings.TrimSpace(run.stdout) != "{}" || !strings.Contains(run.log, "binary not found") || !strings.Contains(run.log, "claude/guard") {
		t.Fatalf("stdout = %q, log = %q", run.stdout, run.log)
	}
}

func TestGuardScriptPassesTheVerdictThrough(t *testing.T) {
	dir := t.TempDir()
	verdict := `{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"BLOCKED: it's 'quoted' and has \"escapes\" $HOME"}}`
	bin := writeFakeBinary(t, `cat > "`+filepath.Join(dir, "stdin")+`"
printf '%s\n' "$@" > "`+filepath.Join(dir, "argv")+`"
printf '%s\n' '`+strings.ReplaceAll(verdict, `'`, `'\''`)+`'`)
	run := runGuardScript(t, "codex", "qm-guardtest", "QUESTMASTER_BIN="+bin)
	if strings.TrimSpace(run.stdout) != verdict {
		t.Fatalf("stdout = %q, want the binary's verdict", run.stdout)
	}
	if run.log != "" {
		t.Fatalf("hook-errors.log = %q after a clean run", run.log)
	}
	stdin, err := os.ReadFile(filepath.Join(dir, "stdin"))
	if err != nil || !json.Valid(stdin) || !strings.Contains(string(stdin), `"tool_name":"Bash"`) {
		t.Fatalf("the tool call reached the binary as %q (err %v)", stdin, err)
	}
	argv, err := os.ReadFile(filepath.Join(dir, "argv"))
	if err != nil || strings.Join(strings.Fields(string(argv)), " ") != "guard check --agent codex --session qm-guardtest" {
		t.Fatalf("binary argv = %q (err %v)", argv, err)
	}
}

func TestGuardScriptAllowsWhenTheBinaryMisbehaves(t *testing.T) {
	for name, body := range map[string]string{
		"exit status":     "cat >/dev/null\necho '{\"block\":true}'\nexit 3",
		"stderr noise":    "cat >/dev/null\necho 'guard check (claude, qm-guardtest): boom' >&2\necho '{}'",
		"no output":       "cat >/dev/null",
		"not json":        "cat >/dev/null\necho 'panic: example failure'",
		"leading garbage": "cat >/dev/null\necho 'warning'\necho '{\"block\":true}'",
	} {
		t.Run(name, func(t *testing.T) {
			run := runGuardScript(t, "claude", "qm-guardtest", "QUESTMASTER_BIN="+writeFakeBinary(t, body))
			if strings.TrimSpace(run.stdout) != "{}" {
				t.Fatalf("stdout = %q, want {}: a guard that cannot run allows the call", run.stdout)
			}
			if !strings.Contains(run.log, "questmaster-guard.sh") {
				t.Fatalf("hook-errors.log = %q, want the failure logged", run.log)
			}
		})
	}
}

func codexGroup(t *testing.T, c *CodexInstaller, event string, index int) map[string]interface{} {
	t.Helper()
	groups, _ := codexHookMap(t, readCodexHooks(t, c))[event].([]interface{})
	if index >= len(groups) {
		t.Fatalf("%s has %d groups, want index %d", event, len(groups), index)
	}
	group, _ := groups[index].(map[string]interface{})
	return group
}

func codexHandlerCommands(group map[string]interface{}) []string {
	var out []string
	handlers, _ := group["hooks"].([]interface{})
	for _, raw := range handlers {
		handler, _ := raw.(map[string]interface{})
		cmd, _ := handler["command"].(string)
		out = append(out, cmd)
	}
	return out
}

func TestCodexInstallAddsTheGuardAsASecondPreToolUseHandler(t *testing.T) {
	c := newTestCodexInstaller(t)
	writeCodexConfig(t, c, true)
	if err := c.Install(); err != nil {
		t.Fatal(err)
	}
	body, err := os.ReadFile(c.guardScriptPath())
	if err != nil || string(body) != RenderGuardScript("codex") || !strings.Contains(string(body), "--agent codex") {
		t.Fatalf("guard script mismatch (err %v)", err)
	}
	if info, err := os.Stat(c.guardScriptPath()); err != nil || info.Mode()&0o111 == 0 {
		t.Fatalf("guard script is not executable (err %v)", err)
	}

	group := codexGroup(t, c, "PreToolUse", 0)
	if group["_questmaster"] != AssetTag {
		t.Fatalf("PreToolUse group is not tagged: %+v", group)
	}
	if _, matcher := group["matcher"]; matcher {
		t.Fatal("the PreToolUse group has a matcher: the guard checks every tool call and decides for itself")
	}
	want := []string{filepath.Join(c.Home, "hooks", "questmaster-state.sh") + " tool_start", filepath.Join(c.Home, "hooks", "questmaster-guard.sh")}
	if got := codexHandlerCommands(group); strings.Join(got, "|") != strings.Join(want, "|") {
		t.Fatalf("PreToolUse handlers = %v, want %v", got, want)
	}
	for _, event := range codexEvents {
		if event.Event == "PreToolUse" {
			continue
		}
		if got := codexHandlerCommands(codexGroup(t, c, event.Event, 0)); len(got) != 1 || strings.Contains(got[0], "guard") {
			t.Errorf("%s handlers = %v, want the state hook only", event.Event, got)
		}
	}
	if got := c.Status(); got.Status != StatusCurrent {
		t.Fatalf("status = %+v, want current", got)
	}
}

// Codex trusts a hook by its position and by the hash of a one-handler copy of
// its group (codex-rs/hooks/src/engine/discovery.rs: hook_key, hook_hash).
func TestCodexTrustsTheGuardHandlerByItsOwnKeyAndHash(t *testing.T) {
	c := newTestCodexInstaller(t)
	writeCodexConfig(t, c, true)
	if err := c.Install(); err != nil {
		t.Fatal(err)
	}
	source, err := c.codexSourcePath()
	if err != nil {
		t.Fatal(err)
	}
	trusted := readCodexTrustState(t, c)
	stateCommand := filepath.Join(c.Home, "hooks", "questmaster-state.sh") + " tool_start"
	guardCommand := filepath.Join(c.Home, "hooks", "questmaster-guard.sh")
	for key, command := range map[string]string{
		source + ":pre_tool_use:0:0": stateCommand,
		source + ":pre_tool_use:0:1": guardCommand,
	} {
		identity, _ := json.Marshal(map[string]interface{}{
			"event_name": "pre_tool_use",
			"hooks": []interface{}{map[string]interface{}{
				"async": false, "command": command, "timeout": 5, "type": "command",
			}},
		})
		sum := sha256.Sum256(identity)
		if want := "sha256:" + hex.EncodeToString(sum[:]); trusted[key] != want {
			t.Errorf("trusted_hash for %s = %q, want %q", key, trusted[key], want)
		}
	}
	assertCodexTrustStateKeysUnique(t, mustRead(t, c.configPath()))
}

func mustRead(t *testing.T, path string) string {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return string(data)
}

// A user's own PreToolUse group ahead of ours moves our group, and Codex keys
// trust by the group's position.
func TestCodexTrustFollowsOurGroupWhenAUserGroupComesFirst(t *testing.T) {
	c := newTestCodexInstaller(t)
	writeCodexConfig(t, c, true)
	user := `{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"/usr/local/bin/user-gate"}]}]}}`
	if err := os.WriteFile(c.hooksPath(), []byte(user), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := c.Install(); err != nil {
		t.Fatal(err)
	}
	groups, _ := codexHookMap(t, readCodexHooks(t, c))["PreToolUse"].([]interface{})
	if len(groups) != 2 || !strings.Contains(commandsOfGroup(groups[0]), "user-gate") {
		t.Fatalf("PreToolUse groups = %+v, want the user's first and ours second", groups)
	}
	source, _ := c.codexSourcePath()
	trusted := readCodexTrustState(t, c)
	for _, key := range []string{source + ":pre_tool_use:1:0", source + ":pre_tool_use:1:1"} {
		if trusted[key] == "" {
			t.Errorf("no trust for %s; have %v", key, trusted)
		}
	}
	for _, key := range []string{source + ":pre_tool_use:0:0", source + ":pre_tool_use:0:1"} {
		if trusted[key] != "" {
			t.Errorf("trust for %s names the user's group, not ours", key)
		}
	}
	if got := c.Status(); got.Status != StatusCurrent {
		t.Fatalf("status = %+v, want current", got)
	}
	before := mustRead(t, c.configPath())
	if err := c.Install(); err != nil {
		t.Fatal(err)
	}
	if mustRead(t, c.configPath()) != before {
		t.Fatal("a second install changed config.toml")
	}
	if err := c.Uninstall(); err != nil {
		t.Fatal(err)
	}
	groups, _ = codexHookMap(t, readCodexHooks(t, c))["PreToolUse"].([]interface{})
	if len(groups) != 1 || !strings.Contains(commandsOfGroup(groups[0]), "user-gate") {
		t.Fatalf("PreToolUse groups after uninstall = %+v, want the user's only", groups)
	}
}

func commandsOfGroup(raw interface{}) string {
	group, _ := raw.(map[string]interface{})
	return strings.Join(codexHandlerCommands(group), "\n")
}

func TestCodexStatusNeedsTheGuard(t *testing.T) {
	c := newTestCodexInstaller(t)
	writeCodexConfig(t, c, true)
	if err := c.Install(); err != nil {
		t.Fatal(err)
	}

	if err := os.Remove(c.guardScriptPath()); err != nil {
		t.Fatal(err)
	}
	if got := c.Status(); got.Status == StatusCurrent {
		t.Fatalf("status without the guard script = %+v", got)
	}
	if err := c.Install(); err != nil {
		t.Fatal(err)
	}

	if err := os.WriteFile(c.guardScriptPath(), []byte("#!/bin/sh\necho '{}'\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	if got := c.Status(); got.Status != StatusModified {
		t.Fatalf("status with an edited guard script = %+v, want modified", got)
	}
	if err := c.Install(); err != nil {
		t.Fatal(err)
	}

	// An install from before the guard: the state handler alone, no guard script.
	doc := readCodexHooks(t, c)
	group := codexHookMap(t, doc)["PreToolUse"].([]interface{})[0].(map[string]interface{})
	group["hooks"] = group["hooks"].([]interface{})[:1]
	writeCodexHooks(t, c, doc)
	if err := os.Remove(c.guardScriptPath()); err != nil {
		t.Fatal(err)
	}
	if got := c.Status(); got.Status != StatusOutdated {
		t.Fatalf("status of a pre-guard install = %+v, want outdated", got)
	}
	if err := c.Install(); err != nil {
		t.Fatal(err)
	}
	if got := c.Status(); got.Status != StatusCurrent {
		t.Fatalf("status after install = %+v, want current", got)
	}
	if got := codexHandlerCommands(codexGroup(t, c, "PreToolUse", 0)); len(got) != 2 {
		t.Fatalf("PreToolUse handlers after install = %v", got)
	}

	// The guard handler with another command or timeout is stale.
	doc = readCodexHooks(t, c)
	group = codexHookMap(t, doc)["PreToolUse"].([]interface{})[0].(map[string]interface{})
	group["hooks"].([]interface{})[1].(map[string]interface{})["timeout"] = float64(60)
	writeCodexHooks(t, c, doc)
	if got := c.Status(); got.Status == StatusCurrent {
		t.Fatalf("status with a stale guard handler = %+v", got)
	}
}

func TestCodexUninstallRemovesTheGuardScript(t *testing.T) {
	c := newTestCodexInstaller(t)
	writeCodexConfig(t, c, true)
	if err := c.Install(); err != nil {
		t.Fatal(err)
	}
	if err := c.Uninstall(); err != nil {
		t.Fatal(err)
	}
	for _, path := range []string{c.scriptPath(), c.guardScriptPath()} {
		if _, err := os.Stat(path); !os.IsNotExist(err) {
			t.Errorf("%s survived uninstall (err %v)", path, err)
		}
	}
	if strings.Contains(mustRead(t, c.configPath()), "pre_tool_use") {
		t.Error("the guard's trust entry survived uninstall")
	}
	if got := c.Status(); got.Status != StatusNotInstalled {
		t.Fatalf("status after uninstall = %+v", got)
	}
}
