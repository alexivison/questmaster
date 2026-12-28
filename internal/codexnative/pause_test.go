//go:build linux || darwin

package codexnative

import (
	"context"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/codexnative/fakecodex"
	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state"
)

func (f *headlessFixture) pause() launcher.Response {
	f.t.Helper()
	ctx, cancel := context.WithTimeout(f.t.Context(), 15*time.Second)
	defer cancel()
	reply, err := launcher.Send(ctx, f.dir, launcher.OpInterrupt)
	if err != nil || !reply.OK {
		f.t.Fatalf("interrupt = %+v, %v", reply, err)
	}
	return reply
}

func TestHeadlessPauseStopsTheTurnAndTakesTheNextMessage(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{ThreadID: "thread-pause", Hang: true}, "idle-server")
	f.opts.Prompt = "long job"
	f.run()
	f.waitLog("turn turn-1 started")
	f.waitReady()
	// A message steered into the turn may be lost with it, so the pause says so.
	if err := SendWithCheck(t.Context(), f.dir, "thread-pause", "also run vet", nil); err != nil {
		t.Fatalf("Send: %v", err)
	}

	reply := f.pause()
	if reply.Outcome != launcher.OutcomeInterrupted || reply.Reason != "A message sent to it during that turn may not have been read." {
		t.Fatalf("reply = %+v, want interrupted with the steered reason", reply)
	}
	if f.fakeP.Load().Active() {
		t.Error("the turn still runs")
	}
	if !f.running() || f.agent().Mode != state.ModeHeadless || f.fakeP.Load().Subscribers() != 1 {
		t.Errorf("the pause left running=%t mode=%q subscribers=%d", f.running(), f.agent().Mode, f.fakeP.Load().Subscribers())
	}
	if got := f.statusTexts(); len(got) != 0 {
		t.Errorf("the stopped turn was recorded as a status: %v", got)
	}

	if err := SendWithCheck(t.Context(), f.dir, "thread-pause", "carry on", nil); err != nil {
		t.Fatalf("Send after the pause: %v", err)
	}
	f.waitLog("turn turn-2 started")
	if reply := f.pause(); reply.Outcome != launcher.OutcomeInterrupted || reply.Reason != "" {
		t.Fatalf("second reply = %+v, want interrupted with no reason", reply)
	}
	if got := len(f.fakeP.Load().Find("turn/interrupt")); got != 2 {
		t.Errorf("turn/interrupt calls = %d, want 2", got)
	}
}

func TestHeadlessPauseWithNoTurnIsIdle(t *testing.T) {
	t.Parallel()
	f := newHeadlessFixture(t, fakecodex.Scenario{ThreadID: "thread-quiet"}, "idle-server")
	f.opts.Prompt = "quick job"
	f.run()
	f.waitLog("turn turn-1 completed")
	f.waitReady()

	if reply := f.pause(); reply.Outcome != launcher.OutcomeIdle {
		t.Fatalf("reply = %+v, want idle", reply)
	}
	f.expectNoCalls("turn/interrupt")
}
