//go:build linux || darwin

package piheadless

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state/statetest"
)

// While a dialog is held and its report has reached the master, the launcher
// marks it, so the worker-attention job does not alert about the block as well.
// The mark goes when the question is answered.
func TestHeldDialogIsMarkedUntilItIsAnswered(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	h.withDialogs(selectDialog)
	r := h.run()
	h.nextReport()
	statetest.WaitFor(t, "the held-question marker", func() bool { return launcher.QuestionHeld(h.dir) })
	if answered, err := h.answer("red"); err != nil || !answered {
		t.Fatalf("answer = %v, %v", answered, err)
	}
	statetest.WaitFor(t, "the marker to go with the answer", func() bool { return !launcher.QuestionHeld(h.dir) })
	if err := r.stop(t); err != nil {
		t.Fatalf("Run: %v", err)
	}
}

// A dialog whose report did not reach the master is not marked, so the blocked
// alert still tells the master.
func TestDialogWhoseReportFailedIsNotMarked(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	h.opts.Report = func(_ context.Context, text string) error {
		h.reports <- text
		return errors.New("master unreachable")
	}
	h.withDialogs(selectDialog)
	r := h.run()
	h.nextReport()
	logPath := filepath.Join(h.dir, LogName)
	statetest.WaitFor(t, "the failed report to be logged", func() bool {
		data, _ := os.ReadFile(logPath)
		return strings.Contains(string(data), "master unreachable")
	})
	if launcher.QuestionHeld(h.dir) {
		t.Fatal("a question the master was never told about is marked held")
	}
	if err := r.stop(t); err != nil {
		t.Fatalf("Run: %v", err)
	}
}

// The mark goes with the launcher: on the jump to the TUI and on exit.
func TestMarkerIsClearedByTheJumpAndByExit(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "idle")
	h.withDialogs(selectDialog)
	execs := h.captureExec()
	h.run()
	h.nextReport()
	statetest.WaitFor(t, "the held-question marker", func() bool { return launcher.QuestionHeld(h.dir) })
	h.jump(execs)
	if launcher.QuestionHeld(h.dir) {
		t.Fatal("the marker survived the jump to the TUI")
	}

	exiting := newHarness(t, "idle")
	exiting.withDialogs(selectDialog)
	r := exiting.run()
	exiting.nextReport()
	statetest.WaitFor(t, "the held-question marker", func() bool { return launcher.QuestionHeld(exiting.dir) })
	if err := r.stop(t); err != nil {
		t.Fatalf("Run: %v", err)
	}
	if launcher.QuestionHeld(exiting.dir) {
		t.Fatal("the marker survived the launcher")
	}
}
