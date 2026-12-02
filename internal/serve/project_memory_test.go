package serve

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

func projectMemoryTestRequest(t *testing.T, method string, data map[string]any) Request {
	t.Helper()
	return Request{ID: json.RawMessage(`"memory-test"`), Method: method, Data: mustProjectJSON(t, data)}
}

// windowRunner answers the new-window call a memory edit makes and records every
// tmux call it receives.
type windowRunner struct {
	mu    sync.Mutex
	calls [][]string
}

func (r *windowRunner) Run(_ context.Context, args ...string) (string, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.calls = append(r.calls, slices.Clone(args))
	if len(args) > 0 && args[0] == "new-window" {
		return "@4\n", nil
	}
	return "", nil
}

func (r *windowRunner) recorded() [][]string {
	r.mu.Lock()
	defer r.mu.Unlock()
	return slices.Clone(r.calls)
}

// memoryEditFixture is a managed session in an added project folder. Its
// session is recorded on the questmaster tmux server, and the router also knows
// the default server, dev_previous, so a call to the wrong one shows up.
type memoryEditFixture struct {
	srv       *Server
	store     *state.Store
	folder    string
	projectID string
	legacy    *windowRunner
	named     *windowRunner
}

func newMemoryEditFixture(t *testing.T) memoryEditFixture {
	t.Helper()
	env := seedServeFixture(t)
	folder := mkProjectFolder(t, filepath.Join(resolvedProjectTempDir(t), "example-app"))
	id, resolved, err := state.ProjectIDForFolder(folder)
	if err != nil {
		t.Fatalf("project ID for %s: %v", folder, err)
	}
	if err := state.NewProjectStore(env.store.Root()).Update(func(reg *state.ProjectRegistry) error {
		reg.SetPath(id, resolved)
		return nil
	}); err != nil {
		t.Fatalf("add project folder: %v", err)
	}
	if err := env.store.Update("qm-demo", func(m *state.Manifest) {
		m.Cwd = resolved
		m.TmuxServer = "questmaster"
	}); err != nil {
		t.Fatalf("point session at project: %v", err)
	}
	legacy, named := &windowRunner{}, &windowRunner{}
	router := tmuxroute.New(env.store, map[string]*tmux.Client{"dev_previous": tmux.NewClient(legacy), "questmaster": tmux.NewClient(named)}, func() string { return "dev_previous" }, nil)
	return memoryEditFixture{
		srv:       &Server{Snapshotter: testSnapshotter(env.store, tmux.NewClient(legacy), nil), TmuxRouter: router},
		store:     env.store,
		folder:    resolved,
		projectID: id,
		legacy:    legacy,
		named:     named,
	}
}

func (f memoryEditFixture) assertNoTmuxCalls(t *testing.T) {
	t.Helper()
	if calls := f.legacy.recorded(); len(calls) != 0 {
		t.Fatalf("legacy server received %q, want no calls", calls)
	}
	if calls := f.named.recorded(); len(calls) != 0 {
		t.Fatalf("recorded server received %q, want no calls", calls)
	}
}

func TestProjectMemoryEditOpensWindowOnTheSessionsServer(t *testing.T) {
	t.Setenv("SHELL", "/bin/zsh")
	t.Setenv("QUESTMASTER_BIN", "/opt/questmaster-dev/qm")
	f := newMemoryEditFixture(t)

	resp := f.srv.HandleRequest(t.Context(), projectMemoryTestRequest(t, "project.memory.edit", map[string]any{"project_id": f.projectID, "session_id": "qm-demo"}))
	if resp.OK == nil || !*resp.OK {
		t.Fatalf("project.memory.edit: %s", resp.Error)
	}
	got, ok := resp.Data.(ProjectMemoryEditResult)
	if !ok {
		t.Fatalf("project.memory.edit data = %T, want ProjectMemoryEditResult", resp.Data)
	}
	if want := (ProjectMemoryEditResult{ProjectID: f.projectID, SessionID: "qm-demo", WindowID: "@4"}); got != want {
		t.Fatalf("project.memory.edit = %+v, want %+v", got, want)
	}
	if calls := f.legacy.recorded(); len(calls) != 0 {
		t.Fatalf("legacy server received %q, want no calls", calls)
	}
	calls := f.named.recorded()
	if len(calls) != 1 || len(calls[0]) != 11 {
		t.Fatalf("recorded server received %q, want one new-window call", calls)
	}
	wantArgs := []string{"new-window", "-P", "-F", "#{window_id}", "-t", "=qm-demo:", "-n", "memory", "-c", f.folder}
	if !slices.Equal(calls[0][:10], wantArgs) {
		t.Fatalf("new-window args = %q, want %q", calls[0][:10], wantArgs)
	}
	want := projectMemoryEditCommand("/bin/zsh", f.store.Root(), "/opt/questmaster-dev/qm", f.folder)
	if command := calls[0][10]; command != want {
		t.Fatalf("window command = %q, want %q", command, want)
	}
}

