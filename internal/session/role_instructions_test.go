//go:build linux || darwin

package session

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/state"
)

const (
	// Text that tells the launches apart: the framing, each role's mechanics.
	instructionsFramingLead = "local guidance for this"
	masterMarker            = "You can work directly or coordinate Questmaster workers"
	workerMarker            = "Work only the assigned worker task in this session"
)

// addSharedInstructionsProject adds folder as a project, then writes text to its
// shared instructions when there is some. It returns the project ID.
func addSharedInstructionsProject(t *testing.T, root, folder, text string) string {
	t.Helper()
	projectID := addInstructionsProject(t, root, folder)
	if text != "" {
		if err := state.NewInstructionsStore(root).Write("shared", projectID, text); err != nil {
			t.Fatalf("write shared instructions: %v", err)
		}
	}
	return projectID
}

// addInstructionsProject adds folder as a project and returns its ID.
func addInstructionsProject(t *testing.T, root, folder string) string {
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
	return projectID
}

func TestInstructionsForResolvesDefaultOverrideAndProject(t *testing.T) {
	t.Parallel()

	svc, _ := setupService(t)
	root := svc.Store.Root()
	cwd := t.TempDir()
	projectID := addInstructionsProject(t, root, cwd)
	store := state.NewInstructionsStore(root)

	got := svc.instructionsFor(agent.RoleMaster, cwd)
	want := agent.RoleInstructions{On: true, GeneralRole: agent.DefaultInstructions("master")}
	if got != want {
		t.Fatalf("default master instructions = %+v, want %+v", got, want)
	}
	if got := svc.instructionsFor(agent.RoleWorker, cwd); got.GeneralRole != agent.DefaultInstructions("worker") {
		t.Fatalf("default worker instructions = %q", got.GeneralRole)
	}

	for _, w := range []struct{ audience, project, text string }{
		{"shared", "", "General shared."},
		{"master", "", "General master."},
		{"worker", "", "General worker."},
		{"shared", projectID, "Project shared."},
		{"master", projectID, "Project master."},
		{"worker", projectID, "Project worker."},
	} {
		if err := store.Write(w.audience, w.project, w.text); err != nil {
			t.Fatal(err)
		}
	}
	// A launch gets its own role's slots only, a saved general file replacing the default.
	if got, want := svc.instructionsFor(agent.RoleMaster, cwd), (agent.RoleInstructions{On: true, GeneralShared: "General shared.", GeneralRole: "General master.", ProjectShared: "Project shared.", ProjectRole: "Project master."}); got != want {
		t.Fatalf("master instructions = %+v, want %+v", got, want)
	}
	if got, want := svc.instructionsFor(agent.RoleWorker, cwd), (agent.RoleInstructions{On: true, GeneralShared: "General shared.", GeneralRole: "General worker.", ProjectShared: "Project shared.", ProjectRole: "Project worker."}); got != want {
		t.Fatalf("worker instructions = %+v, want %+v", got, want)
	}
	// A folder outside any project gets the general slots and no project slots.
	if got, want := svc.instructionsFor(agent.RoleMaster, t.TempDir()), (agent.RoleInstructions{On: true, GeneralShared: "General shared.", GeneralRole: "General master."}); got != want {
		t.Fatalf("instructions outside a project = %+v, want %+v", got, want)
	}

	// Reset empties every slot but the general role slots, which return to their defaults.
	for _, audience := range state.InstructionAudiences() {
		if err := store.Reset(audience, ""); err != nil {
			t.Fatal(err)
		}
		if err := store.Reset(audience, projectID); err != nil {
			t.Fatal(err)
		}
	}
	if got := svc.instructionsFor(agent.RoleMaster, cwd); got != want {
		t.Fatalf("reset master instructions = %+v, want %+v", got, want)
	}
}

