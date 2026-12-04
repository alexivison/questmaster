package guard

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

// guardEntries reads the worker's Worker Log entries of kind guard, as the app
// reads them.
func (g *guardFixture) guardEntries(t *testing.T) []workerfeed.Entry {
	t.Helper()
	page, err := workerfeed.ReadHistory(g.state, masterID, workerID, "", workerfeed.MaxLimit)
	if err != nil {
		t.Fatalf("read the worker's history: %v", err)
	}
	var out []workerfeed.Entry
	for _, e := range page.Entries {
		if e.Kind == workerfeed.KindGuard {
			out = append(out, e)
		}
	}
	return out
}

// TestEveryBlockReachesTheWorkerLog covers each harness's call shape: a shell
// command under its tool name, a file read and a patch delete. A block shows
// its command, its rule and the grant ID, and a repeat of the same call adds
// its own entry under the same grant.
func TestEveryBlockReachesTheWorkerLog(t *testing.T) {
	t.Parallel()
	tests := []struct {
		name, harness, tool, rule, text string
		args                            func(g *guardFixture) map[string]any
	}{
		{name: "claude shell", harness: HarnessClaude, tool: "Bash", rule: RuleProcessKill, text: "pkill node",
			args: func(*guardFixture) map[string]any { return map[string]any{"command": "pkill node"} }},
		{name: "codex shell", harness: HarnessCodex, tool: "Bash", rule: RuleProcessKill, text: "pkill node",
			args: func(*guardFixture) map[string]any { return map[string]any{"command": "pkill node"} }},
		{name: "pi shell", harness: HarnessPi, tool: "bash", rule: RuleProcessKill, text: "pkill node",
			args: func(*guardFixture) map[string]any { return map[string]any{"command": "pkill node"} }},
		{name: "claude read", harness: HarnessClaude, tool: "Read", rule: RuleSecretRead, text: "<zone>/.env",
			args: func(g *guardFixture) map[string]any { return map[string]any{"file_path": g.zone + "/.env"} }},
		{name: "pi read", harness: HarnessPi, tool: "read", rule: RuleSecretRead, text: "<zone>/.env",
			args: func(g *guardFixture) map[string]any { return map[string]any{"path": g.zone + "/.env"} }},
		{name: "codex patch delete", harness: HarnessCodex, tool: "apply_patch", rule: RuleDeleteOutside, text: "*** Delete File: /etc/hosts",
			args: func(*guardFixture) map[string]any {
				return map[string]any{"command": "*** Begin Patch\n*** Delete File: /etc/hosts\n*** End Patch"}
			}},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			g := newGuardFixture(t)
			text := strings.ReplaceAll(tc.text, "<zone>", g.zone)
			input := toolJSON(tc.tool, tc.args(g), g.zone)
			d := g.decide(t, tc.harness, workerID, input)
			if !d.Block {
				t.Fatal("the call was not blocked")
			}
			id := grantID(t, d.Reason)
			g.decide(t, tc.harness, workerID, input)
			entries := g.guardEntries(t)
			if len(entries) != 2 {
				t.Fatalf("guard entries = %+v, want one per block", entries)
			}
			for _, e := range entries {
				if e.Text != text || e.Reason != tc.rule || e.Grant != id {
					t.Errorf("entry = text %q rule %q grant %q, want text %q rule %q grant %q",
						e.Text, e.Reason, e.Grant, text, tc.rule, id)
				}
			}
		})
	}
}

func TestBlockEntryRedactsAndCapsTheCommand(t *testing.T) {
	t.Parallel()
	g := newGuardFixture(t)
	g.decide(t, HarnessClaude, workerID, g.bash("pkill node; echo token=sk-live-123"))
	g.decide(t, HarnessClaude, workerID, g.bash("pkill "+strings.Repeat("x", 300)))
	entries := g.guardEntries(t)
	if len(entries) != 2 {
		t.Fatalf("guard entries = %d, want 2", len(entries))
	}
	if got, want := entries[0].Text, "pkill node; echo token=[redacted]"; got != want {
		t.Errorf("redacted text = %q, want %q", got, want)
	}
	long := entries[1].Text
	if !strings.HasPrefix(long, "pkill xxx") || !strings.HasSuffix(long, "…") || len([]rune(long)) != 201 {
		t.Errorf("long text = %d characters %q, want 200 and an ellipsis", len([]rune(long)), long)
	}
}

// TestBlockWithoutAGrantFileIsStillRecorded makes the grant file unwritable: the
// block still names no grant and still shows in the Worker Log.
func TestBlockWithoutAGrantFileIsStillRecorded(t *testing.T) {
	t.Parallel()
	g := newGuardFixture(t)
	if err := os.MkdirAll(filepath.Join(state.SessionStateDir(g.state, workerID), grantsFile), 0o700); err != nil {
		t.Fatal(err)
	}
	d := g.decide(t, HarnessClaude, workerID, g.bash("rm -rf ~/x"))
	if !d.Block {
		t.Fatal("not blocked")
	}
	if strings.Contains(d.Reason, "questmaster guard approve") {
		t.Errorf("reason names a grant that was never written: %s", d.Reason)
	}
	entries := g.guardEntries(t)
	if len(entries) != 1 || entries[0].Text != "rm -rf ~/x" || entries[0].Reason != RuleDeleteOutside || entries[0].Grant != "" {
		t.Fatalf("guard entries = %+v, want one unnamed block of rm -rf ~/x", entries)
	}
}

// TestAllowedAndUsedCallsAddNoEntry: only a block shows in the Worker Log. An
// allowed call and the approved retry of a block write nothing there.
func TestAllowedAndUsedCallsAddNoEntry(t *testing.T) {
	t.Parallel()
	g := newGuardFixture(t)
	if d := g.decide(t, HarnessClaude, workerID, g.bash("go test ./...")); d.Block {
		t.Fatalf("an allowed call was blocked: %s", d.Reason)
	}
	if n := len(g.guardEntries(t)); n != 0 {
		t.Fatalf("an allowed call left %d guard entries", n)
	}
	input := g.bash("rm -rf ~/x")
	id := grantID(t, g.decide(t, HarnessClaude, workerID, input).Reason)
	if _, err := g.grants().Approve(workerID, id, masterID); err != nil {
		t.Fatal(err)
	}
	if d := g.decide(t, HarnessClaude, workerID, input); d.Block {
		t.Fatalf("the approved retry was blocked: %s", d.Reason)
	}
	entries := g.guardEntries(t)
	if len(entries) != 1 || entries[0].Grant != id {
		t.Fatalf("guard entries = %+v, want only the block", entries)
	}
}

// TestBlockAdvancesTheChatTime: the app pulls the feed when last_chat_at moves,
// so a block moves it.
func TestBlockAdvancesTheChatTime(t *testing.T) {
	t.Parallel()
	g := newGuardFixture(t)
	g.decide(t, HarnessClaude, workerID, g.bash("pkill node"))
	ss, err := state.LoadSessionStateAt(g.state, workerID)
	if err != nil || ss == nil {
		t.Fatalf("load state = %v, %v", ss, err)
	}
	if pane := ss.Panes["agent"]; !pane.LastChatAt.Equal(g.now) {
		t.Fatalf("LastChatAt = %s, want %s", pane.LastChatAt, g.now)
	}
}