func TestProjectMemoryEditOpensWindowInAnySession(t *testing.T) {
	t.Setenv("SHELL", "/bin/zsh")
	t.Setenv("QUESTMASTER_BIN", "/opt/questmaster-dev/qm")
	tests := []struct {
		name      string
		inProject bool
	}{
		{name: "plain shell in the project", inProject: true},
		{name: "plain shell outside every project", inProject: false},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			f := newMemoryEditFixture(t)
			cwd := t.TempDir()
			if tt.inProject {
				cwd = f.folder
			}
			if err := f.store.Create(state.Manifest{SessionID: "qm-shell", TmuxServer: "questmaster", Cwd: cwd}); err != nil {
				t.Fatalf("create shell session: %v", err)
			}

			resp := f.srv.HandleRequest(t.Context(), projectMemoryTestRequest(t, "project.memory.edit", map[string]any{"project_id": f.projectID, "session_id": "qm-shell"}))
			if resp.OK == nil || !*resp.OK {
				t.Fatalf("project.memory.edit: %s", resp.Error)
			}
			if calls := f.legacy.recorded(); len(calls) != 0 {
				t.Fatalf("legacy server received %q, want no calls", calls)
			}
			calls := f.named.recorded()
			if len(calls) != 1 || len(calls[0]) != 11 {
				t.Fatalf("recorded server received %q, want one new-window call", calls)
			}
			// The window starts in the project's folder and edits that folder's note,
			// whatever folder the session is in.
			wantArgs := []string{"new-window", "-P", "-F", "#{window_id}", "-t", "=qm-shell:", "-n", "memory", "-c", f.folder}
			if !slices.Equal(calls[0][:10], wantArgs) {
				t.Fatalf("new-window args = %q, want %q", calls[0][:10], wantArgs)
			}
			want := projectMemoryEditCommand("/bin/zsh", f.store.Root(), "/opt/questmaster-dev/qm", f.folder)
			if command := calls[0][10]; command != want {
				t.Fatalf("window command = %q, want %q", command, want)
			}
		})
	}
}

func TestProjectMemoryEditRefusesUnknownProjectsAndSessions(t *testing.T) {
	f := newMemoryEditFixture(t)

	tests := []struct {
		name    string
		data    map[string]any
		wantErr string
	}{
		{name: "unknown session", data: map[string]any{"project_id": f.projectID, "session_id": "qm-missing"}, wantErr: `session "qm-missing" not found`},
		{name: "unknown project", data: map[string]any{"project_id": "/example/other/.git", "session_id": "qm-demo"}, wantErr: `project "/example/other/.git" not found`},
		{name: "no project ID", data: map[string]any{"session_id": "qm-demo"}, wantErr: "project_id is required"},
		{name: "no session ID", data: map[string]any{"project_id": f.projectID}, wantErr: "session_id is required"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			resp := f.srv.HandleRequest(t.Context(), projectMemoryTestRequest(t, "project.memory.edit", tt.data))
			if resp.OK == nil || *resp.OK {
				t.Fatalf("project.memory.edit accepted %v", tt.data)
			}
			if !strings.Contains(resp.Error, tt.wantErr) {
				t.Fatalf("project.memory.edit error = %q, want it to mention %q", resp.Error, tt.wantErr)
			}
			f.assertNoTmuxCalls(t)
		})
	}
}

func TestProjectMemoryEditRejectsMalformedData(t *testing.T) {
	f := newMemoryEditFixture(t)

	// The shared mutation decoder reads the request first, so malformed JSON
	// fails there; the handler's own decoder names the edit itself.
	resp := f.srv.HandleRequest(t.Context(), Request{Method: "project.memory.edit", Data: json.RawMessage(`{"project_id":`)})
	if resp.OK == nil || *resp.OK || !strings.Contains(resp.Error, "decode mutation data") {
		t.Fatalf("malformed project.memory.edit: OK=%v error=%q, want a decode error", resp.OK, resp.Error)
	}
	if _, err := f.srv.mutateProjectMemoryEdit(t.Context(), json.RawMessage(`{"project_id":`)); err == nil || !strings.Contains(err.Error(), "decode project memory edit") {
		t.Fatalf("mutateProjectMemoryEdit error = %v, want a decode error", err)
	}
	f.assertNoTmuxCalls(t)
}

func TestProjectMemoryEditCommandRunsThroughTheInteractiveShell(t *testing.T) {
	t.Parallel()
	got := projectMemoryEditCommand("/bin/zsh", "/state", "/qm", "/work/app")
	want := `unset TMUX TMUX_PANE TMUX_TMPDIR; '/bin/zsh' -i -c 'export QUESTMASTER_STATE_ROOT='"'"'/state'"'"'; '"'"'/qm'"'"' memory edit --project '"'"'/work/app'"'"' || { s=$?; printf '"'"'\nmemory edit failed (exit %s); press Enter to close.'"'"' "$s"; read -r _; }'`
	if got != want {
		t.Fatalf("projectMemoryEditCommand =\n%s\nwant\n%s", got, want)
	}
}

func TestProjectMemoryShell(t *testing.T) {
	tests := []struct {
		name  string
		value string
		unset bool
		want  string
	}{
		{name: "the user's shell", value: "/bin/zsh", want: "/bin/zsh"},
		{name: "surrounding space is trimmed", value: " /bin/bash ", want: "/bin/bash"},
		{name: "blank falls back to sh", value: "  ", want: "/bin/sh"},
		{name: "unset falls back to sh", unset: true, want: "/bin/sh"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Setenv("SHELL", tt.value)
			if tt.unset {
				if err := os.Unsetenv("SHELL"); err != nil {
					t.Fatal(err)
				}
			}
			if got := projectMemoryShell(); got != tt.want {
				t.Fatalf("projectMemoryShell() = %q, want %q", got, tt.want)
			}
		})
	}
}
