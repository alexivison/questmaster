package tmux

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

// ---------------------------------------------------------------------------
// Mock runner
// ---------------------------------------------------------------------------

type call struct {
	args []string
}

type mockRunner struct {
	fn    func(ctx context.Context, args ...string) (string, error)
	calls []call
}

func (m *mockRunner) Run(ctx context.Context, args ...string) (string, error) {
	m.calls = append(m.calls, call{args: args})
	return m.fn(ctx, args...)
}

func newMock(fn func(ctx context.Context, args ...string) (string, error)) *mockRunner {
	return &mockRunner{fn: fn}
}

// ---------------------------------------------------------------------------
// Pane.Target
// ---------------------------------------------------------------------------

func TestPane_Target(t *testing.T) {
	t.Parallel()

	tests := map[string]struct {
		pane Pane
		want string
	}{
		"standard": {
			pane: Pane{SessionName: "qm-abc", WindowIndex: 1, PaneIndex: 2},
			want: "=qm-abc:1.2",
		},
		"codex window": {
			pane: Pane{SessionName: "qm-x", WindowIndex: 0, PaneIndex: 0},
			want: "=qm-x:0.0",
		},
	}

	for name, tc := range tests {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			got := tc.pane.Target()
			if got != tc.want {
				t.Errorf("Target(): got %q, want %q", got, tc.want)
			}
		})
	}
}

// ---------------------------------------------------------------------------
// ListSessions
// ---------------------------------------------------------------------------

func TestListSessions_Success(t *testing.T) {
	t.Parallel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "qm-abc\nqm-def\nother-session", nil
	})
	c := NewClient(m)

	sessions, err := c.ListSessions(t.Context())
	if err != nil {
		t.Fatalf("ListSessions: %v", err)
	}
	if len(sessions) != 3 {
		t.Fatalf("count: got %d, want 3", len(sessions))
	}
	if sessions[0] != "qm-abc" || sessions[1] != "qm-def" || sessions[2] != "other-session" {
		t.Errorf("sessions: got %v", sessions)
	}
}

func TestListSessions_Empty(t *testing.T) {
	t.Parallel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "", nil
	})
	c := NewClient(m)

	sessions, err := c.ListSessions(t.Context())
	if err != nil {
		t.Fatalf("ListSessions: %v", err)
	}
	if sessions != nil {
		t.Fatalf("sessions: got %v, want nil", sessions)
	}
}

func TestListSessions_NoServer(t *testing.T) {
	t.Parallel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "", &ExitError{Code: 1, Stderr: "no server running on /tmp/tmux-1000/default"}
	})
	c := NewClient(m)

	sessions, err := c.ListSessions(t.Context())
	if err != nil {
		t.Fatalf("expected nil error for no-server, got: %v", err)
	}
	if sessions != nil {
		t.Fatalf("sessions: got %v, want nil", sessions)
	}
}

func TestListSessions_ConnectionError(t *testing.T) {
	t.Parallel()

	calls := 0
	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		calls++
		return "", &ExitError{Code: 1, Stderr: "error connecting to /tmp/tmux-1000/default: Permission denied"}
	})
	c := NewClient(m)
	c.CacheListSessions(time.Second)

	for range 2 {
		_, err := c.ListSessions(t.Context())
		var exitErr *ExitError
		if err == nil || !errors.As(err, &exitErr) || !exitErr.IsConnectionError() {
			t.Fatalf("ListSessions() error = %v, want connection ExitError", err)
		}
	}
	if calls != 1 {
		t.Fatalf("tmux calls = %d, want one call with cached error", calls)
	}
}

func TestListSessions_MissingBinary(t *testing.T) {
	t.Parallel()

	// tmux binary not found → propagate error
	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "", errors.New("exec: \"tmux\": executable file not found in $PATH")
	})
	c := NewClient(m)

	_, err := c.ListSessions(t.Context())
	if err == nil {
		t.Fatal("expected error for missing binary, got nil")
	}
}

func TestListSessions_ContextCanceled(t *testing.T) {
	t.Parallel()

	ctx, cancel := context.WithCancel(t.Context())
	cancel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "", context.Canceled
	})
	c := NewClient(m)

	_, err := c.ListSessions(ctx)
	if err == nil {
		t.Fatal("expected error for canceled context, got nil")
	}
}

// ---------------------------------------------------------------------------
// ListSessionDetails
// ---------------------------------------------------------------------------

func TestListSessionDetails_Success(t *testing.T) {
	t.Parallel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "qm-abc\t/tmp/a\nmy-dev\t/home/user/code\nscratchy\t/tmp/s", nil
	})
	c := NewClient(m)

	infos, err := c.ListSessionDetails(t.Context())
	if err != nil {
		t.Fatalf("ListSessionDetails: %v", err)
	}
	if len(infos) != 3 {
		t.Fatalf("count: got %d, want 3", len(infos))
	}
	if infos[0].Name != "qm-abc" || infos[0].Cwd != "/tmp/a" {
		t.Errorf("infos[0]: got %+v", infos[0])
	}
	if infos[1].Name != "my-dev" || infos[1].Cwd != "/home/user/code" {
		t.Errorf("infos[1]: got %+v", infos[1])
	}
}

func TestListSessionDetails_Empty(t *testing.T) {
	t.Parallel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "", nil
	})
	c := NewClient(m)

	infos, err := c.ListSessionDetails(t.Context())
	if err != nil {
		t.Fatalf("ListSessionDetails: %v", err)
	}
	if infos != nil {
		t.Fatalf("infos: got %v, want nil", infos)
	}
}

func TestListSessionDetails_TrailingNewline(t *testing.T) {
	t.Parallel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "my-dev\t/home/user/code\n", nil // trailing newline like real tmux
	})
	c := NewClient(m)

	infos, err := c.ListSessionDetails(t.Context())
	if err != nil {
		t.Fatalf("ListSessionDetails: %v", err)
	}
	if len(infos) != 1 {
		t.Fatalf("count: got %d, want 1 (trailing newline should not produce empty entry)", len(infos))
	}
	if infos[0].Name != "my-dev" {
		t.Errorf("infos[0].Name: got %q, want %q", infos[0].Name, "my-dev")
	}
}

