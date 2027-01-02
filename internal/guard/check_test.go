package guard

import (
	"bufio"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

const (
	masterID = "qm-1000"
	workerID = "qm-2000"
	otherID  = "qm-2001"
	shellID  = "qm-3000"
)

// guardFixture adds the session manifests a check reads to the rule fixture.
type guardFixture struct {
	*fixture
	now time.Time
}

func newGuardFixture(t testing.TB) *guardFixture {
	t.Helper()
	g := &guardFixture{fixture: newFixture(t), now: time.Date(2026, 12, 3, 12, 0, 0, 0, time.UTC)}
	store, err := state.NewStore(g.state)
	if err != nil {
		t.Fatal(err)
	}
	agent := []state.AgentManifest{{Name: "claude", Role: "agent", Mode: state.ModeHeadless}}
	master := state.Manifest{SessionID: masterID, Cwd: g.zone, Agents: agent, Workers: []string{workerID, otherID}}
	worker := state.Manifest{SessionID: workerID, Cwd: g.zone, Agents: agent}
	worker.SetExtra("parent_session", masterID)
	other := state.Manifest{SessionID: otherID, Cwd: g.zone, Agents: agent}
	other.SetExtra("parent_session", masterID)
	for _, m := range []state.Manifest{master, worker, other, {SessionID: shellID, Cwd: g.zone}} {
		if err := store.Create(m); err != nil {
			t.Fatal(err)
		}
	}
	return g
}

func (g *guardFixture) options(harness, session, input string) Options {
	environ := func(name string) string {
		if name == "HOME" {
			return g.home
		}
		return g.env.Environ(name)
	}
	return Options{
		Harness: harness, Session: session, Root: g.state, Stdin: strings.NewReader(input),
		Environ: environ, Now: func() time.Time { return g.now }, TempDirs: []string{g.tmp},
	}
}

func toolJSON(tool string, input map[string]any, cwd string) string {
	data, _ := json.Marshal(map[string]any{"tool_name": tool, "tool_input": input, "cwd": cwd})
	return string(data)
}

func (g *guardFixture) decide(t *testing.T, harness, session, input string) Decision {
	t.Helper()
	d, err := Check(g.options(harness, session, input))
	if err != nil {
		t.Fatalf("Check: %v", err)
	}
	return d
}

func (g *guardFixture) bash(command string) string {
	return toolJSON("Bash", map[string]any{"command": command}, g.zone)
}

func grantID(t *testing.T, reason string) string {
	t.Helper()
	const marker = "questmaster guard approve " + workerID + " "
	i := strings.Index(reason, marker)
	if i < 0 {
		t.Fatalf("no approve instruction in %q", reason)
	}
	rest := reason[i+len(marker):]
	if j := strings.IndexAny(rest, ". "); j >= 0 {
		rest = rest[:j]
	}
	return rest
}

func TestOnlyWorkersAreChecked(t *testing.T) {
	g := newGuardFixture(t)
	input := g.bash("rm -rf ~/x")
	for _, session := range []string{masterID, shellID, "qm-9999", "", "not-a-session", "../etc"} {
		if d := g.decide(t, HarnessClaude, session, input); d.Block {
			t.Errorf("session %q was blocked: %s", session, d.Reason)
		}
	}
	if d := g.decide(t, HarnessClaude, workerID, input); !d.Block {
		t.Fatal("a worker was not blocked")
	}
}

func TestBlockNamesRuleReasonAndGrant(t *testing.T) {
	g := newGuardFixture(t)
	d := g.decide(t, HarnessClaude, workerID, g.bash("rm -rf ~/x"))
	if !d.Block {
		t.Fatal("not blocked")
	}
	for _, want := range []string{
		"BLOCKED by questmaster guard", "(rule: delete-outside-worktree)", "outside your worktree",
		"questmaster guard approve " + workerID + " ", "questmaster send master", "The grant covers the whole call as you ran it", "Do not work around",
	} {
		if !strings.Contains(d.Reason, want) {
			t.Errorf("reason lacks %q:\n%s", want, d.Reason)
		}
	}
	if id := grantID(t, d.Reason); len(id) < 6 || len(id) > 12 {
		t.Errorf("grant ID %q is not short", id)
	}
	// The same call blocked again names the same grant.
	again := g.decide(t, HarnessClaude, workerID, g.bash("rm -rf ~/x"))
	if grantID(t, again.Reason) != grantID(t, d.Reason) {
		t.Errorf("a retry got a new grant: %q vs %q", again.Reason, d.Reason)
	}
}

func (g *guardFixture) grants() *Grants {
	return &Grants{Root: g.state, Now: func() time.Time { return g.now }}
}

func TestGrantLifecycle(t *testing.T) {
	g := newGuardFixture(t)
	input := g.bash("rm -rf ~/x")
	id := grantID(t, g.decide(t, HarnessClaude, workerID, input).Reason)

	// Unapproved: still blocked.
	if d := g.decide(t, HarnessClaude, workerID, input); !d.Block {
		t.Fatal("an unapproved grant let the call through")
	}
	if _, err := g.grants().Approve(workerID, id, masterID); err != nil {
		t.Fatal(err)
	}
	// Approved: the exact call runs once.
	if d := g.decide(t, HarnessClaude, workerID, input); d.Block {
		t.Fatalf("an approved call was blocked: %s", d.Reason)
	}
	// Used up: blocked again, with a fresh request.
	again := g.decide(t, HarnessClaude, workerID, input)
	if !again.Block {
		t.Fatal("a grant was used twice")
	}
	if _, err := g.grants().Approve(workerID, grantID(t, again.Reason), masterID); err != nil {
		t.Fatalf("the retry's request could not be approved: %v", err)
	}
}

func TestGrantMatchesTheExactCallOnly(t *testing.T) {
	g := newGuardFixture(t)
	input := g.bash("rm -rf ~/x")
	id := grantID(t, g.decide(t, HarnessClaude, workerID, input).Reason)
	if _, err := g.grants().Approve(workerID, id, masterID); err != nil {
		t.Fatal(err)
	}
	for name, other := range map[string]string{
		"another command":  g.bash("rm -rf ~/y"),
		"another cwd":      toolJSON("Bash", map[string]any{"command": "rm -rf ~/x"}, g.home),
		"a longer command": g.bash("rm -rf ~/x ~/y"),
		"another tool":     toolJSON("Read", map[string]any{"file_path": ".env"}, g.zone),
	} {
		if d := g.decide(t, HarnessClaude, workerID, other); !d.Block {
			t.Errorf("%s ran on the grant of a different call", name)
		}
	}
	// A retry that differs only in blanks is the same call.
	spaced := g.bash("  rm   -rf \t ~/x  ")
	if d := g.decide(t, HarnessClaude, workerID, spaced); d.Block {
		t.Errorf("a retry with different spacing was blocked: %s", d.Reason)
	}
}

func TestGrantNormalizationKeepsQuotedBlanks(t *testing.T) {
	if NormalizeCommand("rm -rf 'a  b'") == NormalizeCommand("rm -rf 'a b'") {
		t.Fatal("blanks inside quotes were collapsed")
	}
	if got := NormalizeCommand("  git   push \t origin  main \n"); got != "git push origin main" {
		t.Fatalf("got %q", got)
	}
}

func TestGrantBelongsToOneWorker(t *testing.T) {
	g := newGuardFixture(t)
	input := g.bash("rm -rf ~/x")
	id := grantID(t, g.decide(t, HarnessClaude, workerID, input).Reason)
	if _, err := g.grants().Approve(workerID, id, masterID); err != nil {
		t.Fatal(err)
	}
	if d := g.decide(t, HarnessClaude, otherID, input); !d.Block {
		t.Fatal("a sibling ran on another worker's grant")
	}
	if _, err := g.grants().Approve(otherID, id, masterID); err == nil {
		t.Fatal("approved another worker's grant ID without a request of its own")
	}
}

func TestGrantExpiry(t *testing.T) {
	g := newGuardFixture(t)
	input := g.bash("rm -rf ~/x")
	id := grantID(t, g.decide(t, HarnessClaude, workerID, input).Reason)
	if _, err := g.grants().Approve(workerID, id, masterID); err != nil {
		t.Fatal(err)
	}
	g.now = g.now.Add(ApprovedTTL - time.Second)
	if d := g.decide(t, HarnessClaude, workerID, input); d.Block {
		t.Fatalf("a grant just inside its expiry was blocked: %s", d.Reason)
	}

	id = grantID(t, g.decide(t, HarnessClaude, workerID, input).Reason)
	if _, err := g.grants().Approve(workerID, id, masterID); err != nil {
		t.Fatal(err)
	}
	g.now = g.now.Add(ApprovedTTL + time.Second)
	if d := g.decide(t, HarnessClaude, workerID, input); !d.Block {
		t.Fatal("an expired grant let the call through")
	}

	// A request nobody approved expires too.
	id = grantID(t, g.decide(t, HarnessClaude, workerID, input).Reason)
	g.now = g.now.Add(PendingTTL + time.Second)
	if _, err := g.grants().Approve(workerID, id, masterID); err != ErrNoGrant {
		t.Fatalf("approving an expired request: %v", err)
	}
}

func TestDeniedGrantIsGone(t *testing.T) {
	g := newGuardFixture(t)
	input := g.bash("rm -rf ~/x")
	id := grantID(t, g.decide(t, HarnessClaude, workerID, input).Reason)
	if _, err := g.grants().Approve(workerID, id, masterID); err != nil {
		t.Fatal(err)
	}
	if _, err := g.grants().Deny(workerID, id); err != nil {
		t.Fatal(err)
	}
	if d := g.decide(t, HarnessClaude, workerID, input); !d.Block {
		t.Fatal("a denied grant let the call through")
	}
	if _, err := g.grants().Deny(workerID, "nosuch"); err != ErrNoGrant {
		t.Fatalf("denying an unknown grant: %v", err)
	}
}

func TestGrantFileIsPrivate(t *testing.T) {
	g := newGuardFixture(t)
	g.decide(t, HarnessClaude, workerID, g.bash("rm -rf ~/x"))
	path := filepath.Join(g.state, workerID, grantsFile)
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if info.Mode().Perm() != 0o600 {
		t.Errorf("grant file mode %v, want 0600", info.Mode().Perm())
	}
	list, err := g.grants().List(workerID)
	if err != nil || len(list) != 1 || list[0].Rule != RuleDeleteOutside || list[0].Approved() {
		t.Fatalf("List = %+v, %v", list, err)
	}
}

func TestGrantsAreBounded(t *testing.T) {
	g := newGuardFixture(t)
	for i := 0; i < maxGrants+10; i++ {
		g.decide(t, HarnessClaude, workerID, g.bash("rm -rf ~/x"+strings.Repeat("y", i)))
	}
	list, err := g.grants().List(workerID)
	if err != nil {
		t.Fatal(err)
	}
	if len(list) != maxGrants {
		t.Fatalf("%d grants kept, want %d", len(list), maxGrants)
	}
}

func TestLongCommandsAreMatchedWhole(t *testing.T) {
	g := newGuardFixture(t)
	base := "rm -rf ~/" + strings.Repeat("a", 3000)
	id := grantID(t, g.decide(t, HarnessClaude, workerID, g.bash(base+"1")).Reason)
	if _, err := g.grants().Approve(workerID, id, masterID); err != nil {
		t.Fatal(err)
	}
	if d := g.decide(t, HarnessClaude, workerID, g.bash(base+"2")); !d.Block {
		t.Fatal("two long commands that differ at the end shared a grant")
	}
	if d := g.decide(t, HarnessClaude, workerID, g.bash(base+"1")); d.Block {
		t.Fatalf("the approved long command was blocked: %s", d.Reason)
	}
}

func TestIDsDoNotClash(t *testing.T) {
	key := grantKey("w", "shell", "/x", "a")
	existing := []Grant{{ID: key[:6], Worker: "w", Tool: "shell", Cwd: "/x", Command: "other"}}
	if id := idFor(key, existing, "w", "shell", "/x", "a"); id == key[:6] {
		t.Fatalf("ID %q clashes with another call's", id)
	}
	if id := idFor(key, nil, "w", "shell", "/x", "a"); id != key[:6] {
		t.Fatalf("ID %q is not the short form", id)
	}
}

func TestBlocksApprovalsAndDenialsAreRecorded(t *testing.T) {
	g := newGuardFixture(t)
	input := g.bash("rm -rf ~/x")
	id := grantID(t, g.decide(t, HarnessClaude, workerID, input).Reason)
	grant, err := g.grants().Approve(workerID, id, masterID)
	if err != nil {
		t.Fatal(err)
	}
	m := &state.Manifest{SessionID: workerID}
	RecordEvent(g.state, m, "guard_approve", grant, masterID, g.now)
	g.decide(t, HarnessClaude, workerID, input) // used
	RecordEvent(g.state, m, "guard_deny", grant, masterID, g.now)

	f, err := os.Open(state.SessionStateLogPath(g.state, workerID))
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	var actions []string
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		var ev state.StateEvent
		if err := json.Unmarshal(sc.Bytes(), &ev); err != nil {
			t.Fatal(err)
		}
		if ev.Fields["grant"] != id || ev.Fields["rule"] != RuleDeleteOutside {
			t.Errorf("event %+v lacks the grant or rule", ev)
		}
		actions = append(actions, ev.Action)
	}
	if got := strings.Join(actions, ","); got != "guard_block,guard_approve,guard_use,guard_deny" {
		t.Fatalf("events %s", got)
	}
}

