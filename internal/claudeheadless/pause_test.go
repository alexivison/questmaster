//go:build linux || darwin

package claudeheadless

import (
	"context"
	"strings"
	"sync/atomic"
	"syscall"
	"testing"

	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/state/statetest"
)

func pause(t *testing.T, h *harness) launcher.Response {
	t.Helper()
	resp, err := launcher.Send(context.Background(), h.dir, launcher.OpInterrupt)
	if err != nil {
		t.Fatalf("Send interrupt: %v", err)
	}
	return resp
}

func TestPauseStopsTheTurnAndLeavesClaudeRunning(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		// mode is the fake Claude's: a lone turn, or one with a message queued
		// behind it that starts as soon as the first is stopped.
		mode       string
		interrupts int
		reason     string
	}{
		{mode: "busy", interrupts: 1},
		{mode: "queue", interrupts: 2, reason: launcher.QueuedStoppedReason},
	} {
		t.Run(tc.mode, func(t *testing.T) {
			t.Parallel()
			h := newHarness(t, tc.mode)
			h.opts.Prompt = "long task"
			var failures atomic.Int32
			h.opts.RecordFailure = func(string) error { failures.Add(1); return nil }
			done := startRun(t, h)
			statetest.WaitFor(t, "the turn to start", func() bool { return h.manifestAgent().ActualModel == fakeModelName })
			pid := launcher.ChildPID(h.dir)

			resp := pause(t, h)
			if !resp.OK || resp.Outcome != launcher.OutcomeInterrupted || resp.Reason != tc.reason {
				t.Fatalf("resp = %+v, want interrupted with reason %q", resp, tc.reason)
			}
			log := h.fakeLog()
			if got := strings.Count(log, "control interrupt"); got != tc.interrupts {
				t.Errorf("interrupts = %d, want %d:\n%s", got, tc.interrupts, log)
			}
			if strings.Contains(log, "stdin closed") {
				t.Errorf("the pause closed Claude's stdin:\n%s", log)
			}
			if err := syscall.Kill(pid, 0); err != nil {
				t.Errorf("Claude pid %d is gone after the pause: %v", pid, err)
			}
			if got := h.manifestAgent().Mode; got != state.ModeHeadless {
				t.Errorf("mode = %q, want headless", got)
			}
			select {
			case err := <-done:
				t.Fatalf("the launcher ended: %v", err)
			default:
			}
			if n := failures.Load(); n != 0 {
				t.Errorf("the stopped turn was recorded as a failure %d times", n)
			}
		})
	}
}

func TestPauseWithNoTurnIsIdle(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	startRun(t, h)
	waitForListener(t, h.dir)

	if resp := pause(t, h); !resp.OK || resp.Outcome != launcher.OutcomeIdle {
		t.Fatalf("resp = %+v, want idle", resp)
	}
	if log := h.fakeLog(); strings.Contains(log, "control interrupt") {
		t.Errorf("an idle Claude was interrupted:\n%s", log)
	}
}