func TestListSessionDetails_NoServer(t *testing.T) {
	t.Parallel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "", &ExitError{Code: 1}
	})
	c := NewClient(m)

	infos, err := c.ListSessionDetails(t.Context())
	if err != nil {
		t.Fatalf("expected nil error for no-server, got: %v", err)
	}
	if infos != nil {
		t.Fatalf("infos: got %v, want nil", infos)
	}
}

// ---------------------------------------------------------------------------
// ListPanes
// ---------------------------------------------------------------------------

func TestListPanes_MultipleWindows(t *testing.T) {
	t.Parallel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "0 0 codex\n0 1 claude\n1 0 shell\n1 1", nil
	})
	c := NewClient(m)

	panes, err := c.ListPanes(t.Context(), "qm-test")
	if err != nil {
		t.Fatalf("ListPanes: %v", err)
	}
	if len(panes) != 4 {
		t.Fatalf("count: got %d, want 4", len(panes))
	}

	// Verify first pane
	if panes[0].SessionName != "qm-test" || panes[0].WindowIndex != 0 ||
		panes[0].PaneIndex != 0 || panes[0].Role != "codex" {
		t.Errorf("pane[0]: got %+v", panes[0])
	}
	// Pane without role
	if panes[3].Role != "" {
		t.Errorf("pane[3].Role: got %q, want empty", panes[3].Role)
	}
}

func TestListPanes_Empty(t *testing.T) {
	t.Parallel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "", nil
	})
	c := NewClient(m)

	panes, err := c.ListPanes(t.Context(), "qm-empty")
	if err != nil {
		t.Fatalf("ListPanes: %v", err)
	}
	if panes != nil {
		t.Fatalf("panes: got %v, want nil", panes)
	}
}

func TestListPanes_Error(t *testing.T) {
	t.Parallel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "", errors.New("session not found")
	})
	c := NewClient(m)

	_, err := c.ListPanes(t.Context(), "qm-gone")
	if err == nil {
		t.Fatal("expected error, got nil")
	}
}

func TestListPanes_InvalidFormat(t *testing.T) {
	t.Parallel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "not_a_number 0 role", nil
	})
	c := NewClient(m)

	_, err := c.ListPanes(t.Context(), "qm-bad")
	if err == nil {
		t.Fatal("expected parse error, got nil")
	}
}

func TestListAllPanes(t *testing.T) {
	t.Parallel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "qm-a\t1 0 agent\nqm-b\t0 1 tracker", nil
	})
	c := NewClient(m)

	panes, err := c.ListAllPanes(t.Context())
	if err != nil {
		t.Fatalf("ListAllPanes: %v", err)
	}
	if len(panes) != 2 {
		t.Fatalf("count: got %d, want 2", len(panes))
	}
	if panes[0].SessionName != "qm-a" || panes[0].Target() != "=qm-a:1.0" {
		t.Fatalf("first pane: %#v", panes[0])
	}
	if panes[1].SessionName != "qm-b" || panes[1].Role != "tracker" {
		t.Fatalf("second pane: %#v", panes[1])
	}
}

// ---------------------------------------------------------------------------
// ResolveRole
// ---------------------------------------------------------------------------

func TestResolveRole_Success(t *testing.T) {
	t.Parallel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "0 0 codex\n0 1 claude\n1 0 shell", nil
	})
	c := NewClient(m)

	target, err := c.ResolveRole(t.Context(), "qm-s", "claude", -1)
	if err != nil {
		t.Fatalf("ResolveRole: %v", err)
	}
	if target != "=qm-s:0.1" {
		t.Errorf("target: got %q, want %q", target, "=qm-s:0.1")
	}
}

func TestResolveRole_LegacyPrimaryMetadata(t *testing.T) {
	t.Parallel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "0 0 primary", nil
	})
	c := NewClient(m)

	target, err := c.ResolveRole(t.Context(), "qm-s", RoleAgent, -1)
	if err != nil {
		t.Fatalf("ResolveRole: %v", err)
	}
	if target != "=qm-s:0.0" {
		t.Fatalf("target = %q, want =qm-s:0.0", target)
	}
}

func TestResolveRole_PreferredWindow(t *testing.T) {
	t.Parallel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "0 0 codex\n0 1 claude\n1 0 claude", nil
	})
	c := NewClient(m)

	// Preferred window 1 — should find claude in window 1
	target, err := c.ResolveRole(t.Context(), "qm-s", "claude", 1)
	if err != nil {
		t.Fatalf("ResolveRole preferred=1: %v", err)
	}
	if target != "=qm-s:1.0" {
		t.Errorf("target: got %q, want %q", target, "=qm-s:1.0")
	}

	// Preferred window 0 — should find claude in window 0
	target, err = c.ResolveRole(t.Context(), "qm-s", "claude", 0)
	if err != nil {
		t.Fatalf("ResolveRole preferred=0: %v", err)
	}
	if target != "=qm-s:0.1" {
		t.Errorf("target: got %q, want %q", target, "=qm-s:0.1")
	}
}

func TestResolveRole_DuplicateAcrossWindows_NoPreference(t *testing.T) {
	t.Parallel()

	// Duplicate roles across windows with no preference — returns lowest window index
	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "0 0 claude\n1 0 claude", nil
	})
	c := NewClient(m)

	target, err := c.ResolveRole(t.Context(), "qm-s", "claude", -1)
	if err != nil {
		t.Fatalf("ResolveRole: %v", err)
	}
	if target != "=qm-s:0.0" {
		t.Errorf("target: got %q, want %q", target, "=qm-s:0.0")
	}
}

