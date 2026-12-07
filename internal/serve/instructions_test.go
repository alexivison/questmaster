//go:build linux || darwin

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
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/fsnotify/fsnotify"
)

func instructionsTestRequest(t *testing.T, method string, data map[string]any) Request {
	t.Helper()
	return Request{ID: json.RawMessage(`"instructions-test"`), Method: method, Data: mustProjectJSON(t, data)}
}

// windowRunner answers the new-window call an instructions edit makes and records every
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

// instructionsFixture is a managed session in an added project folder. Its
// session is recorded on the questmaster tmux server, and the router also knows
// the default server, dev_previous, so a call to the wrong one shows up.
type instructionsFixture struct {
	srv       *Server
	store     *state.Store
	folder    string
	projectID string
	legacy    *windowRunner
	named     *windowRunner
}

func newInstructionsFixture(t *testing.T) instructionsFixture {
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
	return instructionsFixture{
		srv:       &Server{Snapshotter: testSnapshotter(env.store, tmux.NewClient(legacy), nil), TmuxRouter: router},
		store:     env.store,
		folder:    resolved,
		projectID: id,
		legacy:    legacy,
		named:     named,
	}
}

func (f instructionsFixture) assertNoTmuxCalls(t *testing.T) {
	t.Helper()
	if calls := f.legacy.recorded(); len(calls) != 0 {
		t.Fatalf("legacy server received %q, want no calls", calls)
	}
	if calls := f.named.recorded(); len(calls) != 0 {
		t.Fatalf("recorded server received %q, want no calls", calls)
	}
}

func TestInstructionsEditOpensWindowOnTheSessionsServer(t *testing.T) {
	t.Setenv("SHELL", "/bin/zsh")
	t.Setenv("QUESTMASTER_BIN", "/opt/questmaster-dev/qm")
	tests := []struct {
		name     string
		audience string
		project  bool
	}{
		{name: "general instructions start in the session's folder", audience: "worker"},
		{name: "project instructions start in the project's folder", audience: "shared", project: true},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			f := newInstructionsFixture(t)
			data := map[string]any{"audience": tt.audience, "session_id": "qm-demo"}
			want := InstructionsEditResult{Audience: tt.audience, SessionID: "qm-demo", WindowID: "@4"}
			projectPath := ""
			if tt.project {
				data["project_id"] = f.projectID
				want.ProjectID = f.projectID
				projectPath = f.folder
			}
			resp := f.srv.HandleRequest(t.Context(), instructionsTestRequest(t, "instructions.edit", data))
			if resp.OK == nil || !*resp.OK {
				t.Fatalf("instructions.edit: %s", resp.Error)
			}
			got, ok := resp.Data.(InstructionsEditResult)
			if !ok || got != want {
				t.Fatalf("instructions.edit = %#v, want %+v", resp.Data, want)
			}
			if calls := f.legacy.recorded(); len(calls) != 0 {
				t.Fatalf("legacy server received %q, want no calls", calls)
			}
			calls := f.named.recorded()
			if len(calls) != 1 || len(calls[0]) != 11 {
				t.Fatalf("recorded server received %q, want one new-window call", calls)
			}
			// The fixture's session sits in the project's folder, so both start there.
			wantArgs := []string{"new-window", "-P", "-F", "#{window_id}", "-t", "=qm-demo:", "-n", "instructions", "-c", f.folder}
			if !slices.Equal(calls[0][:10], wantArgs) {
				t.Fatalf("new-window args = %q, want %q", calls[0][:10], wantArgs)
			}
			if command, want := calls[0][10], instructionsEditCommand("/bin/zsh", f.store.Root(), "/opt/questmaster-dev/qm", tt.audience, projectPath); command != want {
				t.Fatalf("window command = %q, want %q", command, want)
			}
		})
	}
}