func TestToolsPerHarness(t *testing.T) {
	g := newGuardFixture(t)
	type tc struct {
		name, harness, tool string
		input               map[string]any
		block               bool
	}
	cases := []tc{
		{"claude bash", HarnessClaude, "Bash", map[string]any{"command": "pkill node"}, true},
		{"claude bash fine", HarnessClaude, "Bash", map[string]any{"command": "ls"}, false},
		{"claude read .env", HarnessClaude, "Read", map[string]any{"file_path": g.zone + "/.env"}, true},
		{"claude read relative .env", HarnessClaude, "Read", map[string]any{"file_path": ".env.local"}, true},
		{"claude read secrets", HarnessClaude, "Read", map[string]any{"file_path": g.zone + "/secrets/key"}, true},
		{"claude read fine", HarnessClaude, "Read", map[string]any{"file_path": g.zone + "/README.md"}, false},
		{"claude grep .env path", HarnessClaude, "Grep", map[string]any{"pattern": "x", "path": g.zone + "/.env"}, true},
		{"claude grep .env glob", HarnessClaude, "Grep", map[string]any{"pattern": "x", "glob": "**/.env*"}, true},
		{"claude grep fine", HarnessClaude, "Grep", map[string]any{"pattern": ".env", "path": g.zone, "glob": "*.go"}, false},
		{"claude edit ignored", HarnessClaude, "Edit", map[string]any{"file_path": ".env"}, false},
		{"claude write ignored", HarnessClaude, "Write", map[string]any{"file_path": ".env", "content": "x"}, false},
		{"claude lowercase bash ignored", HarnessClaude, "bash", map[string]any{"command": "pkill node"}, false},
		{"codex bash", HarnessCodex, "Bash", map[string]any{"command": "rm -rf ~/x"}, true},
		{"codex bash array", HarnessCodex, "Bash", map[string]any{"command": []string{"bash", "-lc", "rm -rf ~/x"}}, true},
		{"codex bash array quoting", HarnessCodex, "Bash", map[string]any{"command": []string{"echo", "rm -rf ~/x; pkill"}}, false},
		{"codex bash fine", HarnessCodex, "Bash", map[string]any{"command": "cargo build"}, false},
		{"codex cat .env", HarnessCodex, "Bash", map[string]any{"command": "cat .env"}, true},
		{"codex patch delete outside", HarnessCodex, "apply_patch", map[string]any{"command": "*** Begin Patch\n*** Delete File: ../../../etc/hosts\n*** End Patch"}, true},
		{"codex patch delete inside", HarnessCodex, "apply_patch", map[string]any{"command": "*** Begin Patch\n*** Delete File: build/x.go\n*** End Patch"}, false},
		{"codex patch add", HarnessCodex, "apply_patch", map[string]any{"command": "*** Begin Patch\n*** Add File: .env\n+X=1\n*** End Patch"}, false},
		{"codex read tool ignored", HarnessCodex, "Read", map[string]any{"file_path": ".env"}, false},
		{"codex mcp ignored", HarnessCodex, "mcp__x__y", map[string]any{"command": "pkill x"}, false},
		{"pi bash", HarnessPi, "bash", map[string]any{"command": "killall node"}, true},
		{"pi bash fine", HarnessPi, "bash", map[string]any{"command": "npm test"}, false},
		{"pi read .env", HarnessPi, "read", map[string]any{"path": ".env"}, true},
		{"pi read fine", HarnessPi, "read", map[string]any{"path": "src/main.go"}, false},
		{"pi grep .env", HarnessPi, "grep", map[string]any{"pattern": "x", "path": ".env"}, true},
		{"pi grep glob", HarnessPi, "grep", map[string]any{"pattern": "x", "glob": ".env*"}, true},
		{"pi ls ignored", HarnessPi, "ls", map[string]any{"path": "secrets"}, false},
		{"pi edit ignored", HarnessPi, "edit", map[string]any{"path": ".env"}, false},
		{"pi uppercase ignored", HarnessPi, "Bash", map[string]any{"command": "pkill node"}, false},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			d := g.decide(t, c.harness, workerID, toolJSON(c.tool, c.input, g.zone))
			if d.Block != c.block {
				t.Errorf("block = %v, want %v (%s)", d.Block, c.block, d.Reason)
			}
		})
	}
}