// A blank saved general role file is the user's choice of no instructions there, not
// a missing file.
func TestInstructionsForBlankGeneralRoleFileReplacesDefault(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)
	if err := state.NewInstructionsStore(svc.Store.Root()).Write("worker", "", "\n"); err != nil {
		t.Fatal(err)
	}
	if got := svc.instructionsFor(agent.RoleWorker, t.TempDir()); strings.TrimSpace(got.GeneralRole) != "" {
		t.Fatalf("blank general worker file gave %q, want no general worker instructions", got.GeneralRole)
	}
}

func TestInstructionsForUnreadableFilesFallBack(t *testing.T) {
	t.Parallel()
	svc, _ := setupService(t)
	root := svc.Store.Root()
	cwd := t.TempDir()
	projectID := addInstructionsProject(t, root, cwd)
	store := state.NewInstructionsStore(root)
	for _, file := range []struct{ audience, project string }{{"master", ""}, {"shared", ""}, {"master", projectID}, {"shared", projectID}} {
		path := store.Path(file.audience, file.project)
		if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(strings.Repeat("a", state.InstructionsLimit+1)), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	got := svc.instructionsFor(agent.RoleMaster, cwd)
	if want := (agent.RoleInstructions{On: true, GeneralRole: agent.DefaultInstructions("master")}); got != want {
		t.Fatalf("unreadable files gave %+v, want the default and nothing else", got)
	}
}

func TestStartLaunchCarriesInstructions(t *testing.T) {
	t.Parallel()

	svc, runner := setupService(t)
	masterCwd, workerCwd := t.TempDir(), t.TempDir()
	masterProject := addInstructionsProject(t, svc.Store.Root(), masterCwd)
	addInstructionsProject(t, svc.Store.Root(), workerCwd)
	store := state.NewInstructionsStore(svc.Store.Root())
	for _, w := range []struct{ audience, project, text string }{
		{"shared", masterProject, "Master project shared rule."},
		{"master", masterProject, "Master project master rule."},
		{"worker", masterProject, "Worker rule in the master's project."},
		{"worker", "", "Edited general worker rule."},
	} {
		if err := store.Write(w.audience, w.project, w.text); err != nil {
			t.Fatal(err)
		}
	}

	master, err := svc.Start(t.Context(), StartOpts{Cwd: masterCwd})
	if err != nil {
		t.Fatalf("Start master: %v", err)
	}
	svc.Now = uniqueSessionClock()
	if _, err := svc.Start(t.Context(), StartOpts{Cwd: workerCwd, MasterID: master.SessionID, Title: "worker"}); err != nil {
		t.Fatalf("Start worker: %v", err)
	}

	masterLaunch := findLaunchArgContaining(runner, masterMarker)
	for _, want := range []string{instructionsFramingLead, "<general-master-instructions>", "consider giving the coding assignment", "<project-shared-instructions>\nMaster project shared rule.\n", "<project-master-instructions>\nMaster project master rule.\n"} {
		if !strings.Contains(masterLaunch, want) {
			t.Errorf("master launch missing %q: %q", want, masterLaunch)
		}
	}
	for _, unwanted := range []string{"Edited general worker rule.", "Worker rule in the master", "<general-shared-instructions>"} {
		if strings.Contains(masterLaunch, unwanted) {
			t.Errorf("master launch carries %q: %q", unwanted, masterLaunch)
		}
	}

	workerLaunch := findLaunchArgContaining(runner, workerMarker)
	if !strings.Contains(workerLaunch, "<general-worker-instructions>\nEdited general worker rule.\n") || strings.Contains(workerLaunch, "Leave non-trivial decisions to the master") {
		t.Errorf("worker launch should carry the edited general text instead of the default: %q", workerLaunch)
	}
	if strings.Contains(workerLaunch, "<project-") || strings.Contains(workerLaunch, "Master project") {
		t.Errorf("worker launch carries project instructions it has none of: %q", workerLaunch)
	}
}

// The slots are the only switch: emptying every one still leaves the guide.
func TestStartLaunchWithEmptySlotsKeepsTheGuide(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)
	cwd := t.TempDir()
	addInstructionsProject(t, svc.Store.Root(), cwd)
	if err := state.NewInstructionsStore(svc.Store.Root()).Write("master", "", " "); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.Start(t.Context(), StartOpts{Cwd: cwd}); err != nil {
		t.Fatalf("Start: %v", err)
	}
	launch := findLaunchArgContaining(runner, "exec '/bin/sh'")
	if !strings.Contains(launch, instructionsFramingLead) || strings.Contains(launch, "-instructions>") {
		t.Fatalf("launch = %q, want the framing and no slot", launch)
	}
}