func TestInstructionsEditCommandRunsThroughTheInteractiveShell(t *testing.T) {
	t.Parallel()
	got := instructionsEditCommand("/bin/zsh", "/state", "/qm", "worker", "")
	want := `unset TMUX TMUX_PANE TMUX_TMPDIR; '/bin/zsh' -i -c 'export QUESTMASTER_STATE_ROOT='"'"'/state'"'"'; '"'"'/qm'"'"' instructions edit --audience '"'"'worker'"'"' --global || { s=$?; printf '"'"'\ninstructions edit failed (exit %s); press Enter to close.'"'"' "$s"; read -r _; }'`
	if got != want {
		t.Fatalf("instructionsEditCommand =\n%s\nwant\n%s", got, want)
	}
	if project := instructionsEditCommand("/bin/sh", "/state", "/qm", "master", "/work/app"); !strings.Contains(project, "--project") || strings.Contains(project, "--global") {
		t.Fatalf("project command = %q, want --project and no --global", project)
	}
}

func TestInstructionsMutationsRefuseBadInput(t *testing.T) {
	f := newInstructionsFixture(t)
	tests := []struct {
		name    string
		method  string
		data    map[string]any
		wantErr string
	}{
		{name: "edit: unknown audience", method: "instructions.edit", data: map[string]any{"audience": "shell", "session_id": "qm-demo"}, wantErr: "audience must be shared, master or worker"},
		{name: "edit: no audience", method: "instructions.edit", data: map[string]any{"session_id": "qm-demo"}, wantErr: "audience must be shared, master or worker"},
		{name: "edit: unknown project", method: "instructions.edit", data: map[string]any{"audience": "shared", "project_id": "/example/other/.git", "session_id": "qm-demo"}, wantErr: `project "/example/other/.git" not found`},
		{name: "edit: unknown session", method: "instructions.edit", data: map[string]any{"audience": "master", "session_id": "qm-missing"}, wantErr: `session "qm-missing" not found`},
		{name: "edit: no session", method: "instructions.edit", data: map[string]any{"audience": "master"}, wantErr: "session_id is required"},
		{name: "edit: a project has no master slot", method: "instructions.edit", data: map[string]any{"audience": "master", "project_id": f.projectID, "session_id": "qm-demo"}, wantErr: "a project has one instructions slot, for both roles"},
		{name: "reset: a project has no worker slot", method: "instructions.reset", data: map[string]any{"audience": "worker", "project_id": f.projectID}, wantErr: "a project has one instructions slot, for both roles"},
		{name: "read: a project has no master slot", method: "instructions.read", data: map[string]any{"audience": "master", "project_id": f.projectID}, wantErr: "a project has one instructions slot, for both roles"},
		{name: "write: a project has no worker slot", method: "instructions.write", data: map[string]any{"audience": "worker", "project_id": f.projectID, "text": "x", "base_rev": ""}, wantErr: "a project has one instructions slot, for both roles"},
		{name: "reset: unknown audience", method: "instructions.reset", data: map[string]any{"audience": "reviewer"}, wantErr: "audience must be shared, master or worker"},
		{name: "reset: unknown project", method: "instructions.reset", data: map[string]any{"audience": "shared", "project_id": "/example/other/.git"}, wantErr: `project "/example/other/.git" not found`},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			resp := f.srv.HandleRequest(t.Context(), instructionsTestRequest(t, tt.method, tt.data))
			if resp.OK == nil || *resp.OK {
				t.Fatalf("%s accepted %v", tt.method, tt.data)
			}
			if !strings.Contains(resp.Error, tt.wantErr) {
				t.Fatalf("%s error = %q, want it to mention %q", tt.method, resp.Error, tt.wantErr)
			}
			f.assertNoTmuxCalls(t)
		})
	}
	if _, err := f.srv.mutateInstructionsEdit(t.Context(), json.RawMessage(`{"audience":`)); err == nil || !strings.Contains(err.Error(), "decode instructions") {
		t.Fatalf("mutateInstructionsEdit error = %v, want a decode error", err)
	}
}

