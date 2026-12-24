package tmux_test

// Integration tests run real tmux, but only on private sockets (tmuxtest.NewRunner,
// or a -L label under its directory), and only when QUESTMASTER_TMUX_INTEGRATION=1.
//
// This file is package tmux_test because it imports tmuxtest, which imports
// internal/tmux; the package-internal tests cannot import it without a cycle.

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmux/tmuxtest"
	"github.com/alexivison/questmaster/internal/tuiscreen"
)

const (
	// Real tmux startup and process exit are scheduler-dependent; this is a
	// watchdog for the private server, not an assertion about its latency.
	serverExitTimeout = 30 * time.Second
	serverExitPoll    = 50 * time.Millisecond
)

func TestIntegrationPrivateServerRoundTrip(t *testing.T) {
	t.Parallel()
	tmuxtest.RequireIntegration(t)
	runner := tmuxtest.NewRunner(t)
	client := tmux.NewClient(runner)
	ctx := t.Context()
	const name = "qm-roundtrip"

	pane, err := client.NewSession(ctx, name, "work", t.TempDir())
	if err != nil {
		t.Fatalf("NewSession: %v", err)
	}
	// Exercise session deletion without also racing the server's automatic
	// exit after its last session. Cleanup owns the server shutdown and needs
	// to read its PID before stopping it.
	mustRun(t, runner, "set-option", "-g", "exit-empty", "off")
	if got, err := runner.Run(ctx, "display-message", "-t", tmux.SessionTarget(name), "-p", "#{pane_id}"); err != nil || got != pane {
		t.Fatalf("NewSession pane = %q, session's pane = %q (%v)", pane, got, err)
	}
	assertHasSession(t, client, name, true)
	if err := client.KillSession(ctx, name); err != nil {
		t.Fatalf("KillSession: %v", err)
	}
	assertHasSession(t, client, name, false)
}

func TestIntegrationPrivateServerIsStoppedOnCleanup(t *testing.T) {
	t.Parallel()
	tmuxtest.RequireIntegration(t)
	var serverPID string

	// The subtest's cleanup kills its server before t.Run returns.
	t.Run("server", func(t *testing.T) {
		runner := tmuxtest.NewRunner(t)
		if _, err := runner.Run(t.Context(), "new-session", "-d", "-s", "qm-cleanup", "sleep 60"); err != nil {
			t.Fatalf("new-session: %v", err)
		}
		pid, err := runner.Run(t.Context(), "display-message", "-p", "#{pid}")
		if err != nil {
			t.Fatalf("display-message: %v", err)
		}
		serverPID = pid
	})

	waitForServerExit(t, serverPID)
}

// TestIntegrationExplicitSelectorOverridesInheritedTMUX settles open question 7:
// on the installed tmux, an explicit -S or -L wins over an inherited TMUX.
// TMUX here names a second private server, so a command that followed TMUX
// would land there and the assertions would fail.
func TestIntegrationExplicitSelectorOverridesInheritedTMUX(t *testing.T) {
	t.Parallel()
	tmuxtest.RequireIntegration(t)
	target := tmuxtest.NewRunner(t)
	inherited := tmuxtest.NewRunner(t)
	mustRun(t, inherited, "new-session", "-d", "-s", "on_inherited", "sleep 60")
	inheritedPID := mustRun(t, inherited, "display-message", "-p", "#{pid}")
	inheritedTMUX := fmt.Sprintf("%s,%s,0", inherited.Socket(), inheritedPID)
	mustRun(t, target, "new-session", "-d", "-s", "on_target", "sleep 60")

	t.Run("explicit -S", func(t *testing.T) {
		if out, err := runWithInheritedTMUX(t.Context(), inheritedTMUX, "", "-S", target.Socket(), "new-session", "-d", "-s", "marker_socket", "sleep 60"); err != nil {
			t.Fatalf("new-session -S with inherited TMUX: %v: %s", err, out)
		}
		assertSessions(t, target, "on_target", "marker_socket")
		assertSessions(t, inherited, "on_inherited")
	})

	t.Run("explicit -L", func(t *testing.T) {
		const label = "qmlabel"
		// -L sockets live under TMUX_TMPDIR, which the target's private dir
		// holds, so this server is private too.
		tmpdir := filepath.Dir(target.Socket())
		t.Cleanup(func() {
			_, _ = runWithInheritedTMUX(context.Background(), inheritedTMUX, tmpdir, "-L", label, "kill-server")
		})
		if out, err := runWithInheritedTMUX(t.Context(), inheritedTMUX, tmpdir, "-L", label, "new-session", "-d", "-s", "marker_label", "sleep 60"); err != nil {
			t.Fatalf("new-session -L with inherited TMUX: %v: %s", err, out)
		}
		out, err := runWithInheritedTMUX(t.Context(), inheritedTMUX, tmpdir, "-L", label, "list-sessions", "-F", "#{session_name}")
		if err != nil {
			t.Fatalf("list-sessions -L: %v: %s", err, out)
		}
		if !strings.Contains(out, "marker_label") {
			t.Fatalf("-L server sessions = %q, want marker_label", out)
		}
		assertSessions(t, inherited, "on_inherited")
	})
}