func TestResolveRole_AmbiguousWindowBlocksLaterMatch(t *testing.T) {
	t.Parallel()

	// Window 1 has ambiguous claude, window 2 has single claude.
	// Sequential search should stop at window 1 with ErrRoleAmbiguous,
	// not skip to window 2.
	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "0 0 codex\n1 0 claude\n1 1 claude\n2 0 claude", nil
	})
	c := NewClient(m)

	_, err := c.ResolveRole(t.Context(), "qm-s", "claude", -1)
	if err == nil {
		t.Fatal("expected ErrRoleAmbiguous, got nil")
	}
	if !errors.Is(err, ErrRoleAmbiguous) {
		t.Errorf("error: got %v, want ErrRoleAmbiguous", err)
	}
}

func TestResolveRole_AmbiguousWithinWindow(t *testing.T) {
	t.Parallel()

	// Exercises resolveInWindow path (preferredWindow=0 hits the preferred-window shortcut).
	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "0 0 claude\n0 1 claude", nil
	})
	c := NewClient(m)

	_, err := c.ResolveRole(t.Context(), "qm-s", "claude", 0)
	if err == nil {
		t.Fatal("expected error, got nil")
	}
	if !errors.Is(err, ErrRoleAmbiguous) {
		t.Errorf("error: got %v, want ErrRoleAmbiguous", err)
	}
}

func TestResolveRole_AmbiguousWithinWindow_NoPreference(t *testing.T) {
	t.Parallel()

	// Exercises groupByWindow fallback path (preferredWindow=-1 skips preferred-window shortcut).
	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "0 0 claude\n0 1 claude", nil
	})
	c := NewClient(m)

	_, err := c.ResolveRole(t.Context(), "qm-s", "claude", -1)
	if err == nil {
		t.Fatal("expected error, got nil")
	}
	if !errors.Is(err, ErrRoleAmbiguous) {
		t.Errorf("error: got %v, want ErrRoleAmbiguous", err)
	}
}

func TestResolveRole_NotFound(t *testing.T) {
	t.Parallel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "0 0 codex\n0 1 claude", nil
	})
	c := NewClient(m)

	_, err := c.ResolveRole(t.Context(), "qm-s", "tracker", -1)
	if err == nil {
		t.Fatal("expected error, got nil")
	}
	if !errors.Is(err, ErrRoleNotFound) {
		t.Errorf("error: got %v, want ErrRoleNotFound", err)
	}
}

func TestResolveRole_PreferredWindowFallback(t *testing.T) {
	t.Parallel()

	// Role not in preferred window, falls back to other windows
	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "0 0 codex\n1 0 claude", nil
	})
	c := NewClient(m)

	target, err := c.ResolveRole(t.Context(), "qm-s", "claude", 0)
	if err != nil {
		t.Fatalf("ResolveRole: %v", err)
	}
	if target != "=qm-s:1.0" {
		t.Errorf("target: got %q, want %q", target, "=qm-s:1.0")
	}
}

func TestResolveRole_EmptySession(t *testing.T) {
	t.Parallel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "", nil
	})
	c := NewClient(m)

	_, err := c.ResolveRole(t.Context(), "qm-empty", "claude", -1)
	if err == nil {
		t.Fatal("expected error, got nil")
	}
	if !errors.Is(err, ErrRoleNotFound) {
		t.Errorf("error: got %v, want ErrRoleNotFound", err)
	}
}

// ---------------------------------------------------------------------------
// IsPaneIdle
// ---------------------------------------------------------------------------

func TestIsPaneIdle_Idle(t *testing.T) {
	t.Parallel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "0", nil
	})
	c := NewClient(m)

	idle, err := c.IsPaneIdle(t.Context(), "qm-s:0.0")
	if err != nil {
		t.Fatalf("IsPaneIdle: %v", err)
	}
	if !idle {
		t.Error("expected idle, got not idle")
	}
}

func TestIsPaneIdle_InCopyMode(t *testing.T) {
	t.Parallel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "1", nil
	})
	c := NewClient(m)

	idle, err := c.IsPaneIdle(t.Context(), "qm-s:0.0")
	if err != nil {
		t.Fatalf("IsPaneIdle: %v", err)
	}
	if idle {
		t.Error("expected not idle, got idle")
	}
}

func TestIsPaneIdle_Error(t *testing.T) {
	t.Parallel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "", errors.New("pane dead")
	})
	c := NewClient(m)

	_, err := c.IsPaneIdle(t.Context(), "qm-s:0.0")
	if err == nil {
		t.Fatal("expected error, got nil")
	}
}

// ---------------------------------------------------------------------------
// Send
// ---------------------------------------------------------------------------

// paneMock answers like tmux for one live, idle pane %5. Tests override single
// commands through override, which returns ok=false to fall through.
func paneMock(override func(args []string) (string, error, bool)) *mockRunner {
	return newMock(func(_ context.Context, args ...string) (string, error) {
		if override != nil {
			if out, err, ok := override(args); ok {
				return out, err
			}
		}
		if args[0] == "display-message" {
			switch args[len(args)-1] {
			case "#{pane_id}\t#{pane_dead}":
				return "%5\t0", nil
			case "#{pane_in_mode}":
				return "0", nil
			}
		}
		return "", nil
	})
}

func sentKeys(m *mockRunner) [][]string {
	var keys [][]string
	for _, c := range m.calls {
		if c.args[0] == "send-keys" {
			keys = append(keys, c.args)
		}
	}
	return keys
}

func TestSend_Success(t *testing.T) {
	t.Parallel()
	c := NewClient(paneMock(nil))

	result := c.Send(t.Context(), t.TempDir(), "=qm-s:0.1", "hello world")
	if !result.Submitted {
		t.Fatalf("expected delivered, got error: %v", result.Err)
	}
	if result.Target != "=qm-s:0.1" {
		t.Errorf("target: got %q, want %q", result.Target, "=qm-s:0.1")
	}
}