func TestInstructionsResetRemovesTheSavedFile(t *testing.T) {
	f := newInstructionsFixture(t)
	files := state.NewInstructionsStore(f.store.Root())
	if err := files.Write("master", "", "General."); err != nil {
		t.Fatal(err)
	}
	if err := files.Write("shared", f.projectID, "Project."); err != nil {
		t.Fatal(err)
	}
	if err := files.Write("worker", "", "Other audience."); err != nil {
		t.Fatal(err)
	}

	resp := f.srv.HandleRequest(t.Context(), instructionsTestRequest(t, "instructions.reset", map[string]any{"audience": "shared", "project_id": f.projectID}))
	if resp.OK == nil || !*resp.OK {
		t.Fatalf("instructions.reset project: %s", resp.Error)
	}
	if encoded, _ := json.Marshal(resp.Data); string(encoded) != `{"audience":"shared","project_id":"`+f.projectID+`"}` {
		t.Fatalf("project reset reply = %s", encoded)
	}
	if files.Exists("shared", f.projectID) || !files.Exists("master", "") {
		t.Fatal("a project reset must clear only the project's file")
	}

	resp = f.srv.HandleRequest(t.Context(), instructionsTestRequest(t, "instructions.reset", map[string]any{"audience": "master"}))
	if resp.OK == nil || !*resp.OK {
		t.Fatalf("instructions.reset general: %s", resp.Error)
	}
	if encoded, _ := json.Marshal(resp.Data); string(encoded) != `{"audience":"master"}` {
		t.Fatalf("general reset reply = %s", encoded)
	}
	if files.Exists("master", "") || !files.Exists("worker", "") {
		t.Fatal("a general reset must remove only that audience's general file")
	}
	// Resetting what has no file is not an error.
	resp = f.srv.HandleRequest(t.Context(), instructionsTestRequest(t, "instructions.reset", map[string]any{"audience": "master"}))
	if resp.OK == nil || !*resp.OK {
		t.Fatalf("second reset: %s", resp.Error)
	}
}

func TestTrackerReportsInstructionsPresence(t *testing.T) {
	env := seedServeFixture(t)
	srv := &Server{Snapshotter: testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })}
	project := addProjectFolder(t, srv, t.TempDir(), "app", "")
	files := state.NewInstructionsStore(env.store.Root())
	snapshot := func() (TrackerSnapshot, string) {
		t.Helper()
		tracker, err := srv.Snapshotter.fullTracker()
		if err != nil {
			t.Fatalf("fullTracker: %v", err)
		}
		encoded, err := json.Marshal(tracker)
		if err != nil {
			t.Fatal(err)
		}
		return tracker, string(encoded)
	}
	projectRow := func(tracker TrackerSnapshot) ProjectSnapshot {
		t.Helper()
		for _, p := range tracker.Projects {
			if p.ID == project.ID {
				return p
			}
		}
		t.Fatalf("project %s missing", project.ID)
		return ProjectSnapshot{}
	}

	tracker, encoded := snapshot()
	if tracker.Instructions != nil || projectRow(tracker).Instructions != nil || strings.Contains(encoded, `"instructions"`) {
		t.Fatalf("defaults only: instructions present in %s", encoded)
	}

	if err := files.Write("worker", "", "My worker text."); err != nil {
		t.Fatal(err)
	}
	if err := files.Write("shared", project.ID, "Project shared text."); err != nil {
		t.Fatal(err)
	}
	tracker, encoded = snapshot()
	if tracker.Instructions == nil || *tracker.Instructions != (InstructionsSnapshot{Worker: true}) {
		t.Fatalf("general presence = %+v, want worker only", tracker.Instructions)
	}
	if got := projectRow(tracker).Instructions; got == nil || *got != (InstructionsSnapshot{Shared: true}) {
		t.Fatalf("project presence = %+v, want shared only", got)
	}
	if !strings.Contains(encoded, `"instructions":{"worker":true}`) || !strings.Contains(encoded, `"instructions":{"shared":true}`) {
		t.Fatalf("encoded tracker = %s", encoded)
	}

	// A blank general master file is still the user's: it replaces the default with nothing.
	if err := files.Write("master", "", ""); err != nil {
		t.Fatal(err)
	}
	if tracker, _ = snapshot(); tracker.Instructions == nil || !tracker.Instructions.Master || !tracker.Instructions.Worker || tracker.Instructions.Shared {
		t.Fatalf("general presence with a blank master file = %+v, want master and worker", tracker.Instructions)
	}
	// Resetting a slot drops its flag.
	if err := files.Reset("worker", ""); err != nil {
		t.Fatal(err)
	}
	if tracker, _ = snapshot(); tracker.Instructions == nil || tracker.Instructions.Worker {
		t.Fatalf("general presence after a reset = %+v", tracker.Instructions)
	}
}

