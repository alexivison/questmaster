package session

import (
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/state"
)

// A worker spawned with Chrome records it and launches with --chrome as a
// session flag (after the launcher's "--", so the TUI it jumps to shares it);
// without the option no --chrome appears anywhere.
func TestSpawnChromeReachesLaunchAndManifest(t *testing.T) {
	for _, tc := range []struct {
		name   string
		chrome bool
	}{
		{"with chrome", true},
		{"default", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			svc, runner := setupService(t)
			setTestStateRoot(t, t.TempDir())
			svc.Now = uniqueSessionClock()
			createTestManifest(t, svc.Store, "qm-master", "master", t.TempDir(), "master")

			result, err := svc.Spawn(t.Context(), "qm-master", SpawnOpts{Title: "browser", Prompt: "check the page", Chrome: tc.chrome})
			if err != nil {
				t.Fatalf("Spawn: %v", err)
			}
			if got := agentOf(t, svc.Store, result.SessionID).Chrome; got != tc.chrome {
				t.Errorf("manifest chrome = %v, want %v", got, tc.chrome)
			}
			launch := launchContaining(runner.calls, "check the page")
			if has := strings.Contains(launch, "--chrome"); has != tc.chrome {
				t.Fatalf("launch has --chrome = %v, want %v: %q", has, tc.chrome, launch)
			}
			if tc.chrome {
				before, after, _ := strings.Cut(launch, " -- ")
				if strings.Contains(before, "--chrome") || !strings.Contains(after, "--chrome") {
					t.Errorf("--chrome should be a session flag after the launcher's --: %q", launch)
				}
			}
		})
	}
}

// Chrome is refused for a harness without it, by name, before any tmux work and
// without leaving a session behind.
func TestSpawnChromeRefusedForAgentsWithoutIt(t *testing.T) {
	for _, name := range agent.Names() {
		if agent.SpecOf(name).Chrome {
			continue
		}
		t.Run(name, func(t *testing.T) {
			svc, runner := setupService(t)
			setTestStateRoot(t, t.TempDir())
			svc.Now = uniqueSessionClock()
			createTestManifest(t, svc.Store, "qm-master", "master", t.TempDir(), "master")
			master, err := svc.Store.Read("qm-master")
			if err != nil {
				t.Fatal(err)
			}
			registry, err := WorkerSpawnRegistryWithBase(master, svc.Registry, &agent.ConfigOverrides{Agent: name})
			if err != nil {
				t.Fatalf("registry: %v", err)
			}
			_, err = svc.Spawn(t.Context(), "qm-master", SpawnOpts{Title: "w", Registry: registry, Chrome: true})
			if err == nil || !strings.Contains(err.Error(), "--chrome") || !strings.Contains(err.Error(), agent.SpecOf(name).DisplayName) {
				t.Fatalf("Spawn --chrome with %s = %v, want an error naming the flag and the agent", name, err)
			}
			if len(runner.calls) != 0 {
				t.Errorf("tmux was called before the refusal: %v", runner.calls)
			}
		})
	}
}

// Continue, which a resume and the switch between headless and the TUI also
// build from the manifest, keeps --chrome in every mode and adds none otherwise.
func TestContinueKeepsChrome(t *testing.T) {
	for _, tc := range []struct {
		name     string
		mode     string
		chrome   bool
		headless bool
	}{
		{"headless with chrome", state.ModeHeadless, true, true},
		{"tui with chrome", state.ModeTUI, true, false},
		{"headless default", state.ModeHeadless, false, true},
		{"tui default", state.ModeTUI, false, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			svc, runner := setupService(t)
			sessionID := "qm-continue-chrome"
			m := state.Manifest{
				TmuxServer: "questmaster", SessionID: sessionID, Cwd: t.TempDir(),
				Agents: []state.AgentManifest{{
					Name: "claude", Role: "agent", CLI: "/bin/sh", Window: 0, ResumeID: "conversation-1",
					Mode: tc.mode, Chrome: tc.chrome,
				}},
			}
			m.SetExtra("parent_session", "qm-master")
			if err := svc.Store.Create(m); err != nil {
				t.Fatal(err)
			}
			if _, err := svc.Continue(t.Context(), sessionID); err != nil {
				t.Fatalf("Continue: %v", err)
			}
			marker := "exec '/bin/sh'"
			if tc.headless {
				marker = " agent claude --binary '/bin/sh'"
			}
			launch := findLaunchArgContaining(runner, marker)
			if launch == "" {
				t.Fatalf("no relaunch containing %q; calls=%v", marker, runner.calls)
			}
			if has := strings.Contains(launch, "--chrome"); has != tc.chrome {
				t.Errorf("relaunch has --chrome = %v, want %v: %q", has, tc.chrome, launch)
			}
			if got := agentOf(t, svc.Store, sessionID).Chrome; got != tc.chrome {
				t.Errorf("manifest chrome after Continue = %v, want %v", got, tc.chrome)
			}
		})
	}
}