func TestIntegrationSetManagedPaneTitleDisplaysZero(t *testing.T) {
	t.Parallel()
	tmuxtest.RequireIntegration(t)
	runner := tmuxtest.NewRunner(t)
	mustRun(t, runner, "new-session", "-d", "-s", "qm-title-zero", "sleep 60")
	mustRun(t, runner, "set-option", "-wg", "pane-border-format", "#{pane_title}")
	client := tmux.NewClient(runner)
	if err := client.SetManagedPaneTitle(t.Context(), "qm-title-zero:0.0", "0"); err != nil {
		t.Fatal(err)
	}
	if err := client.SelectPaneTitle(t.Context(), "qm-title-zero:0.0", "Native"); err != nil {
		t.Fatal(err)
	}
	visible := mustRun(t, runner, "display-message", "-t", "qm-title-zero:0.0", "-p", "#{E:#{pane-border-format}}")
	if visible != "0" {
		t.Fatalf("pane border title = %q, want Questmaster title 0", visible)
	}
}

func TestIntegrationSetManagedPaneTitleOverridesPaneLocalFormat(t *testing.T) {
	t.Parallel()
	tmuxtest.RequireIntegration(t)
	runner := tmuxtest.NewRunner(t)
	mustRun(t, runner, "new-session", "-d", "-s", "qm-title-local", "sleep 60")
	const target = "qm-title-local:0.0"
	if _, err := runner.Run(t.Context(), "set-option", "-p", "-t", target, "pane-border-format", "#{pane_title}"); err != nil {
		t.Skipf("tmux does not support pane-local border formats: %v", err)
	}
	client := tmux.NewClient(runner)
	if err := client.SetManagedPaneTitle(t.Context(), target, "Questmaster"); err != nil {
		t.Fatal(err)
	}
	if err := client.SelectPaneTitle(t.Context(), target, "Native"); err != nil {
		t.Fatal(err)
	}
	visible := mustRun(t, runner, "display-message", "-t", target, "-p", "#{E:#{pane-border-format}}")
	if visible != "Questmaster" {
		t.Fatalf("pane border title = %q, want Questmaster title", visible)
	}
}

// A bare tmux target matches by prefix: has-session -t qm-123 finds qm-123-456.
// HasSession must report only the session it names.
func TestIntegrationHasSessionIsExact(t *testing.T) {
	t.Parallel()
	tmuxtest.RequireIntegration(t)
	runner := tmuxtest.NewRunner(t)
	mustRun(t, runner, "new-session", "-d", "-s", "qm-123-456", "sleep 60")
	client := tmux.NewClient(runner)

	assertHasSession(t, client, "qm-123", false)
	assertHasSession(t, client, "qm-123-456", true)
}