func TestFileChangeSourceWatchesInstructions(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	source, err := NewFileChangeSource(t.Context(), testSnapshotter(state.OpenStore(root), tmux.NewClient(fakeTmuxRunner{}), nil), time.Hour)
	if err != nil {
		t.Fatal(err)
	}
	defer source.Close()
	dir := filepath.Join(root, state.InstructionsDir)
	projectDir := filepath.Join(dir, "project-0123456789abcdef")
	watched := func(path string) bool {
		source.mu.Lock()
		defer source.mu.Unlock()
		_, ok := source.watched[path]
		return ok
	}
	requireBroadTracker := func(what string, changes []Change) {
		t.Helper()
		if len(changes) != 1 || !changes[0].BroadTracker || !strings.Contains(strings.Join(changes[0].Topics, ","), topicTracker) {
			t.Fatalf("%s: changes = %+v, want one broad tracker change", what, changes)
		}
	}

	if watched(dir) {
		t.Fatal("instructions directory watched before it exists")
	}
	if err := os.MkdirAll(projectDir, 0o700); err != nil {
		t.Fatal(err)
	}
	requireBroadTracker("instructions directory created", source.handleEvent(fsnotify.Event{Name: dir, Op: fsnotify.Create}))
	if !watched(dir) || !watched(projectDir) {
		t.Fatal("instructions directory and its project folder not watched once they exist")
	}

	general := filepath.Join(dir, "master.md")
	requireBroadTracker("general file written", source.handleEvent(fsnotify.Event{Name: general, Op: fsnotify.Create}))
	requireBroadTracker("project file written", source.handleEvent(fsnotify.Event{Name: filepath.Join(projectDir, "worker.md"), Op: fsnotify.Write}))
	for _, ignored := range []string{general + ".tmp", filepath.Join(dir, ".lock"), filepath.Join(projectDir, ".lock"), filepath.Join(projectDir, "project.json")} {
		if changes := source.handleEvent(fsnotify.Event{Name: ignored, Op: fsnotify.Write}); len(changes) != 0 {
			t.Fatalf("%s: changes = %+v, want none", ignored, changes)
		}
	}

	// A project folder that appears later is watched too.
	later := filepath.Join(dir, "project-fedcba9876543210")
	if err := os.Mkdir(later, 0o700); err != nil {
		t.Fatal(err)
	}
	requireBroadTracker("project folder created", source.handleEvent(fsnotify.Event{Name: later, Op: fsnotify.Create}))
	if !watched(later) {
		t.Fatal("a project folder created later is not watched")
	}
}

func instructionsOK(t *testing.T, f instructionsFixture, method string, data map[string]any) Envelope {
	t.Helper()
	resp := f.srv.HandleRequest(t.Context(), instructionsTestRequest(t, method, data))
	if resp.OK == nil || !*resp.OK {
		t.Fatalf("%s: %s", method, resp.Error)
	}
	return resp
}

func TestInstructionsReadReturnsTextAndRev(t *testing.T) {
	f := newInstructionsFixture(t)
	files := state.NewInstructionsStore(f.store.Root())
	read := func(audience, project string) InstructionsReadResult {
		t.Helper()
		data := map[string]any{"audience": audience}
		if project != "" {
			data["project_id"] = project
		}
		got, ok := instructionsOK(t, f, "instructions.read", data).Data.(InstructionsReadResult)
		if !ok {
			t.Fatal("instructions.read did not reply with an InstructionsReadResult")
		}
		return got
	}

	// A general master slot with no file is the built-in default.
	got := read("master", "")
	if !got.Default || got.Exists || got.Rev != "" || got.Text == "" || got.Bytes != len(got.Text) || got.LimitBytes != state.InstructionsLimit {
		t.Fatalf("default master = %+v", got)
	}
	// A slot without a default and without a file is empty.
	if got := read("shared", ""); got.Default || got.Exists || got.Text != "" || got.Rev != "" || got.Bytes != 0 {
		t.Fatalf("missing general shared = %+v", got)
	}
	if got := read("shared", f.projectID); got.Default || got.Exists || got.Text != "" || got.ProjectID != f.projectID {
		t.Fatalf("missing project slot = %+v", got)
	}

	// A saved file replaces the default, and a blank one replaces it with nothing.
	if err := files.Write("worker", "", "My worker text.\n"); err != nil {
		t.Fatal(err)
	}
	got = read("worker", "")
	if got.Default || !got.Exists || got.Text != "My worker text.\n" || got.Rev != state.InstructionsRevOf([]byte("My worker text.\n")) || got.Bytes != 16 {
		t.Fatalf("custom worker = %+v", got)
	}
	if err := files.Write("master", "", ""); err != nil {
		t.Fatal(err)
	}
	if got := read("master", ""); got.Default || !got.Exists || got.Text != "" {
		t.Fatalf("blank master = %+v", got)
	}
	if err := files.Write("shared", f.projectID, "Project text."); err != nil {
		t.Fatal(err)
	}
	if got := read("shared", f.projectID); !got.Exists || got.Text != "Project text." || got.ProjectID != f.projectID {
		t.Fatalf("project shared = %+v", got)
	}

	// A damaged file is an error that says why, not an empty slot.
	if err := os.WriteFile(files.Path("shared", ""), []byte(strings.Repeat("a", state.InstructionsLimit+1)), 0o600); err != nil {
		t.Fatal(err)
	}
	resp := f.srv.HandleRequest(t.Context(), instructionsTestRequest(t, "instructions.read", map[string]any{"audience": "shared"}))
	if resp.OK == nil || *resp.OK || resp.ErrorCode != "instructions_too_large" {
		t.Fatalf("oversized file reply = %+v, want an instructions_too_large error", resp)
	}
}

