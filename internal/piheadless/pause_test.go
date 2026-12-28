//go:build linux || darwin

package piheadless

import (
	"context"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/launcher"
)

func pause(t *testing.T, h *harness) launcher.Response {
	t.Helper()
	resp, err := launcher.Send(context.Background(), h.dir, launcher.OpInterrupt)
	if err != nil {
		t.Fatalf("Send interrupt: %v", err)
	}
	return resp
}

func TestPause(t *testing.T) {
	t.Parallel()
	for name, tc := range map[string]struct {
		env     []string
		outcome string
		reason  string
		aborts  bool
	}{
		"mid-turn": {env: []string{fakeStreamingEnv + "=1"}, outcome: launcher.OutcomeInterrupted, aborts: true},
		"idle":     {outcome: launcher.OutcomeIdle},
		"compacting": {env: []string{fakeStreamingEnv + "=1", fakeCompactingEnv + "=1"}, outcome: launcher.OutcomeRefused,
			reason: "Pi is compacting its context; pause it again when that is done."},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			h := newHarness(t, "idle")
			h.setEnv(tc.env...)
			r := h.run()

			resp := pause(t, h)
			if !resp.OK || resp.Outcome != tc.outcome || resp.Reason != tc.reason {
				t.Fatalf("resp = %+v, want %s %q", resp, tc.outcome, tc.reason)
			}
			log := h.fakeLog()
			if got := strings.Contains(log, "cmd abort"); got != tc.aborts {
				t.Errorf("abort sent = %t, want %t:\n%s", got, tc.aborts, log)
			}
			// Clearing the queue would drop what was sent to Pi.
			if strings.Contains(log, "cmd clear_queue") || strings.Contains(log, "stdin closed") {
				t.Errorf("the pause did more than abort:\n%s", log)
			}
			// Pi still takes commands.
			if again := pause(t, h); again != resp {
				t.Errorf("second pause = %+v, want %+v", again, resp)
			}
			select {
			case <-r.done:
				t.Fatalf("the launcher ended: %v", r.err)
			default:
			}
		})
	}
}

func TestPauseWithAQuestionOpenIsRefused(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	h.setEnv(fakeStreamingEnv + "=1")
	h.withDialogs(selectDialog)
	h.run()
	h.nextReport()

	resp := pause(t, h)
	if resp.Outcome != launcher.OutcomeRefused || resp.Reason != "Pi is waiting on an answer to a question." {
		t.Fatalf("resp = %+v, want refused for the question", resp)
	}
	if log := h.fakeLog(); strings.Contains(log, "cmd abort") || strings.Contains(log, "ui ") {
		t.Errorf("the question was disturbed:\n%s", log)
	}
}
