package session

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
)

const (
	// Each role's prompt text, to tell the master and worker launches apart.
	projectMemoryMasterMarker = "You can work directly or coordinate Questmaster workers"
	projectMemoryWorkerMarker = "Work only the assigned worker task in this session"
	projectMemoryBlockOpen    = "<project-memory>"
)

// addMemoryFolderProject adds folder as a project, then writes note to it.
// It returns the project ID the note is stored under.
func addMemoryFolderProject(t *testing.T, root, folder, note string) string {
	t.Helper()
	projectID, resolved, err := state.ProjectIDForFolder(folder)
	if err != nil {
		t.Fatalf("ProjectIDForFolder(%s): %v", folder, err)
	}
	if err := state.NewProjectStore(root).Update(func(reg *state.ProjectRegistry) error {
		reg.SetPath(projectID, resolved)
		return nil
	}); err != nil {
		t.Fatalf("add project folder: %v", err)
	}
	if err := state.NewProjectMemoryStore(root).Write(projectID, note); err != nil {
		t.Fatalf("write project memory: %v", err)
	}
	return projectID
}

func TestStartMasterLaunchCarriesProjectMemory(t *testing.T) {
	t.Parallel()

	const note = "Prefer table-driven tests."
	tests := []struct {
		name      string
		addFolder bool
		note      string
		wantBlock bool
	}{
		{name: "added folder with a note", addFolder: true, note: note, wantBlock: true},
		{name: "added folder without a note", addFolder: true},
		{name: "added folder with a blank note", addFolder: true, note: " \n\t"},
		{name: "folder outside any project"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			svc, runner := setupService(t)
			cwd := t.TempDir()
			if tt.addFolder {
				addMemoryFolderProject(t, svc.Store.Root(), cwd, tt.note)
			}
			if _, err := svc.Start(t.Context(), StartOpts{Cwd: cwd}); err != nil {
				t.Fatalf("Start(): %v", err)
			}
			launch := findLaunchArgContaining(runner, "exec '/bin/sh'")
			if got := strings.Contains(launch, projectMemoryBlockOpen); got != tt.wantBlock {
				t.Fatalf("master launch carries project memory = %t, want %t: %q", got, tt.wantBlock, launch)
			}
			if tt.wantBlock && !strings.Contains(launch, projectMemoryBlockOpen+"\n"+note+"\n</project-memory>") {
				t.Fatalf("master launch missing the framed note: %q", launch)
			}
		})
	}
}

func TestStartWorkerLaunchUsesItsOwnProjectMemory(t *testing.T) {
	t.Parallel()

	svc, runner := setupService(t)
	masterCwd, workerCwd := t.TempDir(), t.TempDir()
	addMemoryFolderProject(t, svc.Store.Root(), masterCwd, "Master project: keep the API stable.")
	addMemoryFolderProject(t, svc.Store.Root(), workerCwd, "Worker project: use the scratch folder.")

	master, err := svc.Start(t.Context(), StartOpts{Cwd: masterCwd})
	if err != nil {
		t.Fatalf("Start master: %v", err)
	}
	svc.Now = uniqueSessionClock()
	if _, err := svc.Start(t.Context(), StartOpts{Cwd: workerCwd, MasterID: master.SessionID, Title: "worker"}); err != nil {
		t.Fatalf("Start worker: %v", err)
	}

	masterLaunch := findLaunchArgContaining(runner, projectMemoryMasterMarker)
	if !strings.Contains(masterLaunch, "Master project: keep the API stable.") || strings.Contains(masterLaunch, "Worker project") {
		t.Fatalf("master launch should carry only its own project's note: %q", masterLaunch)
	}
	workerLaunch := findLaunchArgContaining(runner, projectMemoryWorkerMarker)
	if !strings.Contains(workerLaunch, "Worker project: use the scratch folder.") || strings.Contains(workerLaunch, "Master project") {
		t.Fatalf("worker launch should carry only its own project's note: %q", workerLaunch)
	}
}