func TestInstructionsWriteChecksTheBaseRev(t *testing.T) {
	f := newInstructionsFixture(t)
	files := state.NewInstructionsStore(f.store.Root())
	write := func(data map[string]any) Envelope {
		t.Helper()
		return f.srv.HandleRequest(t.Context(), instructionsTestRequest(t, "instructions.write", data))
	}

	// Create at base_rev "" for a slot with no file.
	resp := write(map[string]any{"audience": "shared", "project_id": f.projectID, "text": "First.", "base_rev": ""})
	created, ok := resp.Data.(InstructionsWriteResult)
	if resp.OK == nil || !*resp.OK || !ok || created.Rev != state.InstructionsRevOf([]byte("First.")) || created.ProjectID != f.projectID || created.Audience != "shared" {
		t.Fatalf("create reply = %+v", resp)
	}
	if text, _, _ := files.Read("shared", f.projectID); text != "First." {
		t.Fatalf("file after create = %q", text)
	}

	// Another writer (an agent through the CLI, or the editor window) changes the file.
	if err := files.Write("shared", f.projectID, "Changed elsewhere."); err != nil {
		t.Fatal(err)
	}
	resp = write(map[string]any{"audience": "shared", "project_id": f.projectID, "text": "Mine.", "base_rev": created.Rev})
	if resp.OK == nil || *resp.OK || resp.ErrorCode != "instructions_conflict" || !strings.Contains(resp.Error, "changed since") {
		t.Fatalf("stale write reply = %+v, want an instructions_conflict error", resp)
	}
	if text, _, _ := files.Read("shared", f.projectID); text != "Changed elsewhere." {
		t.Fatalf("a refused write changed the file to %q", text)
	}

	// Reading the new rev and writing at it replaces the file; this is the overwrite path.
	current := instructionsOK(t, f, "instructions.read", map[string]any{"audience": "shared", "project_id": f.projectID}).Data.(InstructionsReadResult)
	resp = write(map[string]any{"audience": "shared", "project_id": f.projectID, "text": "Mine.", "base_rev": current.Rev})
	if replaced, ok := resp.Data.(InstructionsWriteResult); resp.OK == nil || !*resp.OK || !ok || replaced.Rev != state.InstructionsRevOf([]byte("Mine.")) {
		t.Fatalf("replace reply = %+v", resp)
	}

	// General master: the first save creates the user's copy from base_rev "".
	resp = write(map[string]any{"audience": "master", "text": "My master.", "base_rev": ""})
	if resp.OK == nil || !*resp.OK || !files.Exists("master", "") {
		t.Fatalf("general master save = %+v", resp)
	}
}

