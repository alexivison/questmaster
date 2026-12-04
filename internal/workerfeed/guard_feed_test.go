//go:build linux || darwin

package workerfeed

import (
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

func guardBlockEvent(at time.Time, command string) state.StateEvent {
	return state.StateEvent{Ts: at, Agent: "claude", Role: "worker", Action: "guard_block", Fields: map[string]interface{}{
		"rule": "git-force-push", "command": command,
	}}
}

func TestGuardBlocksAreReadBackWithTheirRuleAndGrant(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	createMasterAndWorkers(t, root, "qm-master", "qm-w1")
	first := time.Date(2026, 12, 4, 9, 0, 0, 0, time.UTC)
	second := first.Add(time.Minute)
	if err := RecordGuardBlockAt(root, "qm-w1", guardBlockEvent(first, "git push --force origin main"), "git push --force origin main", "git-force-push", "3fk29a"); err != nil {
		t.Fatalf("record block with grant: %v", err)
	}
	if err := RecordGuardBlockAt(root, "qm-w1", guardBlockEvent(second, "rm -rf ~/x"), "rm -rf ~/x", "delete-outside-worktree", ""); err != nil {
		t.Fatalf("record block without grant: %v", err)
	}

	page, err := ReadHistory(root, "qm-master", "qm-w1", "", MaxLimit)
	if err != nil {
		t.Fatal(err)
	}
	type got struct{ kind, text, reason, grant string }
	var entries []got
	for _, e := range page.Entries {
		entries = append(entries, got{e.Kind, e.Text, e.Reason, e.Grant})
	}
	want := []got{
		{KindGuard, "git push --force origin main", "git-force-push", "3fk29a"},
		{KindGuard, "rm -rf ~/x", "delete-outside-worktree", ""},
	}
	if len(entries) != len(want) {
		t.Fatalf("history = %+v, want %+v", entries, want)
	}
	for i := range want {
		if entries[i] != want[i] {
			t.Fatalf("history[%d] = %+v, want %+v", i, entries[i], want[i])
		}
	}
	text := RenderText(page.Entries, false)
	for _, line := range []string{
		"Blocked by [Guard]: git push --force origin main (git-force-push) — grant 3fk29a",
		"Blocked by [Guard]: rm -rf ~/x (delete-outside-worktree)",
	} {
		if !strings.Contains(text, line) {
			t.Errorf("rendered text lacks %q:\n%s", line, text)
		}
	}

	// A first load of the app's feed keeps a guard entry: the initial read filters by kind.
	initial, err := ReadSinceWithVisibleWorkers(root, "qm-master", nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	if n := len(entriesOfKind(initial.Entries, KindGuard)); n != 2 {
		t.Fatalf("first load kept %d guard entries, want 2", n)
	}

	ss, err := state.LoadSessionStateAt(root, "qm-w1")
	if err != nil || ss == nil {
		t.Fatalf("load state = %v, %v", ss, err)
	}
	if pane := ss.Panes["agent"]; !pane.LastChatAt.Equal(second) || !pane.LastExchangeAt.IsZero() {
		t.Fatalf("pane chat = %s, exchange = %s; want chat %s and no exchange", pane.LastChatAt, pane.LastExchangeAt, second)
	}
}

func TestGuardCommandText(t *testing.T) {
	t.Parallel()
	tests := []struct {
		name, command, want string
	}{
		{name: "a short command is kept", command: "git push --force origin main", want: "git push --force origin main"},
		{name: "blanks around it are trimmed", command: "  git status \n", want: "git status"},
		{name: "a second line is cut with an ellipsis", command: "rm -rf ~/x\nls -la", want: "rm -rf ~/x…"},
		{name: "a CRLF line ends clean", command: "echo one\r\necho two", want: "echo one…"},
		{name: "a long command is cut at 200 characters", command: strings.Repeat("a", 250), want: strings.Repeat("a", 200) + "…"},
		{name: "characters, not bytes, are counted", command: strings.Repeat("é", 201), want: strings.Repeat("é", 200) + "…"},
		{name: "credentials are redacted before the cut", command: "curl -H 'Authorization: Bearer abc.def' x", want: "curl -H 'Authorization: [redacted]' x"},
		{name: "a secret assignment is redacted", command: "pkill node; echo token=sk-123", want: "pkill node; echo token=[redacted]"},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			if got := guardCommandText(tc.command); got != tc.want {
				t.Fatalf("guardCommandText(%q) = %q, want %q", tc.command, got, tc.want)
			}
		})
	}
}
