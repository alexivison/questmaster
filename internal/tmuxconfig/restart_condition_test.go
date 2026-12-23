package tmuxconfig_test

import (
	"context"
	"slices"
	"testing"

	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxconfig"
)

// refusingRunner answers the restart's if-shell with output and keeps its arguments.
type refusingRunner struct {
	root, output string
	ifShell      []string
}

func (r *refusingRunner) Run(_ context.Context, args ...string) (string, error) {
	switch args[0] {
	case "show-options":
		return tmuxconfig.RootMarker(r.root, "questmaster"), nil
	case "if-shell":
		r.ifShell = append([]string(nil), args...)
		return r.output, nil
	default:
		panic("unexpected tmux command: " + args[0])
	}
}

// The kill is the TRUE branch: an expansion that fails or is cut short must refuse.
func TestRestartIfEmptyKillsOnlyOnProofOfAnEmptyServer(t *testing.T) {
	t.Setenv("QUESTMASTER_TMUX_LABEL", "questmaster")
	r := &refusingRunner{root: t.TempDir(), output: "2x"}
	if _, err := tmuxconfig.RestartIfEmpty(t.Context(), tmux.NewClient(r), r.root); err != nil {
		t.Fatal(err)
	}
	const count = "#{server_sessions}#{S:#{?#{==:#{session_name},battle-report-questmaster},x,}}"
	want := []string{
		"if-shell", "-F", "#{||:#{==:" + count + ",0},#{==:" + count + ",1x}}",
		"kill-server", `display-message -p -F "` + count + `"`,
	}
	if !slices.Equal(r.ifShell, want) {
		t.Fatalf("if-shell = %q, want %q", r.ifShell, want)
	}
}

func TestRestartIfEmptyReadsTheRefusalCount(t *testing.T) {
	t.Setenv("QUESTMASTER_TMUX_LABEL", "questmaster")
	for _, tc := range []struct {
		output string
		// sessions is the refused count; 0 means the output is an error.
		sessions int
	}{
		{"1", 1},
		{"3", 3},
		{"2x", 1},
		{"3x", 2},
		{"0", 0},
		{"1x", 0},
		{"0x", 0},
		{"x", 0},
		{"2xx", 0},
		{"x2", 0},
		{"-1", 0},
		{"+1", 0},
		{"two", 0},
	} {
		r := &refusingRunner{root: t.TempDir(), output: tc.output}
		result, err := tmuxconfig.RestartIfEmpty(t.Context(), tmux.NewClient(r), r.root)
		if tc.sessions == 0 {
			if err == nil || result != (tmuxconfig.RestartResult{}) {
				t.Errorf("%q: result = %+v, %v; want an error", tc.output, result, err)
			}
			continue
		}
		if want := (tmuxconfig.RestartResult{Refused: true, Sessions: tc.sessions}); err != nil || result != want {
			t.Errorf("%q: result = %+v, %v; want %+v", tc.output, result, err, want)
		}
	}
}