// Every call that names a session, or a pane in it, must miss a live session
// whose name only starts with that name. Each call below reached the sibling
// while targets were bare names.
func TestIntegrationSessionTargetsMissAPrefixSibling(t *testing.T) {
	t.Parallel()
	tmuxtest.RequireIntegration(t)
	runner := tmuxtest.NewRunner(t)
	const base, sibling = "qm-123", "qm-123-456"
	mustRun(t, runner, "new-session", "-d", "-s", sibling, "sleep 60")
	mustRun(t, runner, "set-environment", "-t", sibling, "MARK", "sibling")
	siblingPID := mustRun(t, runner, "display-message", "-t", sibling, "-p", "#{pane_pid}")
	client := tmux.NewClient(runner)
	client.SendTimeout = time.Second
	ctx := t.Context()
	basePane := tmux.PaneTarget(base, tmux.WindowWorkspace, 0)

	if err := client.SetEnvironment(ctx, base, "MARK", "base"); err == nil {
		t.Error("SetEnvironment on a missing session succeeded")
	}
	if value, ok, err := client.ShowEnvironment(ctx, base, "MARK"); err != nil || ok {
		t.Errorf("ShowEnvironment on a missing session = %q, %v, %v; want not set", value, ok, err)
	}
	if _, err := client.ListPanes(ctx, base); err == nil {
		t.Error("ListPanes on a missing session succeeded")
	}
	if _, err := client.Capture(ctx, basePane, 5); err == nil {
		t.Error("Capture of a missing session's pane succeeded")
	}
	if err := client.SetPaneOption(ctx, basePane, tmux.PaneRoleOption, tmux.RoleAgent); err == nil {
		t.Error("SetPaneOption on a missing session's pane succeeded")
	}
	if result := client.Send(ctx, t.TempDir(), basePane, "typed into the wrong session"); result.Submitted {
		t.Error("Send to a missing session's pane was submitted")
	}
	if err := client.RespawnPane(ctx, basePane, t.TempDir(), "sleep 60"); err == nil {
		t.Error("RespawnPane of a missing session's pane succeeded")
	}
	if err := client.KillSession(ctx, base); err != nil {
		t.Errorf("KillSession of a missing session: %v", err)
	}

	assertSessions(t, runner, sibling)
	if got := mustRun(t, runner, "show-environment", "-t", sibling, "MARK"); got != "MARK=sibling" {
		t.Errorf("sibling environment = %q, want MARK=sibling", got)
	}
	if got := mustRun(t, runner, "display-message", "-t", sibling, "-p", "#{pane_pid}|#{@party_role}"); got != siblingPID+"|" {
		t.Errorf("sibling pane pid|role = %q, want %s| (respawned or tagged)", got, siblingPID)
	}
	if got := mustRun(t, runner, "show-hooks", "-t", sibling, "session-closed"); got != "" {
		t.Errorf("sibling session-closed hook = %q, want none", got)
	}
	if got := mustRun(t, runner, "capture-pane", "-t", sibling, "-p"); strings.Contains(got, "wrong session") {
		t.Errorf("sibling pane received text: %q", got)
	}
}

