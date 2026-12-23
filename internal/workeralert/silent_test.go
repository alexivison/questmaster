//go:build linux || darwin

package workeralert

import (
	"context"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/message"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

var harnesses = []string{"claude", "codex", "pi"}

// finished is a worker briefed a minute before its turn ended at blockedAt.
func finished() state.PaneState {
	return state.PaneState{Role: "agent", State: "done", BriefedAt: blockedAt.Add(-time.Minute), TurnEndedAt: blockedAt, LastEvent: blockedAt}
}

// silentFixture is newAlertFixture with the worker on harness, holding pane, and the
// clock at after past blockedAt.
func silentFixture(t *testing.T, harness string, pane state.PaneState, after time.Duration) (*Job, *alertRunner, *time.Time) {
	t.Helper()
	j, runner := newAlertFixture(t)
	if err := j.store.Update("qm-worker", func(m *state.Manifest) { m.Agents[0].Name = harness }); err != nil {
		t.Fatal(err)
	}
	writePane(t, j.store.Root(), "qm-worker", pane)
	now := blockedAt.Add(after)
	j.now = func() time.Time { return now }
	return j, runner, &now
}

// restarted is the job a restarted daemon starts, on the same clock.
func restarted(j *Job) *Job {
	next := NewJob(j.store, j.router)
	next.now = j.now
	return next
}

func TestSilentWorkerAlert(t *testing.T) {
	t.Parallel()
	brief := blockedAt.Add(-time.Minute)
	with := func(change func(*state.PaneState)) state.PaneState {
		pane := finished()
		change(&pane)
		return pane
	}
	for _, tc := range []struct {
		name    string
		pane    state.PaneState
		after   time.Duration
		watched bool
		want    bool
	}{
		{name: "spawn brief never answered", pane: finished(), after: silentGrace, want: true},
		{name: "not yet a minute", pane: finished(), after: silentGrace - time.Second},
		{name: "idle", pane: with(func(p *state.PaneState) { p.State = "idle" }), after: silentGrace, want: true},
		{name: "restarted and settled", pane: with(func(p *state.PaneState) { p.State = "starting" }), after: silentGrace, want: true},
		{name: "working again", pane: with(func(p *state.PaneState) { p.State, p.LastWorkActivity = "working", blockedAt }), after: silentGrace},
		{name: "never briefed", pane: with(func(p *state.PaneState) { p.BriefedAt = time.Time{} }), after: time.Hour},
		{name: "no turn end yet", pane: with(func(p *state.PaneState) { p.TurnEndedAt = time.Time{} }), after: time.Hour},
		{name: "instructions after the turn end", pane: with(func(p *state.PaneState) {
			p.LastExchangeKind, p.LastExchangeAt = "instructions", blockedAt.Add(time.Second)
		}), after: time.Hour},
		{name: "instructions answered by no report", pane: with(func(p *state.PaneState) {
			p.LastExchangeKind, p.LastExchangeAt = "instructions", blockedAt.Add(-time.Second)
		}), after: silentGrace, want: true},
		{name: "reported then done", pane: with(func(p *state.PaneState) {
			p.LastExchangeKind, p.LastExchangeAt = "report", blockedAt.Add(-time.Second)
		}), after: time.Hour},
		{name: "background task running", pane: with(func(p *state.PaneState) { p.BackgroundTasks = []string{"b1"} }), after: time.Hour},
		{name: "sub-agent running", pane: with(func(p *state.PaneState) { p.ActiveSubagents = map[string]string{"a1": "Explore"} }), after: time.Hour},
		{name: "background task finished just now", pane: with(func(p *state.PaneState) { p.WorkEndedAt = blockedAt.Add(time.Minute) }), after: time.Minute + silentGrace - time.Second},
		{name: "background task finished a minute ago", pane: with(func(p *state.PaneState) { p.WorkEndedAt = blockedAt.Add(time.Minute) }), after: time.Minute + silentGrace, want: true},
		{name: "PR watch waits", pane: finished(), after: inactivityThreshold - time.Second, watched: true},
		{name: "PR watch for half an hour", pane: finished(), after: inactivityThreshold, watched: true, want: true},
		{name: "cron waits", pane: with(func(p *state.PaneState) { p.SessionCrons = []string{"c1"} }), after: inactivityThreshold - time.Second},
		{name: "cron for half an hour", pane: with(func(p *state.PaneState) { p.SessionCrons = []string{"c1"} }), after: inactivityThreshold, want: true},
		{name: "already told about these instructions", pane: with(func(p *state.PaneState) { p.SilentAlertedFor = brief }), after: time.Hour},
		{name: "closed on purpose", pane: with(func(p *state.PaneState) { p.State = "stopped" }), after: time.Hour},
	} {
		for _, harness := range harnesses {
			t.Run(harness+"/"+tc.name, func(t *testing.T) {
				t.Parallel()
				j, runner, _ := silentFixture(t, harness, tc.pane, tc.after)
				if tc.watched {
					if _, err := state.WatchPullRequest(j.store.Root(), "qm-worker", state.PullRequest{Key: "github.com/example/app#1", Host: "github.com", Owner: "example", Repo: "app", Number: 1}, blockedAt); err != nil {
						t.Fatal(err)
					}
				}
				step(t, j)
				step(t, j)
				step(t, restarted(j))
				want := 0
				if tc.want {
					want = 1
				}
				if len(runner.sends) != want {
					t.Fatalf("sends = %q, want %d", runner.sends, want)
				}
				if tc.want && !strings.HasPrefix(runner.sends[0], "[WORKER SILENT:qm-worker] ") {
					t.Fatalf("alert = %q", runner.sends[0])
				}
			})
		}
	}
}

func TestSilentAlertText(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name        string
		interrupted bool
		messageAt   time.Duration
		want        []string
		without     string
	}{
		{name: "finished", want: []string{`Worker "Parser fix" finished its turn`, "Last message: All done. Tests pass.\n", "questmaster session read qm-worker"}},
		{name: "interrupted", interrupted: true, want: []string{`Worker "Parser fix" was interrupted`, "has not reported since your latest instructions"}},
		{name: "older message", messageAt: -2 * time.Minute, want: []string{"finished its turn"}, without: "Last message"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			pane := finished()
			pane.TurnInterrupted = tc.interrupted
			pane.LastMessage, pane.LastMessageAt = "All done.\n\x1b\tTests pass.", blockedAt.Add(tc.messageAt)
			j, runner, _ := silentFixture(t, "claude", pane, silentGrace)
			step(t, j)
			if len(runner.sends) != 1 {
				t.Fatalf("sends = %q", runner.sends)
			}
			for _, want := range tc.want {
				if !strings.Contains(runner.sends[0], want) {
					t.Errorf("alert missing %q: %q", want, runner.sends[0])
				}
			}
			if tc.without != "" && strings.Contains(runner.sends[0], tc.without) {
				t.Errorf("alert holds %q: %q", tc.without, runner.sends[0])
			}
		})
	}
	if got := oneLine(strings.Repeat("é", previewRunes+1)); got != strings.Repeat("é", previewRunes)+"…" {
		t.Fatalf("oneLine did not cap: %d runes", len([]rune(got)))
	}
}