// The check is given the pane ID the text would go to, not the target it was
// asked for, and a refusal types nothing.
func TestSendWithPaneCheck_RefusalTypesNothing(t *testing.T) {
	t.Parallel()
	m := paneMock(nil)
	c := NewClient(m)
	refused := errors.New("not at its prompt")
	var checked []string
	result := c.SendWithPaneCheck(t.Context(), t.TempDir(), "=qm-s:0.1", "hello", func(_ context.Context, pane string) error {
		checked = append(checked, pane)
		return refused
	}, nil)
	if !errors.Is(result.Err, refused) || result.Submitted {
		t.Fatalf("result = submitted %v, err %v; want the refusal and nothing submitted", result.Submitted, result.Err)
	}
	if len(checked) != 1 || checked[0] != "%5" {
		t.Fatalf("check was given %q, want the pane ID %%5 once", checked)
	}
	if keys := sentKeys(m); len(keys) != 0 {
		t.Fatalf("keys sent after a refusal: %v", keys)
	}
}

// Text and Enter go to the pane resolved first, by ID, with the Enter delay
// between them.
func TestSend_VerifiesCommandArgs(t *testing.T) {
	t.Parallel()

	textSent := make(chan struct{})
	enterSent := make(chan struct{})
	enterGate := make(chan time.Time)
	defer close(enterGate)
	m := paneMock(func(args []string) (string, error, bool) {
		if args[0] == "send-keys" {
			if args[len(args)-1] == "Enter" {
				close(enterSent)
			} else {
				close(textSent)
			}
		}
		return "", nil, false
	})
	c := NewClient(m)
	// The fake timer makes the Enter ordering check independent of scheduler latency.
	var requestedDelay time.Duration
	var timerStartedBeforeText bool
	timerCreated := make(chan struct{})
	c.after = func(delay time.Duration) <-chan time.Time {
		requestedDelay = delay
		select {
		case <-textSent:
		default:
			timerStartedBeforeText = true
		}
		close(timerCreated)
		return enterGate
	}

	ctx, lockDir := t.Context(), t.TempDir()
	resultCh := make(chan SendResult, 1)
	go func() {
		resultCh <- c.Send(ctx, lockDir, "=qm-s:0.1", "test msg")
	}()
	<-textSent
	select {
	case <-timerCreated:
	case <-enterSent:
		t.Fatal("Enter was sent before the delay timer was created")
	case result := <-resultCh:
		t.Fatalf("Send returned before creating the delay timer: %+v", result)
	}
	select {
	case <-enterSent:
		t.Fatal("Enter was sent before the delay timer fired")
	default:
	}
	if requestedDelay != sendEnterDelay {
		t.Fatalf("Enter delay = %s, want %s", requestedDelay, sendEnterDelay)
	}
	if sendEnterDelay < 120*time.Millisecond {
		t.Fatalf("Enter delay = %s, want at least 120ms so the terminal can distinguish the command from pasted text", sendEnterDelay)
	}
	if timerStartedBeforeText {
		t.Fatal("Enter delay timer started before text was sent")
	}
	enterGate <- time.Time{}
	if result := <-resultCh; !result.Submitted {
		t.Fatalf("Send: %v", result.Err)
	}

	want := [][]string{
		{"send-keys", "-t", "%5", "-l", "--", "test msg"},
		{"send-keys", "-t", "%5", "Enter"},
	}
	if got := sentKeys(m); !slices.EqualFunc(got, want, slices.Equal) {
		t.Fatalf("send-keys calls = %q, want %q", got, want)
	}
}

func TestSend_Timeout(t *testing.T) {
	t.Parallel()

	m := paneMock(func(args []string) (string, error, bool) {
		if args[len(args)-1] == "#{pane_in_mode}" {
			return "1", nil, true // always in copy mode
		}
		return "", nil, false
	})
	c := NewClient(m)
	c.SendTimeout = sendSubmitReserve + 200*time.Millisecond

	result := c.Send(t.Context(), t.TempDir(), "=qm-s:0.0", "blocked")
	if result.Submitted {
		t.Fatal("expected timeout, got delivered")
	}
	if !errors.Is(result.Err, ErrSendTimeout) {
		t.Errorf("error: got %v, want ErrSendTimeout", result.Err)
	}
	if keys := sentKeys(m); len(keys) != 0 {
		t.Errorf("typed %q into a pane that never left copy mode", keys)
	}
}

func TestSend_IdleCheckError(t *testing.T) {
	t.Parallel()

	c := NewClient(newMock(func(_ context.Context, _ ...string) (string, error) {
		return "", errors.New("pane gone")
	}))

	result := c.Send(t.Context(), t.TempDir(), "=qm-s:0.0", "msg")
	if result.Submitted || result.Err == nil {
		t.Fatalf("Send = %+v, want an error", result)
	}
}

func TestSend_SendKeysError(t *testing.T) {
	t.Parallel()

	c := NewClient(paneMock(func(args []string) (string, error, bool) {
		if args[0] == "send-keys" {
			return "", errors.New("send failed"), true
		}
		return "", nil, false
	}))

	if result := c.Send(t.Context(), t.TempDir(), "=qm-s:0.1", "msg"); result.Submitted {
		t.Fatal("expected error, got delivered")
	}
}