func TestMalformedInputFailsOpenWithAnError(t *testing.T) {
	g := newGuardFixture(t)
	for _, input := range []string{"", "not json", `{"tool_name":"Bash"}`, `{"tool_name":"Bash","tool_input":"x"}`} {
		d, err := Check(g.options(HarnessClaude, workerID, input))
		if d.Block {
			t.Errorf("input %q was blocked", input)
		}
		if input == "" || input == "not json" {
			if err == nil {
				t.Errorf("input %q: no error", input)
			}
		}
	}
}

func TestComplexCommandsBlockOnlyWhenTheyMentionARule(t *testing.T) {
	g := newGuardFixture(t)
	filler := strings.Repeat("echo hi; ", maxCommands+10)
	if d := g.decide(t, HarnessClaude, workerID, g.bash(filler+"rm -rf ~/x")); !d.Block || !strings.Contains(d.Reason, "too large or nested") {
		t.Errorf("a huge command that runs rm: %+v", d)
	}
	if d := g.decide(t, HarnessClaude, workerID, g.bash(filler+"ls")); d.Block {
		t.Errorf("a huge command that mentions no rule was blocked: %s", d.Reason)
	}
	// The rule's own switch turns the fallback off with it.
	if err := os.WriteFile(filepath.Join(g.state, "guard.json"), []byte(`{"rules":{"delete-outside-worktree":{"enabled":false}}}`), 0o600); err != nil {
		t.Fatal(err)
	}
	if d := g.decide(t, HarnessClaude, workerID, g.bash(filler+"rm -rf ~/x")); d.Block {
		t.Errorf("a disabled rule blocked a huge command: %s", d.Reason)
	}
	// Input past the read bound is judged the same way.
	huge := toolJSON("Bash", map[string]any{"command": "pkill x; " + strings.Repeat("a ", maxInputBytes)}, g.zone)
	if d := g.decide(t, HarnessClaude, workerID, huge); !d.Block {
		t.Error("oversize input that mentions pkill was not blocked")
	}
	huge = toolJSON("Bash", map[string]any{"command": strings.Repeat("a ", maxInputBytes)}, g.zone)
	if d := g.decide(t, HarnessClaude, workerID, huge); d.Block {
		t.Errorf("oversize input that mentions no rule was blocked: %s", d.Reason)
	}
}

