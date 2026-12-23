//go:build linux || darwin

package session

import (
	"context"
	"errors"
	"fmt"
	"os"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

// fakePanes is a tmux server that lists sessions and panes from a table.
type fakePanes struct {
	mu       sync.Mutex
	sessions []string
	// panes are the list-panes -a lines: session, then pane_id, dead, status,
	// signal, dead time, role (tab-joined by the runner).
	panes     [][7]string
	listErr   error // list-panes -a fails
	recheck   func(session string) string
	calls     [][]string
	listPanes int
}

func (f *fakePanes) Run(_ context.Context, args ...string) (string, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.calls = append(f.calls, args)
	switch args[0] {
	case "list-sessions":
		return strings.Join(f.sessions, "\n"), nil
	case "list-panes":
		if args[1] == "-a" {
			f.listPanes++
			if f.listErr != nil {
				return "", f.listErr
			}
			var lines []string
			for _, p := range f.panes {
				lines = append(lines, strings.Join(p[:], "\t"))
			}
			return strings.Join(lines, "\n"), nil
		}
		// list-panes -s -t =<id>: the per-session recheck.
		target := strings.TrimSuffix(strings.TrimPrefix(args[3], "="), ":")
		if f.recheck != nil {
			return f.recheck(target), nil
		}
		var lines []string
		for _, p := range f.panes {
			if p[0] == target {
				lines = append(lines, fmt.Sprintf("%s\t%s\t%s\t%s\t%s", p[1], p[2], p[3], p[4], p[6]))
			}
		}
		return strings.Join(lines, "\n"), nil
	}
	return "", fmt.Errorf("unexpected tmux call %v", args)
}

type deadPaneFixture struct {
	t      *testing.T
	store  *state.Store
	server *fakePanes
	job    *DeadPaneJob
	clock  time.Time
}

const deadPaneLabel = "dp-test"

func newDeadPaneFixture(t *testing.T) *deadPaneFixture {
	t.Helper()
	store, err := state.NewStore(shortTempDir(t))
	if err != nil {
		t.Fatal(err)
	}
	server := &fakePanes{}
	router := tmuxroute.New(store, map[string]*tmux.Client{deadPaneLabel: tmux.NewClient(server)}, func() string { return deadPaneLabel }, nil)
	f := &deadPaneFixture{t: t, store: store, server: server, clock: time.Date(2026, 12, 8, 12, 0, 0, 0, time.UTC)}
	f.job = NewDeadPaneJob(store, router)
	f.job.now = func() time.Time { return f.clock }
	return f
}

// addSession records a session whose agent pane is %pane on the fake server, with
// its row in rowState, and lists it as a live session.
func (f *deadPaneFixture) addSession(id, rowState string, parent bool, pane [7]string) {
	f.t.Helper()
	m := state.Manifest{
		SessionID: id, TmuxServer: deadPaneLabel, Cwd: "/tmp",
		Agents: []state.AgentManifest{{Name: "claude", Role: "agent", CLI: "claude", Mode: state.ModeTUI}},
	}
	if parent {
		m.SetExtra("parent_session", "qm-master")
	}
	if err := f.store.Create(m); err != nil {
		f.t.Fatal(err)
	}
	f.setRow(id, rowState)
	pane[0] = id
	f.server.sessions = append(f.server.sessions, id)
	f.server.panes = append(f.server.panes, pane)
}

func (f *deadPaneFixture) setRow(id, rowState string) {
	f.t.Helper()
	now := f.clock
	err := state.UpdateAndLogAt(f.store.Root(), id, &state.StateEvent{Ts: now, Action: "test"}, func(ss *state.SessionState) bool {
		pane := ss.Panes["agent"]
		pane.Role, pane.Agent, pane.State, pane.Activity, pane.LastEvent = "agent", "claude", rowState, "doing things", now
		ss.Panes["agent"] = pane
		return true
	})
	if err != nil {
		f.t.Fatal(err)
	}
}

func (f *deadPaneFixture) row(id string) state.PaneState {
	f.t.Helper()
	ss, err := state.LoadSessionStateAt(f.store.Root(), id)
	if err != nil || ss == nil {
		f.t.Fatalf("load state of %s: %v", id, err)
	}
	return ss.Panes["agent"]
}

func (f *deadPaneFixture) pass() error {
	f.t.Helper()
	f.job.router.Invalidate() // the router caches its inventory for a second
	return f.job.step(f.t.Context())
}

// dead returns a pane line for a pane that exited by signal 9 age ago.
func (f *deadPaneFixture) dead(paneID string, age time.Duration) [7]string {
	return [7]string{"", paneID, "1", "", "9", fmt.Sprint(f.clock.Add(-age).Unix()), "agent"}
}

func aliveAgentPane(paneID string) [7]string { return [7]string{"", paneID, "0", "", "", "", "agent"} }

func TestDeadPaneJobMarksADeadPaneStopped(t *testing.T) {
	for _, rowState := range []string{"working", "blocked", "idle", "starting", "done"} {
		t.Run(rowState, func(t *testing.T) {
			f := newDeadPaneFixture(t)
			f.addSession("qm-w1", rowState, true, f.dead("%1", time.Minute))
			if err := f.pass(); err != nil {
				t.Fatalf("pass: %v", err)
			}
			row := f.row("qm-w1")
			if row.State != "stopped" || row.LastKind != state.LastKindPaneDied ||
				!strings.Contains(row.Activity, "signal 9") {
				t.Fatalf("row = state %q kind %q activity %q, want stopped/PaneDied naming signal 9", row.State, row.LastKind, row.Activity)
			}
			if !f.job.HasWork() {
				t.Error("HasWork is false with a live agent session")
			}
		})
	}
}

func TestDeadPaneJobMarksAMasterAndRecordsTheExit(t *testing.T) {
	f := newDeadPaneFixture(t)
	pane := f.dead("%1", time.Minute)
	pane[3], pane[4] = "17", ""
	f.addSession("qm-m1", "working", false, pane)
	if err := f.pass(); err != nil {
		t.Fatal(err)
	}
	if row := f.row("qm-m1"); row.State != "stopped" || !strings.Contains(row.Activity, "exit 17") {
		t.Fatalf("row = %q %q, want stopped naming exit 17", row.State, row.Activity)
	}
	// One list-panes -a for the server, and the lock-held recheck by exact target.
	var scoped []string
	for _, call := range f.server.calls {
		if call[0] == "list-panes" && call[1] == "-s" {
			scoped = append(scoped, call[3])
		}
	}
	if len(scoped) != 1 || scoped[0] != tmux.SessionTarget("qm-m1") {
		t.Errorf("recheck targets = %v, want exactly %s", scoped, tmux.SessionTarget("qm-m1"))
	}
	if f.server.listPanes != 1 {
		t.Errorf("list-panes -a calls = %d, want 1", f.server.listPanes)
	}
}

func TestDeadPaneJobLeavesAlone(t *testing.T) {
	tests := []struct {
		name  string
		setup func(f *deadPaneFixture)
	}{
		{"a live pane", func(f *deadPaneFixture) {
			f.addSession("qm-w1", "working", true, aliveAgentPane("%1"))
		}},
		{"a row that is already stopped", func(f *deadPaneFixture) {
			f.addSession("qm-w1", "stopped", true, f.dead("%1", time.Minute))
		}},
		{"a pane that just died", func(f *deadPaneFixture) {
			f.addSession("qm-w1", "working", true, f.dead("%1", time.Second))
		}},
		{"a fresh switching flag", func(f *deadPaneFixture) {
			f.addSession("qm-w1", "idle", true, f.dead("%1", time.Minute))
			if err := state.MarkTUISwitching(f.store, "qm-w1", f.clock.Add(-5*time.Second)); err != nil {
				t.Fatal(err)
			}
		}},
		{"a session a handoff holds", func(f *deadPaneFixture) {
			f.addSession("qm-w1", "working", true, f.dead("%1", time.Minute))
			h := state.Handoff{ID: "h", MasterID: "qm-master", Status: state.HandoffRunning, QueuedAt: f.clock,
				Members: []state.HandoffMember{{SessionID: "qm-master", Agent: "claude", Status: state.HandoffStarting}}}
			if err := f.store.SaveHandoff(h); err != nil {
				t.Fatal(err)
			}
		}},
		{"a pane replaced by another before the lock", func(f *deadPaneFixture) {
			f.addSession("qm-w1", "working", true, f.dead("%1", time.Minute))
			f.server.recheck = func(string) string { return "%2\t1\t\t9\tagent" } // respawned, and the new process died too
		}},
		{"a session with a live pane next to a dead one", func(f *deadPaneFixture) {
			f.addSession("qm-w1", "working", true, f.dead("%1", time.Minute))
			f.server.panes = append(f.server.panes, [7]string{"qm-w1", "%9", "0", "", "", "", "agent"})
		}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			f := newDeadPaneFixture(t)
			tt.setup(f)
			before := f.row("qm-w1")
			if err := f.pass(); err != nil {
				t.Fatalf("pass: %v", err)
			}
			if after := f.row("qm-w1"); after.State != before.State || after.LastKind != before.LastKind || after.Seq != before.Seq {
				t.Fatalf("row changed from %q/%q to %q/%q", before.State, before.LastKind, after.State, after.LastKind)
			}
		})
	}
}