func TestInstructionsWriteRefusesBadInput(t *testing.T) {
	f := newInstructionsFixture(t)
	tests := []struct {
		name     string
		data     map[string]any
		wantErr  string
		wantCode string
	}{
		{name: "unknown audience", data: map[string]any{"audience": "reviewer", "text": "x", "base_rev": ""}, wantErr: "audience must be shared, master or worker"},
		{name: "unknown project", data: map[string]any{"audience": "shared", "project_id": "/example/other/.git", "text": "x", "base_rev": ""}, wantErr: `project "/example/other/.git" not found`},
		{name: "no text", data: map[string]any{"audience": "shared", "base_rev": ""}, wantErr: "text is required"},
		{name: "no base_rev", data: map[string]any{"audience": "shared", "text": "x"}, wantErr: "base_rev is required"},
		{name: "too large", data: map[string]any{"audience": "shared", "text": strings.Repeat("a", state.InstructionsLimit+1), "base_rev": ""}, wantErr: "too large", wantCode: "instructions_too_large"},
		{name: "control character", data: map[string]any{"audience": "shared", "text": "bad\u0000text", "base_rev": ""}, wantErr: "control character", wantCode: "instructions_invalid"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			resp := f.srv.HandleRequest(t.Context(), instructionsTestRequest(t, "instructions.write", tt.data))
			if resp.OK == nil || *resp.OK {
				t.Fatalf("write accepted %v", tt.data)
			}
			if !strings.Contains(resp.Error, tt.wantErr) || resp.ErrorCode != tt.wantCode {
				t.Fatalf("error = %q (%q), want %q (%q)", resp.Error, resp.ErrorCode, tt.wantErr, tt.wantCode)
			}
		})
	}
	if state.NewInstructionsStore(f.store.Root()).Exists("shared", "") {
		t.Fatal("a refused write created the file")
	}
}

func TestTrackerReportsInstructionsRevs(t *testing.T) {
	env := seedServeFixture(t)
	srv := &Server{Snapshotter: testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now })}
	project := addProjectFolder(t, srv, t.TempDir(), "app", "")
	files := state.NewInstructionsStore(env.store.Root())
	tracker := func() (TrackerSnapshot, string) {
		t.Helper()
		snap, err := srv.Snapshotter.fullTracker()
		if err != nil {
			t.Fatal(err)
		}
		encoded, _ := json.Marshal(snap)
		return snap, string(encoded)
	}
	projectRevs := func(snap TrackerSnapshot) *InstructionsRevsSnapshot {
		for _, p := range snap.Projects {
			if p.ID == project.ID {
				return p.InstructionsRevs
			}
		}
		t.Fatalf("project %s missing", project.ID)
		return nil
	}

	snap, encoded := tracker()
	if snap.InstructionsRevs != nil || projectRevs(snap) != nil || strings.Contains(encoded, "instructions_revs") {
		t.Fatalf("no files: revs present in %s", encoded)
	}

	if err := files.Write("worker", "", "Worker v1."); err != nil {
		t.Fatal(err)
	}
	if err := files.Write("shared", project.ID, "Project v1."); err != nil {
		t.Fatal(err)
	}
	snap, encoded = tracker()
	want := InstructionsRevsSnapshot{Worker: state.InstructionsRevOf([]byte("Worker v1."))}
	if snap.InstructionsRevs == nil || *snap.InstructionsRevs != want {
		t.Fatalf("general revs = %+v, want %+v", snap.InstructionsRevs, want)
	}
	wantProject := InstructionsRevsSnapshot{Shared: state.InstructionsRevOf([]byte("Project v1."))}
	if got := projectRevs(snap); got == nil || *got != wantProject {
		t.Fatalf("project revs = %+v, want %+v", got, wantProject)
	}
	if !strings.Contains(encoded, `"instructions_revs":{"worker":"`+want.Worker+`"}`) {
		t.Fatalf("encoded tracker = %s", encoded)
	}

	// An edit of the text moves the rev while the presence object stays the same.
	if err := files.Write("worker", "", "Worker v2."); err != nil {
		t.Fatal(err)
	}
	next, _ := tracker()
	if next.InstructionsRevs == nil || next.InstructionsRevs.Worker == want.Worker || *next.Instructions != *snap.Instructions {
		t.Fatalf("after an edit: revs %+v, presence %+v", next.InstructionsRevs, next.Instructions)
	}
	if err := files.Reset("worker", ""); err != nil {
		t.Fatal(err)
	}
	if next, _ = tracker(); next.InstructionsRevs != nil {
		t.Fatalf("after a reset: revs %+v, want none", next.InstructionsRevs)
	}
}