// A report or new instructions re-arm the alert; another silent turn does not.
func TestSilentAlertOncePerInstruction(t *testing.T) {
	t.Parallel()
	j, runner, now := silentFixture(t, "claude", finished(), silentGrace)
	root := j.store.Root()
	exchange := func(kind string) {
		t.Helper()
		*now = now.Add(time.Minute)
		if err := workerfeed.RecordChatEntryAt(root, "qm-worker", kind, "text", *now); err != nil {
			t.Fatal(err)
		}
	}
	endTurn := func() {
		t.Helper()
		*now = now.Add(time.Minute)
		pane := loadPane(t, root, "qm-worker")
		pane.TurnEndedAt = *now
		writePane(t, root, "qm-worker", pane)
		*now = now.Add(silentGrace)
		step(t, j)
	}
	step(t, j)
	endTurn()
	if len(runner.sends) != 1 {
		t.Fatalf("another silent turn alerted again: %q", runner.sends)
	}
	exchange("report")
	endTurn()
	if len(runner.sends) != 1 {
		t.Fatalf("a reporting worker alerted: %q", runner.sends)
	}
	exchange("instructions")
	step(t, j)
	if len(runner.sends) != 1 {
		t.Fatalf("alerted before a turn ended: %q", runner.sends)
	}
	endTurn()
	if len(runner.sends) != 2 {
		t.Fatalf("new instructions did not re-arm: %q", runner.sends)
	}
}

func TestSilentAlertIsDroppedWhenTheWorkerResumes(t *testing.T) {
	t.Parallel()
	j, runner, _ := silentFixture(t, "claude", finished(), silentGrace)
	resumed := false
	send := j.send
	j.send = func(ctx context.Context, id, text string, check func() error) (message.Delivery, error) {
		if !resumed {
			resumed = true
			pane := finished()
			pane.State, pane.LastWorkActivity = "working", blockedAt.Add(time.Minute)
			writePane(t, j.store.Root(), "qm-worker", pane)
		}
		return send(ctx, id, text, check)
	}
	step(t, j)
	if len(runner.sends) != 0 || !loadPane(t, j.store.Root(), "qm-worker").SilentAlertedFor.IsZero() {
		t.Fatalf("an obsolete alert was sent or acknowledged: %q", runner.sends)
	}
}