func TestDeadPaneJobLeavesAWorkerOnAServerThatFailsToAnswer(t *testing.T) {
	f := newDeadPaneFixture(t)
	f.addSession("qm-w1", "working", true, f.dead("%1", time.Minute))
	f.server.listErr = errors.New("server did not answer")
	err := f.pass()
	if err == nil || !strings.Contains(err.Error(), "server did not answer") {
		t.Fatalf("pass error = %v, want the server's failure", err)
	}
	if row := f.row("qm-w1"); row.State != "working" {
		t.Fatalf("row = %q, want working: an unreadable server changes nothing", row.State)
	}
	// Once it answers, the pane is marked.
	f.server.listErr = nil
	if err := f.pass(); err != nil {
		t.Fatal(err)
	}
	if row := f.row("qm-w1"); row.State != "stopped" {
		t.Fatalf("row = %q, want stopped after the server answered", row.State)
	}
}

func TestDeadPaneJobWaitsOutTheGraceWhenTmuxReportsNoDeathTime(t *testing.T) {
	f := newDeadPaneFixture(t)
	pane := f.dead("%1", time.Minute)
	pane[5] = ""
	f.addSession("qm-w1", "working", true, pane)
	if err := f.pass(); err != nil {
		t.Fatal(err)
	}
	if row := f.row("qm-w1"); row.State != "working" {
		t.Fatalf("row = %q, want working on the first sight of the dead pane", row.State)
	}
	f.clock = f.clock.Add(deadPaneGrace)
	if err := f.pass(); err != nil {
		t.Fatal(err)
	}
	if row := f.row("qm-w1"); row.State != "stopped" {
		t.Fatalf("row = %q, want stopped once the pane has been seen dead for the grace", row.State)
	}
}