// A pane that is gone or dead before Enter fails the send. tmux drops keys
// sent to a dead pane without an error, so Enter alone cannot tell.
func TestSend_FailsWhenThePaneClosesBeforeEnter(t *testing.T) {
	t.Parallel()
	for _, tt := range []struct {
		name      string
		afterText func(args []string) (string, error, bool)
	}{
		{name: "pane gone", afterText: func(args []string) (string, error, bool) {
			if args[0] == "display-message" {
				return "\t", nil, true
			}
			return "", nil, false
		}},
		{name: "pane dead", afterText: func(args []string) (string, error, bool) {
			if args[0] == "display-message" {
				return "%5\t1", nil, true
			}
			return "", nil, false
		}},
		{name: "enter cannot reach the pane", afterText: func(args []string) (string, error, bool) {
			if args[0] == "send-keys" && args[len(args)-1] == "Enter" {
				return "", &ExitError{Code: 1, Stderr: "can't find pane: %5"}, true
			}
			return "", nil, false
		}},
	} {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			typed := false
			m := paneMock(func(args []string) (string, error, bool) {
				if typed {
					return tt.afterText(args)
				}
				typed = args[0] == "send-keys"
				return "", nil, false
			})

			result := NewClient(m).Send(t.Context(), t.TempDir(), "=qm-s:0.0", "msg")

			if result.Submitted || result.Err == nil {
				t.Fatalf("Send = %+v, want an error", result)
			}
			if tt.name != "enter cannot reach the pane" && len(sentKeys(m)) != 1 {
				t.Errorf("send-keys calls = %q, want only the text", sentKeys(m))
			}
		})
	}
}

// Send keeps enough of its deadline for Enter: with less left after waiting,
// it types nothing rather than leave text without its Enter.
func TestSend_DoesNotTypeWithoutTimeForEnter(t *testing.T) {
	t.Parallel()
	m := paneMock(nil)
	c := NewClient(m)
	c.SendTimeout = sendSubmitReserve / 2

	result := c.Send(t.Context(), t.TempDir(), "=qm-s:0.0", "msg")

	if !errors.Is(result.Err, context.DeadlineExceeded) {
		t.Fatalf("Send error = %v, want the deadline", result.Err)
	}
	if keys := sentKeys(m); len(keys) != 0 {
		t.Errorf("typed %q with no time left for Enter", keys)
	}
}

// Another sender, in another process, holds the pane's send lock until after
// the deadline. Send must give up at the deadline and type nothing.
func TestSend_HeldLockReturnsTheDeadlineAndSendsNothing(t *testing.T) {
	t.Parallel()
	lockDir := t.TempDir()
	holdLockInAnotherProcess(t, filepath.Join(lockDir, "pane-5.lock"))
	m := paneMock(nil)
	c := NewClient(m)
	c.SendTimeout = sendSubmitReserve + 300*time.Millisecond

	began := time.Now()
	result := c.Send(t.Context(), lockDir, "=qm-s:0.0", "msg")

	if !errors.Is(result.Err, context.DeadlineExceeded) {
		t.Fatalf("Send error = %v, want the deadline", result.Err)
	}
	if keys := sentKeys(m); len(keys) != 0 {
		t.Errorf("typed %q while another sender held the lock", keys)
	}
	if elapsed := time.Since(began); elapsed > c.SendTimeout+time.Second {
		t.Errorf("Send took %s, past its %s deadline", elapsed, c.SendTimeout)
	}
}

// The lock file stays after a send: removing it would let two senders hold
// the lock at once.
func TestSend_KeepsTheLockFile(t *testing.T) {
	t.Parallel()
	lockDir := t.TempDir()
	c := NewClient(paneMock(nil))
	if result := c.Send(t.Context(), lockDir, "=qm-s:0.0", "first"); !result.Submitted {
		t.Fatal(result.Err)
	}
	before, err := os.Stat(filepath.Join(lockDir, "pane-5.lock"))
	if err != nil {
		t.Fatalf("lock file after a send: %v", err)
	}
	if result := c.Send(t.Context(), lockDir, "=qm-s:0.0", "second"); !result.Submitted {
		t.Fatal(result.Err)
	}
	after, err := os.Stat(filepath.Join(lockDir, "pane-5.lock"))
	if err != nil || !os.SameFile(before, after) {
		t.Fatalf("lock file replaced or removed between sends (err %v)", err)
	}
}

// holdLockInAnotherProcess flocks path from a perl child until the test ends.
func holdLockInAnotherProcess(t *testing.T, path string) {
	t.Helper()
	perl, err := exec.LookPath("perl")
	if err != nil {
		t.Skip("perl holds the lock from another process; not installed")
	}
	cmd := exec.Command(perl, "-MFcntl=:flock", "-e",
		`open my $f, ">>", $ARGV[0] or die; flock($f, LOCK_EX) or die; $| = 1; print "locked\n"; <STDIN>;`, path)
	stdin, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		_ = stdin.Close()
		_ = cmd.Wait()
	})
	line, err := bufio.NewReader(stdout).ReadString('\n')
	if err != nil || line != "locked\n" {
		t.Fatalf("lock holder did not take the lock: %q, %v", line, err)
	}
}

// ---------------------------------------------------------------------------
// Capture
// ---------------------------------------------------------------------------

func TestCapture_Success(t *testing.T) {
	t.Parallel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "line1\nline2\nline3", nil
	})
	c := NewClient(m)

	out, err := c.Capture(t.Context(), "qm-s:0.1", 500)
	if err != nil {
		t.Fatalf("Capture: %v", err)
	}
	if out != "line1\nline2\nline3" {
		t.Errorf("output: got %q", out)
	}
}

func TestCapture_VerifiesArgs(t *testing.T) {
	t.Parallel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "", nil
	})
	c := NewClient(m)

	c.Capture(t.Context(), "qm-s:1.0", 200)

	if len(m.calls) != 1 {
		t.Fatalf("call count: got %d, want 1", len(m.calls))
	}

	args := m.calls[0].args
	joined := strings.Join(args, " ")
	if !strings.Contains(joined, "capture-pane") ||
		!strings.Contains(joined, "-t") ||
		!strings.Contains(joined, "qm-s:1.0") ||
		!strings.Contains(joined, "-S") ||
		!strings.Contains(joined, "-200") {
		t.Errorf("args: got %v", args)
	}
}