func TestStartShellSessionGetsNoProjectMemory(t *testing.T) {
	t.Parallel()

	svc, runner := setupService(t)
	cwd := t.TempDir()
	addMemoryFolderProject(t, svc.Store.Root(), cwd, "Shell project note.")
	if _, err := svc.Start(t.Context(), StartOpts{Cwd: cwd, Shell: true}); err != nil {
		t.Fatalf("Start shell: %v", err)
	}
	for _, call := range runner.calls {
		for _, arg := range call.args {
			if strings.Contains(arg, projectMemoryBlockOpen) || strings.Contains(arg, "Shell project note.") {
				t.Fatalf("shell launch carries project memory: %q", arg)
			}
		}
	}
}

func TestStartWithUnreadableProjectMemoryStillLaunches(t *testing.T) {
	t.Parallel()

	svc, runner := setupService(t)
	cwd := t.TempDir()
	projectID := addMemoryFolderProject(t, svc.Store.Root(), cwd, "Short note.")
	noteFile := filepath.Join(state.NewProjectMemoryStore(svc.Store.Root()).Dir(projectID), state.ProjectMemoryNoteFile)
	if err := os.WriteFile(noteFile, []byte(strings.Repeat("a", state.ProjectMemoryNoteLimit+1)), 0o600); err != nil {
		t.Fatalf("grow note past the limit: %v", err)
	}
	if got := svc.projectMemoryNote(cwd); got != "" {
		t.Fatalf("projectMemoryNote() = %d bytes, want none for an unreadable note", len(got))
	}

	if _, err := svc.Start(t.Context(), StartOpts{Cwd: cwd}); err != nil {
		t.Fatalf("Start with an unreadable project note: %v", err)
	}
	launch := findLaunchArgContaining(runner, "exec '/bin/sh'")
	if launch == "" || strings.Contains(launch, projectMemoryBlockOpen) {
		t.Fatalf("launch = %q, want a launch without a project memory block", launch)
	}
}

func TestContinueLaunchCarriesCurrentProjectMemory(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name    string
		current string
		want    string
	}{
		{name: "the note written last is the one launched", current: "Current project note.", want: "Current project note."},
		{name: "a cleared note adds nothing", current: "  "},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			svc, runner := setupService(t)
			cwd := t.TempDir()
			projectID := addMemoryFolderProject(t, svc.Store.Root(), cwd, "Stale project note.")
			if err := state.NewProjectMemoryStore(svc.Store.Root()).Write(projectID, tt.current); err != nil {
				t.Fatalf("update project memory: %v", err)
			}
			sessionID := "qm-memory-continue-" + strings.ReplaceAll(tt.name, " ", "-")
			if err := svc.Store.Create(state.Manifest{TmuxServer: "questmaster",
				SessionID:   sessionID,
				Cwd:         cwd,
				SessionType: "master",
				Agents:      []state.AgentManifest{{Name: "claude", Role: "agent", CLI: "/bin/sh", Window: 0, ResumeID: "memory-continue-resume"}},
			}); err != nil {
				t.Fatalf("create manifest: %v", err)
			}
			t.Cleanup(func() { _ = os.RemoveAll(state.NewRuntimeDir(svc.Store.Root(), sessionID)) })

			if _, err := svc.Continue(t.Context(), sessionID); err != nil {
				t.Fatalf("Continue: %v", err)
			}
			launch := findLaunchArgContaining(runner, "exec '/bin/sh'")
			if strings.Contains(launch, "Stale project note.") {
				t.Fatalf("continued launch kept the stale note: %q", launch)
			}
			if tt.want == "" {
				if strings.Contains(launch, projectMemoryBlockOpen) {
					t.Fatalf("continued launch carries a cleared note: %q", launch)
				}
				return
			}
			if !strings.Contains(launch, projectMemoryBlockOpen+"\n"+tt.want+"\n</project-memory>") {
				t.Fatalf("continued launch missing the current note: %q", launch)
			}
		})
	}
}