func TestDeadPaneJobHasNoWorkWithoutALiveAgentSession(t *testing.T) {
	f := newDeadPaneFixture(t)
	if err := f.pass(); err != nil {
		t.Fatal(err)
	}
	if f.job.HasWork() {
		t.Error("HasWork is true with no session at all")
	}
	f.addSession("qm-w1", "working", true, aliveAgentPane("%1"))
	if err := f.pass(); err != nil {
		t.Fatal(err)
	}
	if !f.job.HasWork() {
		t.Fatal("HasWork is false with a live agent session")
	}
	// The tmux session ends: a manifest with no live session is no work, and no
	// pane listing is made for it.
	f.server.sessions, f.server.panes = nil, nil
	f.server.listPanes = 0
	if err := f.pass(); err != nil {
		t.Fatal(err)
	}
	if f.job.HasWork() {
		t.Error("HasWork is true with only a stopped session's manifest")
	}
	if f.server.listPanes != 0 {
		t.Errorf("list-panes -a calls = %d, want none with no live agent session", f.server.listPanes)
	}
}

func TestDeadPaneJobIgnoresASessionThatIsNotAManagedAgent(t *testing.T) {
	f := newDeadPaneFixture(t)
	if err := f.store.Create(state.Manifest{SessionID: "qm-shell", TmuxServer: deadPaneLabel, Cwd: "/tmp"}); err != nil {
		t.Fatal(err)
	}
	f.server.sessions = []string{"qm-shell"}
	if err := f.pass(); err != nil {
		t.Fatal(err)
	}
	if f.job.HasWork() || f.server.listPanes != 0 {
		t.Errorf("a plain shell counted as an agent session (HasWork %v, list-panes %d)", f.job.HasWork(), f.server.listPanes)
	}
	if _, err := os.Stat(state.SessionStatePath(f.store.Root(), "qm-shell")); !os.IsNotExist(err) {
		t.Errorf("a shell got a state file: %v", err)
	}
}