func TestCaptureScreen(t *testing.T) {
	t.Parallel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "\x1b[2mTry something\x1b[0m", nil
	})
	c := NewClient(m)

	out, err := c.CaptureScreen(t.Context(), "%7")
	if err != nil {
		t.Fatalf("CaptureScreen: %v", err)
	}
	if out != "\x1b[2mTry something\x1b[0m" {
		t.Errorf("output: got %q, want the escapes kept", out)
	}
	if got := strings.Join(m.calls[0].args, " "); got != "capture-pane -t %7 -p -e" {
		t.Errorf("args = %q, want the visible screen with escapes and no scrollback", got)
	}

	failing := NewClient(newMock(func(_ context.Context, _ ...string) (string, error) {
		return "", errors.New("pane dead")
	}))
	if _, err := failing.CaptureScreen(t.Context(), "%7"); err == nil {
		t.Fatal("CaptureScreen succeeded though tmux failed")
	}
}

func TestAttachedClients(t *testing.T) {
	t.Parallel()

	cases := []struct {
		name    string
		out     string
		err     error
		want    map[string]int
		wantErr bool
	}{
		{name: "counts each client's session", out: "qm-a\nqm-b\nqm-a\n", want: map[string]int{"qm-a": 2, "qm-b": 1}},
		{name: "blank lines are not clients", out: "\n\n", want: map[string]int{}},
		{name: "no client at all", out: "", want: map[string]int{}},
		{name: "no server running is nobody attached", err: &ExitError{Code: 1, Stderr: "no server running on /tmp/tmux-1/default"}, want: map[string]int{}},
		{name: "a failed connection is an error", err: &ExitError{Code: 1, Stderr: "error connecting to /tmp/tmux-1/qm (Permission denied)"}, wantErr: true},
		{name: "a lost server is an error", err: &ExitError{Code: 1, Stderr: "lost server"}, wantErr: true},
		{name: "any other failure is an error", err: errors.New("boom"), wantErr: true},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			m := newMock(func(_ context.Context, _ ...string) (string, error) { return tc.out, tc.err })
			got, err := NewClient(m).AttachedClients(t.Context())
			if tc.wantErr {
				if err == nil {
					t.Fatalf("AttachedClients = %v, want an error", got)
				}
				return
			}
			if err != nil {
				t.Fatalf("AttachedClients: %v", err)
			}
			if fmt.Sprint(got) != fmt.Sprint(tc.want) {
				t.Errorf("counts = %v, want %v", got, tc.want)
			}
			if joined := strings.Join(m.calls[0].args, " "); joined != "list-clients -F #{client_session}" {
				t.Errorf("args = %q", joined)
			}
		})
	}
}

func TestCapture_Error(t *testing.T) {
	t.Parallel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "", errors.New("pane dead")
	})
	c := NewClient(m)

	_, err := c.Capture(t.Context(), "qm-s:0.0", 100)
	if err == nil {
		t.Fatal("expected error, got nil")
	}
}

// ---------------------------------------------------------------------------
// SplitWindow
// ---------------------------------------------------------------------------

func TestSplitWindow(t *testing.T) {
	t.Parallel()

	tests := map[string]struct {
		horizontal bool
		pct        []int
		wantArgs   []string
	}{
		"horizontal no pct": {
			horizontal: true,
			wantArgs:   []string{"split-window", "-h", "-t", "s:0.0", "-c", "/tmp", "bash"},
		},
		"vertical no pct": {
			horizontal: false,
			wantArgs:   []string{"split-window", "-t", "s:0.0", "-c", "/tmp", "bash"},
		},
		"horizontal with pct": {
			horizontal: true,
			pct:        []int{80},
			wantArgs:   []string{"split-window", "-h", "-p", "80", "-t", "s:0.0", "-c", "/tmp", "bash"},
		},
		"pct zero skipped": {
			horizontal: true,
			pct:        []int{0},
			wantArgs:   []string{"split-window", "-h", "-t", "s:0.0", "-c", "/tmp", "bash"},
		},
	}

	for name, tc := range tests {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			m := newMock(func(_ context.Context, _ ...string) (string, error) {
				return "", nil
			})
			c := NewClient(m)

			err := c.SplitWindow(t.Context(), "s:0.0", "/tmp", "bash", tc.horizontal, tc.pct...)
			if err != nil {
				t.Fatalf("SplitWindow: %v", err)
			}
			if len(m.calls) != 1 {
				t.Fatalf("call count: got %d, want 1", len(m.calls))
			}
			got := m.calls[0].args
			if len(got) != len(tc.wantArgs) {
				t.Fatalf("args len: got %d %v, want %d %v", len(got), got, len(tc.wantArgs), tc.wantArgs)
			}
			for i := range got {
				if got[i] != tc.wantArgs[i] {
					t.Errorf("args[%d]: got %q, want %q", i, got[i], tc.wantArgs[i])
				}
			}
		})
	}
}

func TestSplitWindow_EmptyCmd(t *testing.T) {
	t.Parallel()
	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "", nil
	})
	c := NewClient(m)

	if err := c.SplitWindow(t.Context(), "s:0.0", "/tmp", "", true); err != nil {
		t.Fatalf("SplitWindow: %v", err)
	}
	if len(m.calls) != 1 {
		t.Fatalf("call count: got %d, want 1", len(m.calls))
	}
	wantArgs := []string{"split-window", "-h", "-t", "s:0.0", "-c", "/tmp"}
	got := m.calls[0].args
	if len(got) != len(wantArgs) {
		t.Fatalf("args len: got %d %v, want %d %v", len(got), got, len(wantArgs), wantArgs)
	}
	for i := range got {
		if got[i] != wantArgs[i] {
			t.Errorf("args[%d]: got %q, want %q", i, got[i], wantArgs[i])
		}
	}
}

// ---------------------------------------------------------------------------
// Window-management helpers
// ---------------------------------------------------------------------------