func TestStartShellSessionGetsNoInstructions(t *testing.T) {
	t.Parallel()
	svc, runner := setupService(t)
	cwd := t.TempDir()
	projectID := addInstructionsProject(t, svc.Store.Root(), cwd)
	if err := state.NewInstructionsStore(svc.Store.Root()).Write("shared", projectID, "Shell must not see this."); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.Start(t.Context(), StartOpts{Cwd: cwd, Shell: true}); err != nil {
		t.Fatalf("Start shell: %v", err)
	}
	for _, call := range runner.calls {
		for _, arg := range call.args {
			if strings.Contains(arg, instructionsFramingLead) || strings.Contains(arg, "Shell must not see this.") {
				t.Fatalf("shell launch carries instructions: %q", arg)
			}
		}
	}
}

func TestContinueLaunchCarriesCurrentInstructions(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name        string
		sessionType string
		stale       string
		current     string
	}{
		{name: "master", sessionType: "master", stale: "Stale master text.", current: "Current master text."},
		{name: "worker", sessionType: "worker", stale: "Stale worker text.", current: "Current worker text."},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			svc, runner := setupService(t)
			cwd := t.TempDir()
			projectID := addInstructionsProject(t, svc.Store.Root(), cwd)
			store := state.NewInstructionsStore(svc.Store.Root())
			if err := store.Write("shared", projectID, tt.stale); err != nil {
				t.Fatal(err)
			}
			if err := store.Write("shared", projectID, tt.current); err != nil {
				t.Fatal(err)
			}
			sessionID := "qm-instructions-continue-" + tt.name
			manifest := state.Manifest{TmuxServer: "questmaster",
				SessionID:   sessionID,
				Cwd:         cwd,
				SessionType: tt.sessionType,
				Agents:      []state.AgentManifest{{Name: "claude", Role: "agent", CLI: "/bin/sh", Window: 0, ResumeID: "instructions-continue-resume"}},
			}
			if tt.sessionType == "worker" {
				manifest.SetExtra("parent_session", "qm-instructions-master")
			}
			if err := svc.Store.Create(manifest); err != nil {
				t.Fatalf("create manifest: %v", err)
			}
			t.Cleanup(func() { _ = os.RemoveAll(state.NewRuntimeDir(svc.Store.Root(), sessionID)) })
			if _, err := svc.Continue(t.Context(), sessionID); err != nil {
				t.Fatalf("Continue: %v", err)
			}
			launch := findLaunchArgContaining(runner, "exec '/bin/sh'")
			if strings.Contains(launch, tt.stale) {
				t.Fatalf("continued launch kept the stale text: %q", launch)
			}
			if !strings.Contains(launch, "<project-shared-instructions>\n"+tt.current+"\n") || !strings.Contains(launch, "<general-"+tt.name+"-instructions>") {
				t.Fatalf("continued launch missing the current instructions: %q", launch)
			}
			// A worker's own default carries the worker policy, a master's the master's.
			def := "consider giving the coding assignment"
			if tt.sessionType == "worker" {
				def = "Leave non-trivial decisions to the master"
			}
			if !strings.Contains(launch, def) {
				t.Fatalf("continued %s launch lacks its default general instructions: %q", tt.name, launch)
			}
		})
	}
}