// A pass error is logged, not returned: the daemon would back off on a return,
// and that backoff only grows.
func TestDeadPaneJobRunKeepsPassingAfterAFailedPass(t *testing.T) {
	f := newDeadPaneFixture(t)
	f.addSession("qm-w1", "working", true, f.dead("%1", time.Minute))
	f.server.listErr = errors.New("server did not answer")
	f.job.interval = 5 * time.Millisecond
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	done := make(chan error, 1)
	go func() { done <- f.job.Run(ctx) }()

	waitFor := func(what string, ok func() bool) {
		t.Helper()
		deadline := time.Now().Add(10 * time.Second)
		for !ok() {
			select {
			case err := <-done:
				t.Fatalf("Run returned %v while waiting for %s", err, what)
			default:
			}
			if time.Now().After(deadline) {
				t.Fatalf("timed out waiting for %s", what)
			}
			time.Sleep(5 * time.Millisecond)
		}
	}
	listPanes := func() int {
		f.server.mu.Lock()
		defer f.server.mu.Unlock()
		return f.server.listPanes
	}
	// Several failing passes in a row, and Run is still going.
	waitFor("three failing passes", func() bool { return listPanes() >= 3 })
	if !f.job.HasWork() {
		t.Error("HasWork is false while a live agent session cannot be read")
	}
	// The server answers again: the next pass marks the row.
	f.server.mu.Lock()
	f.server.listErr = nil
	f.server.mu.Unlock()
	waitFor("the row to be marked", func() bool { return f.row("qm-w1").State == "stopped" })

	cancel()
	if err := <-done; err != nil {
		t.Fatalf("Run = %v, want nil once ctx ends", err)
	}
}

// A process that left cleanly, as a TUI the user quit does, is not reported to a
// master as a death. A killed one is, even where an exit hook called the row
// stopped first.
func TestDeadPaneJobTellsADeathFromAQuit(t *testing.T) {
	for _, tc := range []struct {
		name, status, signal, hook string
		died                       bool
	}{
		{name: "killed", signal: "9", died: true},
		{name: "crashed", status: "1", died: true},
		{name: "quit with no hook", status: "0"},
		{name: "quit, hook ran", status: "0", hook: "SessionEnd"},
		{name: "killed, hook ran", signal: "9", hook: "SessionEnd", died: true},
		{name: "killed, Pi hook ran", signal: "9", hook: "session_shutdown", died: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			f := newDeadPaneFixture(t)
			pane := f.dead("%1", time.Minute)
			pane[3], pane[4] = tc.status, tc.signal
			rowState := "idle"
			if tc.hook != "" {
				rowState = "stopped"
			}
			f.addSession("qm-w1", rowState, true, pane)
			if tc.hook != "" {
				err := state.UpdateAndLogAt(f.store.Root(), "qm-w1", &state.StateEvent{Ts: f.clock, Action: "test"}, func(ss *state.SessionState) bool {
					row := ss.Panes["agent"]
					row.LastKind = tc.hook
					ss.Panes["agent"] = row
					return true
				})
				if err != nil {
					t.Fatal(err)
				}
			}
			if err := f.pass(); err != nil {
				t.Fatal(err)
			}
			row := f.row("qm-w1")
			if row.State != "stopped" || row.DiedAt.IsZero() == tc.died {
				t.Fatalf("row = %q died %v, want stopped, died %v", row.State, row.DiedAt, tc.died)
			}
			if !tc.died {
				return
			}
			// A harness that outlived its launcher writes the row again; the same pane
			// death keeps the same time, so it is told once.
			died := row.DiedAt
			f.setRow("qm-w1", "working")
			f.clock = f.clock.Add(time.Minute)
			if err := f.pass(); err != nil {
				t.Fatal(err)
			}
			if again := f.row("qm-w1"); !again.DiedAt.Equal(died) {
				t.Fatalf("the death moved from %v to %v", died, again.DiedAt)
			}
		})
	}
}
