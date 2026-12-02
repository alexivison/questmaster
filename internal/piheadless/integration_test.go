//go:build linux || darwin

package piheadless

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmux/tmuxtest"
)

// TestIntegrationHeadlessPaneStaysEmptyAndJumpsToTUIInPlace runs the real qm
// launcher in a pane of a private tmux server, with the fake Pi as the harness.
// It checks what the unit tests stub: the pane shows nothing while Pi runs
// headless, and a jump replaces the launcher with the TUI in the same pane, with
// the same process id, on the same conversation.
func TestIntegrationHeadlessPaneStaysEmptyAndJumpsToTUIInPlace(t *testing.T) {
	tmuxtest.RequireIntegration(t)
	t.Setenv("SHELL", "/bin/sh")
	qm := filepath.Join(t.TempDir(), "qm")
	build := exec.CommandContext(t.Context(), "go", "build", "-buildvcs=false", "-o", qm, "../..")
	if out, err := build.CombinedOutput(); err != nil {
		t.Fatalf("build qm: %v\n%s", err, out)
	}

	h := newHarness(t, "idle")
	fake, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	runner := tmuxtest.NewRunner(t)
	client := tmux.NewClient(runner)
	command := fmt.Sprintf("exec env QUESTMASTER_SESSION=%s QUESTMASTER_STATE_ROOT=%s QUESTMASTER_RUNTIME_DIR=%s %s=idle %s=%s %s=%s %s agent pi --binary %s --prompt 'do it' -- --model m --thinking low",
		testSession, h.store.Root(), h.dir, fakeEnv, fakeLogEnv, h.log, fakeSessionFileEnv, h.session, qm, fake)
	ctx := context.Background()
	if _, err := runner.Run(ctx, "new-session", "-d", "-s", testSession, "-x", "120", "-y", "30", command); err != nil {
		t.Fatalf("new-session: %v", err)
	}
	target := tmux.SessionTarget(testSession)
	panePID := func() string {
		out, err := runner.Run(ctx, "display-message", "-p", "-t", target, "#{pane_pid}")
		if err != nil {
			t.Fatalf("display-message: %v", err)
		}
		return strings.TrimSpace(out)
	}
	screen := func() string {
		out, err := runner.Run(ctx, "capture-pane", "-p", "-t", target)
		if err != nil {
			t.Fatalf("capture-pane: %v", err)
		}
		return strings.TrimSpace(out)
	}

	waitFor(t, "the launcher to hand Pi its first prompt", func() bool { return h.logHas("cmd prompt do it") })
	waitForListener(t, h.dir)
	if got := screen(); got != "" {
		t.Errorf("the pane shows %q while the worker runs headless", got)
	}
	if alive, err := client.HasSession(ctx, testSession); err != nil || !alive {
		t.Fatalf("session alive = %v, %v", alive, err)
	}
	before := panePID()

	resp, err := launcher.Send(ctx, h.dir, launcher.OpTUI)
	if err != nil || resp.Mode != state.ModeTUI {
		t.Fatalf("jump = %+v, %v", resp, err)
	}
	id := h.manifestAgent().ResumeID
	waitFor(t, "the TUI to show in the pane", func() bool { return strings.Contains(screen(), "FAKE-PI-TUI") })
	got := screen()
	if want := "--model m --thinking low --session-id " + id; !strings.Contains(got, want) {
		t.Errorf("the TUI was started with %q, want %q in it", got, want)
	}
	if strings.Contains(got, "rpc") {
		t.Errorf("the TUI was started in RPC mode: %q", got)
	}
	if after := panePID(); after != before {
		t.Errorf("pane process changed from %s to %s; the launcher should exec into the TUI", before, after)
	}
	if h.manifestAgent().Mode != state.ModeTUI {
		t.Errorf("mode = %q, want tui", h.manifestAgent().Mode)
	}
	if !h.logHas("cmd abort") || !h.logHas("stdin closed") {
		t.Errorf("headless Pi was not stopped in order:\n%s", h.fakeLog())
	}
	// The launcher is gone: its socket no longer answers.
	waitFor(t, "the launcher socket to go", func() bool {
		_, err := launcher.Send(ctx, h.dir, launcher.OpTUI)
		return err != nil
	})
}
