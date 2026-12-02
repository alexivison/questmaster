//go:build linux || darwin

package claudeheadless

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/launcher"
)

// While an AskUserQuestion is held and its report has reached the master, the
// launcher marks it, so the worker-attention job does not alert about the block
// as well. The mark goes when the question is answered.
func TestHeldQuestionIsMarkedUntilItIsAnswered(t *testing.T) {
	t.Parallel()
	h, rep := askHarness(t, "ask", colorQuestion)
	rep.next(t)
	waitFor(t, "the held-question marker", func() bool { return launcher.QuestionHeld(h.dir) })
	if ok, err := launcher.Answer(context.Background(), h.dir, "Blue"); err != nil || !ok {
		t.Fatalf("Answer = %v, %v", ok, err)
	}
	waitFor(t, "the marker to go with the answer", func() bool { return !launcher.QuestionHeld(h.dir) })
}

// A question whose report did not reach the master is not marked, so the blocked
// alert still tells the master.
func TestQuestionWhoseReportFailedIsNotMarked(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "ask")
	h.opts.Env = append(h.opts.Env, "QM_FAKE_ASK=["+colorQuestion+"]")
	h.opts.Prompt = "start"
	rep := newReports()
	rep.err = errors.New("master unreachable")
	h.opts.Report = rep.report
	startRun(t, h)
	rep.next(t)
	logPath := filepath.Join(h.dir, LogName)
	waitFor(t, "the failed report to be logged", func() bool {
		data, _ := os.ReadFile(logPath)
		return strings.Contains(string(data), "master unreachable")
	})
	if launcher.QuestionHeld(h.dir) {
		t.Fatal("a question the master was never told about is marked held")
	}
}

// The mark goes with the question's turn and with the jump to the TUI.
func TestMarkerIsClearedByTheJump(t *testing.T) {
	t.Parallel()
	h := newHarness(t, "ask")
	h.opts.Env = append(h.opts.Env, "QM_FAKE_ASK=["+colorQuestion+"]")
	h.opts.Prompt = "start"
	rep := newReports()
	h.opts.Report = rep.report
	execed := make(chan execCall, 1)
	h.opts.execTUI = func(path string, argv, env []string) error {
		execed <- execCall{path, argv, env}
		return nil
	}
	runErr := startRun(t, h)
	rep.next(t)
	waitFor(t, "the held-question marker", func() bool { return launcher.QuestionHeld(h.dir) })
	if _, err := launcher.Send(context.Background(), h.dir, launcher.OpTUI); err != nil {
		t.Fatalf("Send tui with a question open: %v", err)
	}
	<-execed
	if err := <-runErr; err != nil {
		t.Fatalf("Run: %v", err)
	}
	if launcher.QuestionHeld(h.dir) {
		t.Fatal("the marker survived the jump to the TUI")
	}
}