// The audit probe follows tmux's directory rule, reads an existing private
// server, and leaves a missing socket absent. All mutations use tmuxtest's -S.
func TestIntegrationDefaultProbeOnlyListsOnPrivateSocket(t *testing.T) {
	tmuxtest.RequireIntegration(t)
	runner := tmuxtest.NewRunner(t)
	base := filepath.Dir(tmuxtest.NewRunner(t).Socket())
	t.Setenv("TMUX_TMPDIR", base)
	socket := filepath.Join(base, fmt.Sprintf("tmux-%d", os.Getuid()), "default")
	if err := os.MkdirAll(filepath.Dir(socket), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(runner.Socket(), socket); err != nil {
		t.Fatal(err)
	}
	if ids, present, err := tmux.ProbeDefaultSessions(t.Context()); err != nil || present || len(ids) != 0 {
		t.Fatalf("missing probe: ids=%v present=%v err=%v", ids, present, err)
	}
	if _, err := os.Stat(runner.Socket()); !os.IsNotExist(err) {
		t.Fatalf("probe started server: %v", err)
	}
	mustRun(t, runner, "new-session", "-d", "-s", "shell-example", "sleep 60")
	mustRun(t, runner, "new-session", "-d", "-s", "qm-example", "sleep 60")
	ids, present, err := tmux.ProbeDefaultSessions(t.Context())
	if err != nil || !present || len(ids) != 2 {
		t.Fatalf("live probe: ids=%v present=%v err=%v", ids, present, err)
	}
	assertSessions(t, runner, "shell-example", "qm-example")
}

// A tmux client in the C locale rewrites tabs in its output to "_". Readers
// that split on a tab then see one field, so RolePane reports the agent pane as
// missing and a Continue does nothing. Server.Run forces UTF-8.
func TestIntegrationReadersParseTabsInTheCLocale(t *testing.T) {
	tmuxtest.RequireIntegration(t)
	runner := tmuxtest.NewRunner(t)
	mustRun(t, runner, "new-session", "-d", "-s", "qm-example", "sleep 60")
	mustRun(t, runner, "set-option", "-p", "-t", "qm-example", tmux.PaneRoleOption, "agent")
	t.Setenv("LC_ALL", "C")
	t.Setenv("LANG", "")
	t.Setenv("LC_CTYPE", "")
	client := tmux.NewClient(tmux.SocketServer(runner.Socket()))
	ctx := t.Context()

	pane, err := client.RolePane(ctx, "qm-example", "agent")
	if err != nil || pane.Dead || pane.ID == "" {
		t.Fatalf("RolePane = %+v, %v", pane, err)
	}
	pid, canonical, err := client.PaneIdentity(ctx, pane.ID)
	if err != nil || pid <= 0 || !strings.HasPrefix(canonical, "qm-example:") || !strings.HasSuffix(canonical, "."+pane.ID) {
		t.Fatalf("PaneIdentity = %d, %q, %v", pid, canonical, err)
	}
}

// A killed agent leaves a dead pane (remain-on-exit) that ListAgentPanes reports
// with how it ended and when, next to a live agent pane of another session.
func TestIntegrationListAgentPanesReportsADeadPane(t *testing.T) {
	tmuxtest.RequireIntegration(t)
	runner := tmuxtest.NewRunner(t)
	mustRun(t, runner, "new-session", "-d", "-s", "qm-live", "sleep 60")
	mustRun(t, runner, "set-option", "-g", "remain-on-exit", "on")
	mustRun(t, runner, "set-option", "-p", "-t", "qm-live", tmux.PaneRoleOption, "agent")
	mustRun(t, runner, "new-session", "-d", "-s", "qm-dead", "sleep 1; exit 3")
	mustRun(t, runner, "set-option", "-p", "-t", "qm-dead", tmux.PaneRoleOption, "agent")
	client := tmux.NewClient(tmux.SocketServer(runner.Socket()))
	ctx := t.Context()

	var live, dead tmux.AgentPane
	deadline := time.Now().Add(5 * time.Second)
	for {
		panes, err := client.ListAgentPanes(ctx)
		if err != nil {
			t.Fatal(err)
		}
		bySession := map[string]tmux.AgentPane{}
		for _, p := range panes {
			bySession[p.Session] = p
		}
		live, dead = bySession["qm-live"], bySession["qm-dead"]
		// Wait for the death time, not the dead flag: tmux before 3.7 calls a
		// pane dead before it has the exit status and the time.
		if !dead.DeadAt.IsZero() || time.Now().After(deadline) {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	if live.ID == "" || live.Dead {
		t.Errorf("live pane = %+v, want a live pane", live)
	}
	if !dead.Dead || dead.Exit != "exit 3" || dead.DeadAt.IsZero() || time.Since(dead.DeadAt) > time.Minute {
		t.Errorf("dead pane = %+v, want dead with exit 3 and a recent death time", dead)
	}
}

// An inherited TMUX names the caller's own server. A Server must still run
// every call on the server it selects.
func TestIntegrationInheritedTMUXDoesNotSteerAServer(t *testing.T) {
	tmuxtest.RequireIntegration(t)
	selected := tmuxtest.NewRunner(t)
	inherited := tmuxtest.NewRunner(t)
	mustRun(t, selected, "new-session", "-d", "-s", "qm-on-selected", "sleep 60")
	mustRun(t, inherited, "new-session", "-d", "-s", "qm-on-inherited", "sleep 60")
	inheritedPID := mustRun(t, inherited, "display-message", "-p", "#{pid}")
	t.Setenv("TMUX", fmt.Sprintf("%s,%s,0", inherited.Socket(), inheritedPID))
	t.Setenv("TMUX_PANE", mustRun(t, inherited, "display-message", "-t", "qm-on-inherited", "-p", "#{pane_id}"))
	client := tmux.NewClient(tmux.SocketServer(selected.Socket()))
	ctx := t.Context()

	assertHasSession(t, client, "qm-on-inherited", false)
	if _, err := client.NewSession(ctx, "qm-created", "", t.TempDir()); err != nil {
		t.Fatalf("NewSession: %v", err)
	}
	if err := client.SetEnvironment(ctx, "qm-created", "MARK", "selected"); err != nil {
		t.Fatalf("SetEnvironment: %v", err)
	}
	if err := client.KillSession(ctx, "qm-on-inherited"); err != nil {
		t.Fatalf("KillSession: %v", err)
	}

	assertSessions(t, selected, "qm-on-selected", "qm-created")
	assertSessions(t, inherited, "qm-on-inherited")
	if got := mustRun(t, selected, "show-environment", "-t", "qm-created", "MARK"); got != "MARK=selected" {
		t.Errorf("MARK on the selected server = %q", got)
	}
}

// Commands run without the caller's TMUX_PANE, so tmux cannot tell which client
// is the caller's. SwitchClient finds it from the caller's pane: the client
// showing that pane's session. A pane on another server has none.
func TestIntegrationSwitchClientMovesTheCallersClient(t *testing.T) {
	tmuxtest.RequireIntegration(t)
	runner := tmuxtest.NewRunner(t)
	mustRun(t, runner, "new-session", "-d", "-s", "qm-from", "sleep 60")
	mustRun(t, runner, "new-session", "-d", "-s", "qm-other", "sleep 60")
	mustRun(t, runner, "new-session", "-d", "-s", "qm-to", "sleep 60")
	startControlClient(t, runner, "qm-other")
	caller := startControlClient(t, runner, "qm-from")
	serverPID := mustRun(t, runner, "display-message", "-p", "#{pid}")
	callerPane := mustRun(t, runner, "display-message", "-t", "qm-from", "-p", "#{pane_id}")
	client := tmux.NewClient(runner)
	ctx := t.Context()

	t.Run("on another server", func(t *testing.T) {
		t.Setenv("TMUX", fmt.Sprintf("%s,%s,0", filepath.Join(t.TempDir(), "other.sock"), serverPID))
		t.Setenv("TMUX_PANE", callerPane)
		if err := client.SwitchClient(ctx, "qm-to"); err == nil {
			t.Fatal("SwitchClient succeeded for a pane on another server")
		}
		assertClientSessions(t, runner, "qm-from", "qm-other")
	})

	t.Run("on this server", func(t *testing.T) {
		t.Setenv("TMUX", fmt.Sprintf("%s,%s,0", runner.Socket(), serverPID))
		t.Setenv("TMUX_PANE", callerPane)
		if err := client.SwitchClient(ctx, "qm-to"); err != nil {
			t.Fatalf("SwitchClient: %v", err)
		}
		if got := mustRun(t, runner, "display-message", "-c", caller, "-p", "#{client_session}"); got != "qm-to" {
			t.Errorf("caller's client shows %s, want qm-to", got)
		}
		assertClientSessions(t, runner, "qm-other", "qm-to")
	})
}

// Two senders to one pane must not interleave: each message's text and Enter
// go in together. cat prints every line it reads, so interleaved sends come
// back as one line holding both texts.
func TestIntegrationConcurrentSendsStaySeparate(t *testing.T) {
	t.Parallel()
	tmuxtest.RequireIntegration(t)
	runner := tmuxtest.NewRunner(t)
	mustRun(t, runner, "new-session", "-d", "-s", "qm-cat", "-x", "200", "-y", "50", "cat")
	client := tmux.NewClient(runner)
	target := tmux.PaneTarget("qm-cat", tmux.WindowWorkspace, 0)
	texts := []string{strings.Repeat("a", 24), strings.Repeat("b", 24)}
	lockDir := t.TempDir()

	var wg sync.WaitGroup
	results := make([]tmux.SendResult, len(texts))
	for i, text := range texts {
		wg.Add(1)
		go func() {
			defer wg.Done()
			results[i] = client.Send(t.Context(), lockDir, target, text)
		}()
	}
	wg.Wait()
	for i, result := range results {
		if !result.Submitted {
			t.Fatalf("send %d: %v", i, result.Err)
		}
	}

	deadline := time.Now().Add(serverExitTimeout)
	for {
		lines := strings.Split(mustRun(t, runner, "capture-pane", "-t", target, "-p"), "\n")
		if slices.Contains(lines, texts[0]) && slices.Contains(lines, texts[1]) {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("the two sends did not arrive as separate lines:\n%s", strings.Join(lines, "\n"))
		}
		time.Sleep(serverExitPoll)
	}
}

// ---------------------------------------------------------------------------
// helpers
// ---------------------------------------------------------------------------

// A tmux server whose own working directory has been deleted starts every new pane
// there and ignores -c. RespawnPane must still land the command in its directory.
func TestIntegrationRespawnPaneSurvivesADeletedServerDirectory(t *testing.T) {
	tmuxtest.RequireIntegration(t)
	serverDir := t.TempDir()
	t.Chdir(serverDir) // the server takes the directory of the client that starts it
	runner := tmuxtest.NewRunner(t)
	client := tmux.NewClient(runner)
	ctx := t.Context()
	if _, err := client.NewSession(ctx, "qm-server-start", "", serverDir); err != nil {
		t.Fatalf("NewSession: %v", err)
	}
	t.Chdir(t.TempDir())
	if err := os.RemoveAll(serverDir); err != nil {
		t.Fatalf("remove server directory: %v", err)
	}

	workDir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	out := filepath.Join(workDir, "pwd.out")
	const name = "qm-after-delete"
	if _, err := client.NewSession(ctx, name, "", workDir); err != nil {
		t.Fatalf("NewSession: %v", err)
	}
	if err := client.RespawnPane(ctx, "="+name+":", workDir, fmt.Sprintf("pwd -P > %q; sleep 30", out)); err != nil {
		t.Fatalf("RespawnPane: %v", err)
	}

	deadline := time.Now().Add(serverExitTimeout)
	for {
		data, err := os.ReadFile(out)
		if err == nil && strings.TrimSpace(string(data)) != "" {
			if got := strings.TrimSpace(string(data)); got != workDir {
				t.Fatalf("pane started in %q, want %q", got, workDir)
			}
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("pane never wrote its directory to %s (read err %v); it likely started in the deleted server directory", out, err)
		}
		time.Sleep(serverExitPoll)
	}
}

func mustRun(t *testing.T, runner *tmuxtest.Runner, args ...string) string {
	t.Helper()
	out, err := runner.Run(t.Context(), args...)
	if err != nil {
		t.Fatalf("tmux %v: %v", args, err)
	}
	return out
}

func assertHasSession(t *testing.T, client *tmux.Client, name string, want bool) {
	t.Helper()
	got, err := client.HasSession(t.Context(), name)
	if err != nil {
		t.Fatalf("HasSession(%s): %v", name, err)
	}
	if got != want {
		t.Fatalf("HasSession(%s) = %v, want %v", name, got, want)
	}
}

// startControlClient attaches a control-mode client to session and returns its
// name. The client stays attached until the test ends.
func startControlClient(t *testing.T, runner *tmuxtest.Runner, session string) string {
	t.Helper()
	before := strings.Fields(mustRun(t, runner, "list-clients", "-F", "#{client_name}"))
	cmd := exec.Command("tmux", "-S", runner.Socket(), "-C", "attach-session", "-t", "="+session+":")
	cmd.Env = []string{"PATH=" + os.Getenv("PATH"), "HOME=" + os.Getenv("HOME")}
	stdin, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatalf("start control client: %v", err)
	}
	t.Cleanup(func() {
		_ = stdin.Close()
		_ = cmd.Wait()
	})
	deadline := time.Now().Add(serverExitTimeout)
	for {
		for _, name := range strings.Fields(mustRun(t, runner, "list-clients", "-F", "#{client_name}")) {
			if !slices.Contains(before, name) {
				return name
			}
		}
		if time.Now().After(deadline) {
			t.Fatalf("control client on %s never attached", session)
		}
		time.Sleep(serverExitPoll)
	}
}

// assertClientSessions checks which sessions the server's clients show.
func assertClientSessions(t *testing.T, runner *tmuxtest.Runner, want ...string) {
	t.Helper()
	got := strings.Fields(mustRun(t, runner, "list-clients", "-F", "#{client_session}"))
	slices.Sort(got)
	slices.Sort(want)
	if !slices.Equal(got, want) {
		t.Fatalf("client sessions = %q, want %q", got, want)
	}
}

// assertSessions checks that the server holds exactly the named sessions.
func assertSessions(t *testing.T, runner *tmuxtest.Runner, want ...string) {
	t.Helper()
	out := mustRun(t, runner, "list-sessions", "-F", "#{session_name}")
	got := strings.Fields(out)
	slices.Sort(got)
	slices.Sort(want)
	if !slices.Equal(got, want) {
		t.Fatalf("sessions = %q, want %q", got, want)
	}
}

// runWithInheritedTMUX runs tmux with TMUX set to inherited, as a shell started
// inside another tmux session would have it. A non-empty tmuxTmpdir sets
// TMUX_TMPDIR, which is where -L sockets live. Callers name every server with
// -S or -L, so inherited is the only thing that could point somewhere else.
func runWithInheritedTMUX(ctx context.Context, inherited, tmuxTmpdir string, args ...string) (string, error) {
	env := []string{"TMUX=" + inherited}
	for _, kv := range os.Environ() {
		if strings.HasPrefix(kv, "TMUX=") || strings.HasPrefix(kv, "TMUX_PANE=") || strings.HasPrefix(kv, "TMUX_TMPDIR=") {
			continue
		}
		env = append(env, kv)
	}
	if tmuxTmpdir != "" {
		env = append(env, "TMUX_TMPDIR="+tmuxTmpdir)
	}
	cmd := exec.CommandContext(ctx, "tmux", args...)
	cmd.Env = env
	out, err := cmd.CombinedOutput()
	return strings.TrimSpace(string(out)), err
}

// waitForServerExit polls until the server pid has stopped. A zombie counts as
// stopped: the test needs the server to exit, not to be reaped.
func waitForServerExit(t *testing.T, pid string) {
	t.Helper()
	deadline := time.Now().Add(serverExitTimeout)
	for {
		stopped, err := serverStopped(t.Context(), pid)
		if err != nil {
			t.Fatalf("check server pid %s: %v", pid, err)
		}
		if stopped {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("server pid %s still running after cleanup", pid)
		}
		time.Sleep(serverExitPoll)
	}
}

func serverStopped(ctx context.Context, pid string) (bool, error) {
	out, err := exec.CommandContext(ctx, "ps", "-o", "stat=", "-p", pid).Output()
	var exitErr *exec.ExitError
	if errors.As(err, &exitErr) {
		// ps exits non-zero when the pid no longer exists.
		return true, nil
	}
	if err != nil {
		return false, err
	}
	stat := strings.TrimSpace(string(out))
	return stat == "" || strings.HasPrefix(stat, "Z"), nil
}

// A paste lands in the pane as one bracketed paste, newlines intact, and leaves no
// buffer behind. The pane enables bracketed paste and writes what it reads with its
// escapes made visible (cat -v), as Claude Code's input handler would see it.
func TestIntegrationPasteLandsIntactAsABracketedPaste(t *testing.T) {
	t.Parallel()
	tmuxtest.RequireIntegration(t)
	runner := tmuxtest.NewRunner(t)
	client := tmux.NewClient(runner)
	dir := t.TempDir()
	out, ready := filepath.Join(dir, "out.txt"), filepath.Join(dir, "ready")
	// The pause lets tmux read the mode switch before the marker says the pane is set up.
	script := fmt.Sprintf(`printf '\033[?2004h'; sleep 0.5; : > %q; cat -v > %q`, ready, out)
	pane := mustRun(t, runner, "new-session", "-d", "-P", "-F", "#{pane_id}", "-s", "qm-paste", "sh", "-c", script)

	waitForFile(t, ready, 0)

	text := "first line\n\n  indented, with $vars and 'quotes'\nlast line"
	result := client.PasteWithPaneCheck(t.Context(), t.TempDir(), tmux.SessionTarget("qm-paste")+"0.0", text, nil, nil)
	if result.Err != nil || !result.Submitted {
		t.Fatalf("PasteWithPaneCheck = %+v", result)
	}

	// Checked while the pane still runs: the server exits with its last session.
	if buffers := mustRun(t, runner, "list-buffers"); buffers != "" {
		t.Fatalf("paste buffers left behind: %q", buffers)
	}

	// End of input makes cat flush what it read.
	mustRun(t, runner, "send-keys", "-t", pane, "C-d")

	// cat -v shows the paste markers as ^[[200~ and ^[[201~, and the submit Enter ends the last line.
	want := "^[[200~" + text + "^[[201~\n"
	got := waitForFile(t, out, len(want))
	if got != want {
		t.Fatalf("pane read %q, want %q", got, want)
	}
}

// inputBoxScript is a small fake of Claude's input box: it draws what is typed between two
// rules, ignores the first swallow Enters, and appends each submitted text to a file.
const inputBoxScript = `
use strict; use warnings;
my ($out, $ready, $swallow) = @ARGV;
system("stty", "raw", "-echo"); $| = 1;
my ($text, $rule) = ("", "\xe2\x94\x80" x 40);
sub draw { print "\e[2J\e[HDone.\r\n$rule\r\n\xe2\x9d\xaf $text\r\n$rule\r\n  ? for shortcuts" }
draw();
open(my $r, ">", $ready) or die; close $r;
while (sysread(STDIN, my $c, 1)) {
	if ($c eq "\r") {
		if ($swallow > 0) { $swallow--; next }
		open(my $o, ">>", $out) or die; print $o "$text\n"; close $o;
		$text = "";
	} else { $text .= $c }
	draw();
}
`

// An input box that swallows Enters: one lost Enter is made up for, and the text goes in
// exactly once; when every Enter is lost, the text stays typed once and is reported so.
func TestIntegrationSendIsSubmittedOnceWhenTheBoxSwallowsAnEnter(t *testing.T) {
	t.Parallel()
	tmuxtest.RequireIntegration(t)
	perl, err := exec.LookPath("perl")
	if err != nil {
		t.Skip("perl draws the fake input box; not installed")
	}
	for _, tc := range []struct {
		name      string
		swallow   int
		submitted string
	}{
		{"none", 0, "hello there\n"},
		{"the first", 1, "hello there\n"},
		{"every one", 1000, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			runner := tmuxtest.NewRunner(t)
			client := tmux.NewClient(runner)
			// Room for a loaded machine: a send that starts must have its whole look.
			client.SendTimeout = 10 * time.Second
			dir := t.TempDir()
			out, ready, script := filepath.Join(dir, "out.txt"), filepath.Join(dir, "ready"), filepath.Join(dir, "box.pl")
			if err := os.WriteFile(script, []byte(inputBoxScript), 0o600); err != nil {
				t.Fatal(err)
			}
			pane := mustRun(t, runner, "new-session", "-d", "-P", "-F", "#{pane_id}", "-s", "qm-box", "-x", "100", "-y", "20", perl, script, out, ready, strconv.Itoa(tc.swallow))
			waitForFile(t, ready, 0)

			const text = "hello there"
			read := func(screen string) tuiscreen.Box { return tuiscreen.InputBox("claude", screen, text) }
			result := client.SendWithPaneCheck(t.Context(), t.TempDir(), pane, text, nil, read)

			got, _ := os.ReadFile(out)
			if string(got) != tc.submitted {
				t.Fatalf("submitted %q, want %q (result %+v)", got, tc.submitted, result)
			}
			if tc.submitted != "" {
				if result.Err != nil || !result.Submitted || result.Unconfirmed != "" {
					t.Fatalf("result = %+v, want submitted and confirmed", result)
				}
				return
			}
			if !errors.Is(result.Err, tmux.ErrTypedNotSent) {
				t.Fatalf("result = %+v, want ErrTypedNotSent", result)
			}
			if screen := mustRun(t, runner, "capture-pane", "-p", "-t", pane); strings.Count(screen, text) != 1 {
				t.Fatalf("the box holds more than one copy:\n%s", screen)
			}
		})
	}
}

func waitForFile(t *testing.T, path string, minLen int) string {
	t.Helper()
	deadline := time.Now().Add(serverExitTimeout)
	for {
		data, err := os.ReadFile(path)
		if err == nil && len(data) >= minLen && (minLen == 0 || strings.HasSuffix(string(data), "\n")) {
			return string(data)
		}
		if time.Now().After(deadline) {
			t.Fatalf("file %s = %q (%v), never completed", path, data, err)
		}
		time.Sleep(serverExitPoll)
	}
}