// The fixtures inject their own temp directories, so this is the one test of
// the Env a real check builds: it allows the system temp directories, the
// platform's os.TempDir and the TMPDIR the environment names, and nothing else.
func TestProductionEnvAllowsTheRealTempDirs(t *testing.T) {
	root := t.TempDir()
	home := filepath.Join(root, "home")
	zone := filepath.Join(home, "wt")
	mkdirs(t, zone)
	const custom = "/qm-custom-tmp"
	withTmpdir := func(name string) string {
		if name == "TMPDIR" {
			return custom
		}
		return ""
	}
	none := func(string) string { return "" }
	check := func(environ func(string) string, command string) bool {
		t.Helper()
		v, err := Options{Root: root, Environ: environ}.env(home, zone).CheckCommand(command, zone)
		if err != nil {
			t.Fatalf("%q: %v", command, err)
		}
		return v == nil
	}
	allowed := []string{
		"rm -rf /tmp/qm-x",
		"rm -rf /var/tmp/qm-x",
		"rm -rf /private/tmp/qm-x",
		"rm -rf " + filepath.Join(os.TempDir(), "qm-x"),
	}
	for _, command := range allowed {
		if !check(none, command) {
			t.Errorf("%q was blocked", command)
		}
	}
	if !check(withTmpdir, "rm -rf "+custom+"/qm-x") {
		t.Errorf("a delete inside $TMPDIR was blocked")
	}
	if check(none, "rm -rf "+custom+"/qm-x") {
		t.Errorf("a delete inside a directory no temp list names was allowed")
	}
	if check(none, "rm -rf /tmp") {
		t.Errorf("deleting the temp directory itself was allowed")
	}
}

