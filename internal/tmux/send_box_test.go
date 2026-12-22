package tmux

import (
	"context"
	"errors"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/tuiscreen"
)

// readFake maps a fake pane's screen to a Box: "empty", "holds", or anything else.
func readFake(screen string) tuiscreen.Box {
	switch screen {
	case "empty":
		return tuiscreen.BoxEmpty
	case "holds":
		return tuiscreen.BoxHolds
	}
	return tuiscreen.BoxUnknown
}

// boxPane is paneMock with an input box: screen says what the box shows after the
// given number of Enters.
func boxPane(screen func(enters int) (string, error)) *mockRunner {
	enters := 0
	return paneMock(func(args []string) (string, error, bool) {
		switch args[0] {
		case "send-keys":
			if args[len(args)-1] == "Enter" {
				enters++
			}
		case "capture-pane":
			out, err := screen(enters)
			return out, err, true
		}
		return "", nil, false
	})
}

func TestSend_LooksAtTheInputBoxAfterEnter(t *testing.T) {
	t.Parallel()
	unreadable := errors.New("no screen")
	for _, tc := range []struct {
		name        string
		screen      func(enters int) (string, error)
		enters      int
		unconfirmed string // a part of the reason; "" when the send is confirmed
		notSent     bool
	}{
		{"the first Enter submits", func(n int) (string, error) { return []string{"holds", "empty"}[n], nil }, 1, "", false},
		{"the second Enter submits", func(n int) (string, error) { return []string{"holds", "holds", "empty"}[n], nil }, 2, "", false},
		{"no Enter submits", func(int) (string, error) { return "holds", nil }, 2, "", true},
		{"unknown screen", func(int) (string, error) { return "a dialog", nil }, 1, "does not show", false},
		{"a dialog opens after Enter", func(n int) (string, error) { return []string{"holds", "a dialog"}[n], nil }, 1, "does not show", false},
		{"a dialog opens after the second Enter", func(n int) (string, error) { return []string{"holds", "holds", "a dialog"}[n], nil }, 2, "does not show", false},
		{"unreadable screen", func(int) (string, error) { return "", unreadable }, 1, "could not be read", false},
		{"the text was never drawn", func(int) (string, error) { return "empty", nil }, 1, "never seen", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			m := boxPane(tc.screen)
			result := NewClient(m).SendWithPaneCheck(t.Context(), t.TempDir(), "=qm-s:0.0", "msg", nil, readFake)

			if errors.Is(result.Err, ErrTypedNotSent) != tc.notSent || result.Submitted == tc.notSent {
				t.Fatalf("result = %+v, want not sent %v", result, tc.notSent)
			}
			if (result.Unconfirmed != "") != (tc.unconfirmed != "") || !strings.Contains(result.Unconfirmed, tc.unconfirmed) {
				t.Fatalf("unconfirmed = %q, want %q", result.Unconfirmed, tc.unconfirmed)
			}
			want := [][]string{{"send-keys", "-t", "%5", "-l", "--", "msg"}}
			for range tc.enters {
				want = append(want, []string{"send-keys", "-t", "%5", "Enter"})
			}
			if got := sentKeys(m); !slices.EqualFunc(got, want, slices.Equal) {
				t.Fatalf("send-keys calls = %q, want %q", got, want)
			}
		})
	}
}

// A TUI that draws the text only after Enter was pressed is waited for.
func TestSend_WaitsForATextDrawnLate(t *testing.T) {
	t.Parallel()
	looks := 0
	m := boxPane(func(int) (string, error) {
		looks++
		return []string{"empty", "empty", "holds", "empty"}[min(looks-1, 3)], nil
	})
	result := NewClient(m).SendWithPaneCheck(t.Context(), t.TempDir(), "=qm-s:0.0", "msg", nil, readFake)
	if !result.Submitted || result.Unconfirmed != "" || len(sentKeys(m)) != 2 {
		t.Fatalf("result = %+v, keys %q; want one confirmed Enter", result, sentKeys(m))
	}
}

// A pane scrolled into copy mode takes no second Enter: it would not reach the agent.
func TestSend_NoSecondEnterInCopyMode(t *testing.T) {
	t.Parallel()
	enters := 0
	m := paneMock(func(args []string) (string, error, bool) {
		switch {
		case args[0] == "send-keys" && args[len(args)-1] == "Enter":
			enters++
		case args[0] == "capture-pane":
			return "holds", nil, true
		case args[len(args)-1] == "#{pane_in_mode}" && enters > 0:
			return "1", nil, true
		}
		return "", nil, false
	})
	result := NewClient(m).SendWithPaneCheck(t.Context(), t.TempDir(), "=qm-s:0.0", "msg", nil, readFake)
	if !errors.Is(result.Err, ErrTypedNotSent) || enters != 1 {
		t.Fatalf("result = %+v after %d Enters, want not sent after one", result, enters)
	}
}

// The look is part of the send's deadline. One that ends during it is no transport
// error, which an alert would retry by typing the text again.
func TestSend_LookStaysWithinTheDeadline(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		screen  string
		notSent bool
	}{{"holds", true}, {"a dialog", false}} {
		t.Run(tc.screen, func(t *testing.T) {
			t.Parallel()
			ctx, cancel := context.WithCancel(t.Context())
			defer cancel()
			looks := 0
			m := paneMock(func(args []string) (string, error, bool) {
				if args[0] == "capture-pane" {
					if looks++; looks == 4 {
						cancel()
					}
				}
				if ctx.Err() != nil {
					return "", ctx.Err(), true
				}
				return tc.screen, nil, args[0] == "capture-pane"
			})
			result := NewClient(m).SendWithPaneCheck(ctx, t.TempDir(), "=qm-s:0.0", "msg", nil, readFake)
			if errors.Is(result.Err, ErrTypedNotSent) != tc.notSent || result.Submitted == tc.notSent {
				t.Fatalf("result = %+v, want not sent %v", result, tc.notSent)
			}
		})
	}
	t.Run("the whole send", func(t *testing.T) {
		t.Parallel()
		c := NewClient(boxPane(func(int) (string, error) { return "holds", nil }))
		c.SendTimeout = sendSubmitReserve + 100*time.Millisecond
		began := time.Now()
		result := c.SendWithPaneCheck(t.Context(), t.TempDir(), "=qm-s:0.0", "msg", nil, readFake)
		if elapsed := time.Since(began); elapsed > c.SendTimeout+time.Second || !errors.Is(result.Err, ErrTypedNotSent) {
			t.Fatalf("result = %+v after %s, want not sent within %s", result, elapsed, c.SendTimeout)
		}
	})
}