func TestCapture_InvalidLines(t *testing.T) {
	t.Parallel()

	m := newMock(func(_ context.Context, _ ...string) (string, error) {
		return "", nil
	})
	c := NewClient(m)

	_, err := c.Capture(t.Context(), "qm-s:0.0", 0)
	if err == nil {
		t.Fatal("expected error for zero lines, got nil")
	}

	_, err = c.Capture(t.Context(), "qm-s:0.0", -5)
	if err == nil {
		t.Fatal("expected error for negative lines, got nil")
	}
}

// PaneIdentity reads the pane's pid and canonical name. tmux reports no pid for
// a pane whose process has exited (it remains on exit), and that is
// ErrPaneExited, not an unreadable pid.
func TestPaneIdentity(t *testing.T) {
	t.Parallel()
	tests := map[string]struct {
		out     string
		wantPID int
		wantErr string
		exited  bool
	}{
		"a live pane":           {out: "4242\tqm-1:@3.%7", wantPID: 4242},
		"a pane that exited":    {out: "\tqm-1:@3.%7", wantErr: "the pane's process has exited", exited: true},
		"a pid that is not one": {out: "abc\tqm-1:@3.%7", wantErr: "invalid pid"},
		"no pane name":          {out: "4242\t", wantErr: "invalid output"},
		"no separator":          {out: "4242", wantErr: "invalid output"},
	}
	for name, tc := range tests {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			client := NewClient(newMock(func(context.Context, ...string) (string, error) { return tc.out, nil }))
			pid, canonical, err := client.PaneIdentity(t.Context(), "%7")
			if tc.wantErr == "" {
				if err != nil || pid != tc.wantPID || canonical != "qm-1:@3.%7" {
					t.Fatalf("PaneIdentity = %d, %q, %v", pid, canonical, err)
				}
				return
			}
			if err == nil || !strings.Contains(err.Error(), tc.wantErr) {
				t.Fatalf("err = %v, want one containing %q", err, tc.wantErr)
			}
			if got := errors.Is(err, ErrPaneExited); got != tc.exited {
				t.Errorf("errors.Is(err, ErrPaneExited) = %v, want %v", got, tc.exited)
			}
		})
	}
}

// ListAgentPanes lists every agent pane of the server in one call, with how a
// dead one ended and when, and fails on a server that does not answer.
func TestListAgentPanes(t *testing.T) {
	t.Parallel()
	out := strings.Join([]string{
		"qm-a\t%3\t0\t\t\t\tagent",
		"qm-b\t%4\t1\t17\t\t1796704732\tagent",
		"qm-c\t%5\t1\t\t9\t\tagent",
		"qm-d\t%6\t1\t1\t\t1796704732\tshell",
		"user\t%7\t0\t\t\t\t",
	}, "\n")
	m := newMock(func(_ context.Context, args ...string) (string, error) {
		if args[0] != "list-panes" || args[1] != "-a" || !strings.Contains(flagVal(args, "-F"), "#{pane_dead_time}") {
			t.Errorf("unexpected args: %v", args)
		}
		return out, nil
	})
	got, err := NewClient(m).ListAgentPanes(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	want := []AgentPane{
		{Session: "qm-a", PaneStatus: PaneStatus{ID: "%3"}},
		{Session: "qm-b", PaneStatus: PaneStatus{ID: "%4", Dead: true, Exit: "exit 17"}, DeadAt: time.Unix(1796704732, 0)},
		{Session: "qm-c", PaneStatus: PaneStatus{ID: "%5", Dead: true, Exit: "signal 9"}},
	}
	if !slices.Equal(got, want) {
		t.Fatalf("ListAgentPanes = %+v, want %+v", got, want)
	}

	failing := newMock(func(context.Context, ...string) (string, error) {
		return "", &ExitError{Code: 1, Stderr: "no server running"}
	})
	if panes, err := NewClient(failing).ListAgentPanes(t.Context()); err == nil || panes != nil {
		t.Errorf("ListAgentPanes on a failing server = %v, %v; want an error", panes, err)
	}
	malformed := newMock(func(context.Context, ...string) (string, error) { return "qm-a\t%3\tagent", nil })
	if _, err := NewClient(malformed).ListAgentPanes(t.Context()); err == nil {
		t.Error("ListAgentPanes accepted a malformed line")
	}
}

// RolePane reads the role pane's ID and, for a dead pane (remain-on-exit),
// how its process ended.
func TestRolePane(t *testing.T) {
	t.Parallel()
	tests := map[string]struct {
		out     string
		want    PaneStatus
		wantErr error
	}{
		"alive":      {out: "%3\t0\t\t\tagent", want: PaneStatus{ID: "%3"}},
		"exited":     {out: "%3\t1\t17\t\tagent", want: PaneStatus{ID: "%3", Dead: true, Exit: "exit 17"}},
		"signalled":  {out: "%3\t1\t\t9\tagent", want: PaneStatus{ID: "%3", Dead: true, Exit: "signal 9"}},
		"unknown":    {out: "%3\t1\t\t\tagent", want: PaneStatus{ID: "%3", Dead: true, Exit: "an unknown status"}},
		"other role": {out: "%3\t0\t\t\tshell\n%4\t1\t2\t\tagent", want: PaneStatus{ID: "%4", Dead: true, Exit: "exit 2"}},
		"none":       {out: "%3\t0\t\t\tshell", wantErr: ErrRoleNotFound},
		"two":        {out: "%3\t0\t\t\tagent\n%4\t0\t\t\tagent", wantErr: ErrRoleAmbiguous},
	}
	for name, tt := range tests {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			m := newMock(func(_ context.Context, args ...string) (string, error) {
				if args[0] != "list-panes" || flagVal(args, "-t") != "=qm-a:" || !strings.Contains(flagVal(args, "-F"), "#{pane_dead_status}") {
					t.Errorf("unexpected args: %v", args)
				}
				return tt.out, nil
			})
			got, err := NewClient(m).RolePane(t.Context(), "qm-a", RoleAgent)
			if tt.wantErr != nil {
				if !errors.Is(err, tt.wantErr) {
					t.Fatalf("RolePane error = %v, want %v", err, tt.wantErr)
				}
				return
			}
			if err != nil || got != tt.want {
				t.Fatalf("RolePane = %+v, %v; want %+v", got, err, tt.want)
			}
		})
	}
}