func TestGuardJSON(t *testing.T) {
	root := t.TempDir()
	write := func(s string) {
		if err := os.WriteFile(filepath.Join(root, settingsFile), []byte(s), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if r := LoadRules(root); len(RuleIDs) == 0 || !r.On(RuleProcessKill) {
		t.Fatal("a missing file must leave every rule on")
	}
	write(`{"rules":{"process-kill":{"enabled":false},"secret-read":{"enabled":true},"git-force-push":{}}}`)
	r := LoadRules(root)
	if r.On(RuleProcessKill) || !r.On(RuleSecretRead) || !r.On(RuleForcePush) {
		t.Fatalf("rules = %+v", r)
	}
	for _, bad := range []string{"{", `{"rules": 3}`, `[]`, strings.Repeat(" ", maxSettingsBytes+1)} {
		write(bad)
		for _, id := range RuleIDs {
			if !LoadRules(root).On(id) {
				t.Fatalf("unreadable file %.20q turned %s off", bad, id)
			}
		}
	}
	if !LoadRules("").On(RuleDeleteOutside) {
		t.Fatal("no root must leave every rule on")
	}
}

func TestHookOutputFormats(t *testing.T) {
	block := Decision{Block: true, Reason: "BLOCKED: why"}
	for _, harness := range []string{HarnessClaude, HarnessCodex} {
		var out struct {
			Hook struct {
				Event    string `json:"hookEventName"`
				Decision string `json:"permissionDecision"`
				Reason   string `json:"permissionDecisionReason"`
			} `json:"hookSpecificOutput"`
		}
		raw := Output(harness, block)
		if err := json.Unmarshal(raw, &out); err != nil {
			t.Fatalf("%s: %v\n%s", harness, err, raw)
		}
		if out.Hook.Event != "PreToolUse" || out.Hook.Decision != "deny" || out.Hook.Reason != "BLOCKED: why" {
			t.Errorf("%s output %s", harness, raw)
		}
		if string(Output(harness, Decision{})) != "{}\n" {
			t.Errorf("%s allow output %q", harness, Output(harness, Decision{}))
		}
	}
	var pi struct {
		Block  bool   `json:"block"`
		Reason string `json:"reason"`
	}
	if err := json.Unmarshal(Output(HarnessPi, block), &pi); err != nil || !pi.Block || pi.Reason != "BLOCKED: why" {
		t.Errorf("pi output %s (%v)", Output(HarnessPi, block), err)
	}
	if string(Output(HarnessPi, Decision{})) != "{}\n" {
		t.Errorf("pi allow output %q", Output(HarnessPi, Decision{}))
	}
}

func TestZoneIsTheWorkersWorktree(t *testing.T) {
	g := newGuardFixture(t)
	// A worker started in a subdirectory of a checkout may delete anywhere in it.
	writeFile(t, filepath.Join(g.zone, ".git"), "gitdir: /nonexistent\n")
	sub := filepath.Join(g.zone, "pkg", "sub")
	mkdirs(t, sub)
	store, _ := state.NewStore(g.state)
	if err := store.Update(workerID, func(m *state.Manifest) { m.Cwd = sub }); err != nil {
		t.Fatal(err)
	}
	input := toolJSON("Bash", map[string]any{"command": "rm -rf " + g.zone + "/build"}, sub)
	if d := g.decide(t, HarnessClaude, workerID, input); d.Block {
		t.Errorf("a delete inside the worker's worktree was blocked: %s", d.Reason)
	}
	// A stray ~/.git must not turn the home directory into the worktree.
	mkdirs(t, filepath.Join(g.home, ".git"))
	plain := filepath.Join(g.home, "plain")
	mkdirs(t, plain)
	if err := store.Update(workerID, func(m *state.Manifest) { m.Cwd = plain }); err != nil {
		t.Fatal(err)
	}
	input = toolJSON("Bash", map[string]any{"command": "rm -rf " + g.home + "/Documents"}, plain)
	if d := g.decide(t, HarnessClaude, workerID, input); !d.Block {
		t.Error("a stray ~/.git made the home directory a worktree")
	}
}

func TestFindWorktree(t *testing.T) {
	g := newFixture(t)
	if got := findWorktree(filepath.Join(g.repo, "a", "b"), g.home); got != g.repo {
		t.Errorf("subdirectory of a checkout: %q", got)
	}
	if got := findWorktree(g.linked, g.home); got != g.linked {
		t.Errorf("linked worktree: %q", got)
	}
	if got := findWorktree("", g.home); got != "" {
		t.Errorf("empty dir: %q", got)
	}
}

// BenchmarkCheck is the guard's own cost per tool call: the manifest read, the
// rules and, for a block, the grant file. The hook pays a process start on top.
func BenchmarkCheck(b *testing.B) {
	for _, tc := range []struct{ name, command string }{
		{"allowed", "go test ./... && git status --short | head -5"},
		{"blocked", "pkill node"},
		{"nested", `bash -c 'cd /tmp && git push --force origin main'`},
	} {
		b.Run(tc.name, func(b *testing.B) {
			g := newGuardFixture(b)
			input := g.bash(tc.command)
			b.ReportAllocs()
			b.ResetTimer()
			for i := 0; i < b.N; i++ {
				if _, err := Check(g.options(HarnessClaude, workerID, input)); err != nil {
					b.Fatal(err)
				}
			}
		})
	}
}

// Antigravity names a call in toolCall, beside the workspace's cwd, and takes a
// {"decision": ...} refusal.
func TestAntigravityHookInput(t *testing.T) {
	g := newGuardFixture(t)
	for _, c := range []struct {
		name, tool string
		args       map[string]any
		block      bool
	}{
		{"shell", "run_command", map[string]any{"CommandLine": "pkill node"}, true},
		{"shell fine", "run_command", map[string]any{"CommandLine": "ls"}, false},
		{"typed into a running shell", "manage_task", map[string]any{"Action": "send_input", "TaskId": "task-1", "Input": "pkill node\n"}, true},
		{"other task action ignored", "manage_task", map[string]any{"Action": "status", "TaskId": "task-1", "Input": "pkill node"}, false},
		{"read .env", "read_file", map[string]any{"Path": g.zone + "/.env"}, true},
		{"read fine", "read_file", map[string]any{"Path": g.zone + "/README.md"}, false},
		{"edit ignored", "edit_file", map[string]any{"Path": g.zone + "/.env"}, false},
		{"another harness's name ignored", "bash", map[string]any{"command": "pkill node"}, false},
	} {
		t.Run(c.name, func(t *testing.T) {
			data, err := json.Marshal(map[string]any{
				"hookEventName": "PreToolUse", "cwd": g.zone,
				"toolCall": map[string]any{"id": "call-1", "name": c.tool, "args": c.args},
			})
			if err != nil {
				t.Fatal(err)
			}
			d := g.decide(t, HarnessAntigravity, workerID, string(data))
			if d.Block != c.block {
				t.Errorf("block = %v, want %v (%s)", d.Block, c.block, d.Reason)
			}
		})
	}

	var out struct {
		Decision string `json:"decision"`
		Reason   string `json:"reason"`
	}
	raw := Output(HarnessAntigravity, Decision{Block: true, Reason: "BLOCKED: why"})
	if err := json.Unmarshal(raw, &out); err != nil || out.Decision != "deny" || out.Reason != "BLOCKED: why" {
		t.Errorf("deny output %s (%v)", raw, err)
	}
	if got := string(Output(HarnessAntigravity, Decision{})); got != "{}\n" {
		t.Errorf("allow output %q", got)
	}
}