func TestStoppedWorkerAlert(t *testing.T) {
	t.Parallel()
	const launcherError = "Claude exited: exit status 1"
	for _, tc := range []struct {
		name     string
		reported bool
		die      func(t *testing.T, root, harness string)
		want     []string
	}{
		{
			name: "pane died",
			die: func(t *testing.T, root, harness string) {
				if err := state.MarkAgentPaneDiedAt(root, "qm-worker", harness, "the agent process ended without reporting (signal 9)", blockedAt, blockedAt); err != nil {
					t.Fatal(err)
				}
			},
			want: []string{`Worker "Parser fix" died: the agent process ended without reporting (signal 9)`, "It had not reported"},
		},
		{
			name: "launcher failure after a report", reported: true,
			die: func(t *testing.T, root, harness string) {
				pane := loadPane(t, root, "qm-worker")
				pane.State, pane.Activity, pane.LastKind, pane.DiedAt = "stopped", launcherError, "LauncherFailure", blockedAt
				writePane(t, root, "qm-worker", pane)
			},
			want: []string{"died: " + launcherError, "It had reported"},
		},
		{
			name: "relaunch failed",
			die: func(t *testing.T, root, harness string) {
				if err := state.MarkAgentStoppedAt(root, "qm-worker", harness, "start the headless launcher: no such file", blockedAt); err != nil {
					t.Fatal(err)
				}
			},
			want: []string{"died: start the headless launcher: no such file"},
		},
		{
			name: "quit from its TUI",
			die: func(t *testing.T, root, harness string) {
				if err := state.MarkAgentPaneDiedAt(root, "qm-worker", harness, "the agent process ended without reporting (exit 0)", time.Time{}, blockedAt); err != nil {
					t.Fatal(err)
				}
			},
		},
	} {
		for _, harness := range harnesses {
			t.Run(harness+"/"+tc.name, func(t *testing.T) {
				t.Parallel()
				pane := finished()
				if tc.reported {
					pane.LastExchangeKind, pane.LastExchangeAt = "report", blockedAt
				}
				j, runner, now := silentFixture(t, harness, pane, 0)
				tc.die(t, j.store.Root(), harness)
				step(t, j)
				*now = now.Add(time.Hour)
				step(t, j)
				step(t, restarted(j))
				if len(tc.want) == 0 {
					if len(runner.sends) != 0 {
						t.Fatalf("sends = %q, want none", runner.sends)
					}
					return
				}
				if len(runner.sends) != 1 {
					t.Fatalf("sends = %q, want one", runner.sends)
				}
				for _, want := range append(tc.want, "[WORKER STOPPED:qm-worker]", "questmaster session read qm-worker") {
					if !strings.Contains(runner.sends[0], want) {
						t.Errorf("alert missing %q: %q", want, runner.sends[0])
					}
				}
				// The row written again for the same death tells nothing new.
				pane = loadPane(t, j.store.Root(), "qm-worker")
				if err := state.MarkAgentPaneDiedAt(j.store.Root(), "qm-worker", harness, "signal 9", pane.DiedAt, *now); err != nil {
					t.Fatal(err)
				}
				step(t, j)
				if len(runner.sends) != 1 {
					t.Fatalf("one death was told twice: %q", runner.sends)
				}
				// A second death of the same worker is told again.
				if err := state.MarkAgentPaneDiedAt(j.store.Root(), "qm-worker", harness, "signal 9", *now, *now); err != nil {
					t.Fatal(err)
				}
				step(t, j)
				if len(runner.sends) != 2 {
					t.Fatalf("a later death was not told: %q", runner.sends)
				}
			})
		}
	}
}

// A session that went away, closed or deleted or lost with its server, tells nobody.
func TestGoneWorkersDoNotAlert(t *testing.T) {
	t.Parallel()
	pane := finished()
	pane.State, pane.DiedAt = "stopped", blockedAt
	for _, p := range []state.PaneState{finished(), pane} {
		j, runner, _ := silentFixture(t, "claude", p, time.Hour)
		// Its recorded server no longer lists it.
		if err := j.store.Update("qm-worker", func(m *state.Manifest) { m.TmuxServer = "dev_previous" }); err != nil {
			t.Fatal(err)
		}
		step(t, j)
		if len(runner.sends) != 0 {
			t.Fatalf("sends = %q, want none", runner.sends)
		}
	}
}