// ---------------------------------------------------------------------------
// Paste
// ---------------------------------------------------------------------------

// inputMock is a paneMock that also takes stdin, recording each load-buffer text.
type inputMock struct {
	*mockRunner
	stdin []string
}

func (m *inputMock) RunInput(ctx context.Context, stdin string, args ...string) (string, error) {
	m.stdin = append(m.stdin, stdin)
	return m.Run(ctx, args...)
}

func callNames(m *mockRunner) []string {
	var names []string
	for _, c := range m.calls {
		if c.args[0] == "display-message" {
			continue
		}
		names = append(names, c.args[0])
	}
	return names
}

// The text goes in by a named buffer loaded from stdin, then a bracketed paste into the
// pane ID, then Enter: no send-keys of the text.
func TestPasteWithPaneCheck_LoadsABufferPastesAndSubmits(t *testing.T) {
	t.Parallel()
	m := &inputMock{mockRunner: paneMock(nil)}
	c := NewClient(m)
	text := "line one\nline two"
	result := c.PasteWithPaneCheck(t.Context(), t.TempDir(), "=qm-s:0.1", text, nil, nil)
	if !result.Submitted || result.Err != nil {
		t.Fatalf("result = %+v", result)
	}
	if !slices.Equal(m.stdin, []string{text}) {
		t.Fatalf("stdin = %q, want the text once", m.stdin)
	}
	if got, want := callNames(m.mockRunner), []string{"load-buffer", "paste-buffer", "send-keys"}; !slices.Equal(got, want) {
		t.Fatalf("commands = %v, want %v", got, want)
	}
	var load []string
	for _, call := range m.calls {
		if call.args[0] == "load-buffer" {
			load = call.args
		}
	}
	name := load[2]
	if !strings.HasPrefix(name, "qm-send-") || !slices.Equal(load, []string{"load-buffer", "-b", name, "-"}) {
		t.Fatalf("load-buffer = %v", load)
	}
	for _, call := range m.calls {
		switch call.args[0] {
		case "paste-buffer":
			if want := []string{"paste-buffer", "-p", "-r", "-d", "-b", name, "-t", "%5"}; !slices.Equal(call.args, want) {
				t.Fatalf("paste-buffer = %v, want %v", call.args, want)
			}
		case "send-keys":
			if want := []string{"send-keys", "-t", "%5", "Enter"}; !slices.Equal(call.args, want) {
				t.Fatalf("send-keys = %v, want only %v", call.args, want)
			}
		}
	}
}

// A refused check pastes and loads nothing.
func TestPasteWithPaneCheck_RefusalPastesNothing(t *testing.T) {
	t.Parallel()
	m := &inputMock{mockRunner: paneMock(nil)}
	c := NewClient(m)
	refused := errors.New("not at its prompt")
	result := c.PasteWithPaneCheck(t.Context(), t.TempDir(), "=qm-s:0.1", "hi", func(context.Context, string) error { return refused }, nil)
	if !errors.Is(result.Err, refused) || len(m.stdin) != 0 {
		t.Fatalf("result = %+v, stdin %q; want the refusal and no buffer", result, m.stdin)
	}
	if names := callNames(m.mockRunner); len(names) != 0 {
		t.Fatalf("commands after a refusal: %v", names)
	}
}

// A paste that fails deletes its buffer, and no Enter follows.
func TestPasteWithPaneCheck_FailedPasteDeletesTheBuffer(t *testing.T) {
	t.Parallel()
	m := &inputMock{mockRunner: paneMock(func(args []string) (string, error, bool) {
		if args[0] == "paste-buffer" {
			return "", errors.New("boom"), true
		}
		return "", nil, false
	})}
	c := NewClient(m)
	result := c.PasteWithPaneCheck(t.Context(), t.TempDir(), "=qm-s:0.1", "a\nb", nil, nil)
	if result.Err == nil || result.Submitted {
		t.Fatalf("result = %+v, want an error", result)
	}
	if got, want := callNames(m.mockRunner), []string{"load-buffer", "paste-buffer", "delete-buffer"}; !slices.Equal(got, want) {
		t.Fatalf("commands = %v, want %v", got, want)
	}
}

// A failed load leaves no buffer to delete.
func TestPasteWithPaneCheck_FailedLoadStops(t *testing.T) {
	t.Parallel()
	m := &inputMock{mockRunner: paneMock(func(args []string) (string, error, bool) {
		if args[0] == "load-buffer" {
			return "", errors.New("boom"), true
		}
		return "", nil, false
	})}
	result := NewClient(m).PasteWithPaneCheck(t.Context(), t.TempDir(), "=qm-s:0.1", "a\nb", nil, nil)
	if result.Err == nil {
		t.Fatal("want an error")
	}
	if got, want := callNames(m.mockRunner), []string{"load-buffer"}; !slices.Equal(got, want) {
		t.Fatalf("commands = %v, want %v", got, want)
	}
}

// A runner that cannot pass stdin fails the paste before it types anything.
func TestPasteWithPaneCheck_RunnerWithoutStdinFails(t *testing.T) {
	t.Parallel()
	m := paneMock(nil)
	result := NewClient(m).PasteWithPaneCheck(t.Context(), t.TempDir(), "=qm-s:0.1", "a\nb", nil, nil)
	if result.Err == nil || result.Submitted {
		t.Fatalf("result = %+v, want an error", result)
	}
	if keys := sentKeys(m); len(keys) != 0 {
		t.Fatalf("keys sent: %v", keys)
	}
}
