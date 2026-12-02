//go:build linux || darwin

package session

import (
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxconfig"
)

// A headless worker's launch is built by the same code as a TUI worker's, so the
// project note and the prompt the harness gets must be the same. These tests run
// every way a worker is launched (spawn, Continue of a stopped worker, restart of
// an exited agent, handoff and the jump to the TUI), for each harness that runs
// headless, and read the system prompt out of the command tmux is given.

// headlessMemoryNote carries characters a launch command must quote.
const headlessMemoryNote = "Use 'make check' before \"done\"; keep $HOME out of logs.\nSecond line."

// headlessMemoryHarness is one harness that runs workers headless.
type headlessMemoryHarness struct {
	name string
	// launcherMarker is in a command that runs the agent under a launcher;
	// tuiMarker is in one that runs it as a TUI.
	launcherMarker func() string
	tuiMarker      func(cmd string) bool
}

func headlessMemoryHarnesses() []headlessMemoryHarness {
	return []headlessMemoryHarness{
		{
			name:           "claude",
			launcherMarker: func() string { return " agent claude --binary '/bin/sh'" },
			tuiMarker:      func(cmd string) bool { return strings.Contains(cmd, "exec '/bin/sh'") },
		},
		{
			name:           "pi",
			launcherMarker: func() string { return " agent pi --binary '/bin/sh'" },
			tuiMarker:      func(cmd string) bool { return strings.Contains(cmd, "exec '/bin/sh'") },
		},
		{
			// Codex's TUI also runs under the launcher; only --headless tells them apart.
			name:           "codex",
			launcherMarker: func() string { return " agent codex --binary '/bin/sh' --headless" },
			tuiMarker: func(cmd string) bool {
				return strings.Contains(cmd, " agent codex --binary '/bin/sh'") && !strings.Contains(cmd, " --headless")
			},
		},
	}
}

// headlessMemoryService is setupService with the harness as the worker's agent.
func headlessMemoryService(t *testing.T, harness string) (*Service, *mockRunner) {
	t.Helper()
	store, err := state.NewStore(shortTempDir(t))
	if err != nil {
		t.Fatal(err)
	}
	runner := newMockRunner()
	runner.ownerMarker = tmuxconfig.RootMarker(store.Root(), "questmaster")
	svc := NewService(store, tmux.NewClient(runner), "/fake/repo")
	registry, err := agent.NewRegistry(&agent.Config{
		Agents: map[string]agent.AgentConfig{
			"claude": {CLI: "/bin/sh"}, "codex": {CLI: "/bin/sh"}, "pi": {CLI: "/bin/sh"},
		},
		Roles: agent.RolesConfig{Agent: &agent.RoleConfig{Agent: harness, Window: -1}},
	})
	if err != nil {
		t.Fatalf("NewRegistry: %v", err)
	}
	svc.Registry = registry
	svc.CLIResolver = func(string) (string, error) { return "echo questmaster", nil }
	return svc, runner
}

// shellWords splits a command the way a POSIX shell would for the quoting
// config.ShellQuote produces: single and double quotes, backslash escapes, no
// expansion. Unquoted separators such as ";" stay in the word they touch.
func shellWords(t *testing.T, cmd string) []string {
	t.Helper()
	var words []string
	var word strings.Builder
	inWord := false
	flush := func() {
		if inWord {
			words = append(words, word.String())
			word.Reset()
			inWord = false
		}
	}
	for i := 0; i < len(cmd); i++ {
		switch c := cmd[i]; c {
		case ' ', '\t', '\n':
			flush()
		case '\\':
			i++
			if i < len(cmd) {
				word.WriteByte(cmd[i])
			}
			inWord = true
		case '\'', '"':
			end := strings.IndexByte(cmd[i+1:], c)
			if end < 0 {
				t.Fatalf("unterminated %c quote in %q", c, cmd)
			}
			word.WriteString(cmd[i+1 : i+1+end])
			i += end + 1
			inWord = true
		default:
			word.WriteByte(c)
			inWord = true
		}
	}
	flush()
	return words
}

// launchSystemPrompts returns the system prompt text a launch command hands the
// harness, after shell quoting: every --append-system-prompt value for Claude
// and Pi, the developer_instructions override for Codex.
func launchSystemPrompts(t *testing.T, harness, cmd string) []string {
	t.Helper()
	words := shellWords(t, cmd)
	var prompts []string
	for i := 0; i+1 < len(words); i++ {
		switch {
		case harness != "codex" && words[i] == "--append-system-prompt":
			prompts = append(prompts, words[i+1])
		case harness == "codex" && words[i] == "--config" && strings.HasPrefix(words[i+1], "developer_instructions="):
			text, err := strconv.Unquote(strings.TrimPrefix(words[i+1], "developer_instructions="))
			if err != nil {
				t.Fatalf("developer_instructions is not a quoted string: %v", err)
			}
			prompts = append(prompts, text)
		}
	}
	return prompts
}

// lastCommandWith returns the last tmux argument that satisfies match.
func lastCommandWith(runner *mockRunner, match func(string) bool) string {
	for i := len(runner.calls) - 1; i >= 0; i-- {
		args := runner.calls[i].args
		for j := len(args) - 1; j >= 0; j-- {
			if match(args[j]) {
				return args[j]
			}
		}
	}
	return ""
}

// requireWorkerPrompt checks a worker launch's system prompt: the worker's own
// text, no class voice, and the memory guide exactly when memory is on, then the
// project note when note is not empty, all after the worker's text and before
// the parent brief. With memory off the prompt has neither.
func requireWorkerPrompt(t *testing.T, harness, cmd string, memoryOn bool, note, absent string) {
	t.Helper()
	prompts := launchSystemPrompts(t, harness, cmd)
	if len(prompts) != 1 {
		t.Fatalf("launch has %d system prompts, want 1: %s", len(prompts), cmd)
	}
	prompt := prompts[0]
	worker := strings.Index(prompt, projectMemoryWorkerMarker)
	if worker < 0 {
		t.Fatalf("prompt lacks the worker text: %q", prompt)
	}
	if strings.Contains(prompt, "You can work directly or coordinate Questmaster workers") {
		t.Fatalf("a worker carries the master prompt: %q", prompt)
	}
	for _, class := range []string{"wizard", "bard", "paladin"} {
		if voice := agent.ClassVoice(class); strings.Contains(prompt, voice) {
			t.Fatalf("a worker carries the %s class voice", class)
		}
	}
	if absent != "" && strings.Contains(prompt, absent) {
		t.Fatalf("prompt still carries %q: %q", absent, prompt)
	}
	guide := strings.Index(prompt, projectMemoryGuideLead)
	if !memoryOn {
		if guide >= 0 || strings.Contains(prompt, projectMemoryBlockOpen) {
			t.Fatalf("prompt carries project memory while memory is off: %q", prompt)
		}
		return
	}
	if guide < worker || strings.Count(prompt, projectMemoryGuideLead) != 1 {
		t.Fatalf("prompt lacks exactly one memory guide after the worker text (at %d, worker at %d): %q", guide, worker, prompt)
	}
	end := guide
	if note == "" {
		if strings.Contains(prompt, projectMemoryBlockOpen) {
			t.Fatalf("prompt carries a project note it should not: %q", prompt)
		}
	} else {
		block := projectMemoryBlockOpen + "\n" + note + "\n</project-memory>"
		at := strings.Index(prompt, block)
		if at < guide || strings.Count(prompt, projectMemoryBlockOpen) != 1 {
			t.Fatalf("prompt lacks exactly one project note after the guide (at %d, guide at %d): %q", at, guide, prompt)
		}
		end = at
	}
	if brief := strings.Index(prompt, "Your parent master session ID is"); brief >= 0 && brief < end {
		t.Fatalf("the parent brief (at %d) must come after the memory text (at %d): %q", brief, end, prompt)
	}
}

// memoryWorker starts a master and a headless worker in a project folder and
// returns the worker's ID and the folder. Tests that call it set environment
// variables and so are not parallel.
func memoryWorker(t *testing.T, svc *Service, note string) (id, cwd string) {
	t.Helper()
	setTestStateRoot(t, t.TempDir())
	svc.Now = uniqueSessionClock()
	createTestManifest(t, svc.Store, "qm-master", "master", t.TempDir(), "master")
	cwd = t.TempDir()
	if note != "" {
		addMemoryFolderProject(t, svc.Store.Root(), cwd, note)
	}
	result, err := svc.Start(t.Context(), StartOpts{Cwd: cwd, MasterID: "qm-master", Title: "memory worker", Prompt: "do the thing"})
	if err != nil {
		t.Fatalf("Start worker: %v", err)
	}
	return result.SessionID, cwd
}

// stopWithConversation ends the worker's tmux session and gives it a conversation
// to resume, as a closed worker has.
func stopWithConversation(t *testing.T, svc *Service, runner *mockRunner, id string) {
	t.Helper()
	if err := svc.Store.Update(id, func(m *state.Manifest) { m.Agents[0].ResumeID = "conversation-1" }); err != nil {
		t.Fatal(err)
	}
	delete(runner.sessions, id)
	runner.calls = nil // what the test asserts on is what the next launch does
}

func TestHeadlessWorkerLaunchKindsCarryProjectMemory(t *testing.T) {
	for _, h := range headlessMemoryHarnesses() {
		t.Run(h.name, func(t *testing.T) {
			t.Run("spawn", func(t *testing.T) {
				svc, runner := headlessMemoryService(t, h.name)
				id, _ := memoryWorker(t, svc, headlessMemoryNote)
				if got := agentOf(t, svc.Store, id).Mode; got != state.ModeHeadless {
					t.Fatalf("worker mode = %q, want headless", got)
				}
				cmd := findLaunchArgContaining(runner, h.launcherMarker())
				if cmd == "" {
					t.Fatalf("worker was not launched under the %s launcher; calls=%v", h.name, runner.calls)
				}
				requireWorkerPrompt(t, h.name, cmd, true, headlessMemoryNote, "")
			})

			t.Run("continue launches the current note", func(t *testing.T) {
				svc, runner := headlessMemoryService(t, h.name)
				id, cwd := memoryWorker(t, svc, "Stale note from the first launch.")
				projectID := state.ProjectIDAt(svc.Store.Root(), cwd)
				if err := state.NewProjectMemoryStore(svc.Store.Root()).Write(projectID, headlessMemoryNote); err != nil {
					t.Fatal(err)
				}
				stopWithConversation(t, svc, runner, id)
				if _, err := svc.Continue(t.Context(), id); err != nil {
					t.Fatalf("Continue: %v", err)
				}
				cmd := findLaunchArgContaining(runner, h.launcherMarker())
				if cmd == "" || !strings.Contains(cmd, "--resume 'conversation-1'") {
					t.Fatalf("worker was not resumed under the launcher: %q", cmd)
				}
				requireWorkerPrompt(t, h.name, cmd, true, headlessMemoryNote, "Stale note")
			})

			t.Run("continue after the note was cleared", func(t *testing.T) {
				svc, runner := headlessMemoryService(t, h.name)
				id, cwd := memoryWorker(t, svc, headlessMemoryNote)
				projectID := state.ProjectIDAt(svc.Store.Root(), cwd)
				if err := state.NewProjectMemoryStore(svc.Store.Root()).Write(projectID, ""); err != nil {
					t.Fatal(err)
				}
				stopWithConversation(t, svc, runner, id)
				if _, err := svc.Continue(t.Context(), id); err != nil {
					t.Fatalf("Continue: %v", err)
				}
				cmd := findLaunchArgContaining(runner, h.launcherMarker())
				if cmd == "" {
					t.Fatalf("worker was not resumed under the launcher; calls=%v", runner.calls)
				}
				requireWorkerPrompt(t, h.name, cmd, true, "", "Use 'make check'")
			})

			t.Run("restart of an exited agent", func(t *testing.T) {
				svc, runner := headlessMemoryService(t, h.name)
				id, _ := memoryWorker(t, svc, headlessMemoryNote)
				if err := svc.Store.Update(id, func(m *state.Manifest) { m.Agents[0].ResumeID = "conversation-1" }); err != nil {
					t.Fatal(err)
				}
				// The session is still there; only the agent's process ended.
				runner.deadPanes[runner.sessionPane(id)] = "17"
				runner.calls = nil
				result, err := svc.Continue(t.Context(), id)
				if err != nil || !result.Respawned {
					t.Fatalf("Continue = %+v, %v; want the agent respawned", result, err)
				}
				cmd := lastCommandWith(runner, func(arg string) bool { return strings.Contains(arg, h.launcherMarker()) })
				if cmd == "" {
					t.Fatalf("agent was not respawned under the launcher; calls=%v", runner.calls)
				}
				requireWorkerPrompt(t, h.name, cmd, true, headlessMemoryNote, "")
			})

			t.Run("handoff starts a fresh conversation with the note", func(t *testing.T) {
				svc, _ := headlessMemoryService(t, h.name)
				id, _ := memoryWorker(t, svc, headlessMemoryNote)
				m, err := svc.Store.Read(id)
				if err != nil {
					t.Fatal(err)
				}
				launch, err := svc.buildSavedLaunch(m, "Carry on with the example task.")
				if err != nil {
					t.Fatalf("buildSavedLaunch: %v", err)
				}
				cmd := launch.agentCmds[agent.RoleAgent]
				if !strings.Contains(cmd, h.launcherMarker()) || strings.Contains(cmd, "--resume") ||
					!strings.Contains(cmd, "Handoff from the previous conversation.") {
					t.Fatalf("handoff launch should be a fresh headless conversation carrying the note: %s", cmd)
				}
				requireWorkerPrompt(t, h.name, cmd, true, headlessMemoryNote, "")
				if got := launch.manifestAgents[0].Mode; got != state.ModeHeadless {
					t.Fatalf("handoff mode = %q, want headless kept", got)
				}
			})

			t.Run("jump of a stopped worker resumes as a TUI with the note", func(t *testing.T) {
				svc, runner := headlessMemoryService(t, h.name)
				id, cwd := memoryWorker(t, svc, "Stale note from the first launch.")
				projectID := state.ProjectIDAt(svc.Store.Root(), cwd)
				if err := state.NewProjectMemoryStore(svc.Store.Root()).Write(projectID, headlessMemoryNote); err != nil {
					t.Fatal(err)
				}
				stopWithConversation(t, svc, runner, id)
				result, err := svc.SwitchToTUI(t.Context(), id)
				if err != nil || !result.Switched || !result.Continued || result.Mode != state.ModeTUI {
					t.Fatalf("SwitchToTUI = %+v, %v", result, err)
				}
				cmd := lastCommandWith(runner, h.tuiMarker)
				if cmd == "" || strings.Contains(cmd, h.launcherMarker()) {
					t.Fatalf("worker was not relaunched as a TUI; calls=%v", runner.calls)
				}
				requireWorkerPrompt(t, h.name, cmd, true, headlessMemoryNote, "Stale note")
			})
		})
	}
}

// Both switches apply to a headless worker as they do to any launch: the global
// one and its project's own.
func TestHeadlessWorkerLaunchesRespectBothMemorySwitches(t *testing.T) {
	cases := []struct {
		name     string
		apply    func(t *testing.T, root, projectID string)
		wantNote bool
	}{
		{name: "both on", wantNote: true},
		{name: "global switch off", apply: func(t *testing.T, root, _ string) {
			if err := state.NewMemorySettingsStore(root).SetEnabled(false); err != nil {
				t.Fatal(err)
			}
		}},
		{name: "project switch off", apply: func(t *testing.T, root, projectID string) {
			if err := state.NewMemorySettingsStore(root).SetProjectEnabled(projectID, false); err != nil {
				t.Fatal(err)
			}
		}},
		{name: "another project off", wantNote: true, apply: func(t *testing.T, root, _ string) {
			if err := state.NewMemorySettingsStore(root).SetProjectEnabled("/example/other/.git", false); err != nil {
				t.Fatal(err)
			}
		}},
	}
	for _, h := range headlessMemoryHarnesses() {
		for _, tc := range cases {
			t.Run(h.name+"/"+tc.name, func(t *testing.T) {
				note := ""
				if tc.wantNote {
					note = headlessMemoryNote
				}
				svc, runner := headlessMemoryService(t, h.name)
				setTestStateRoot(t, t.TempDir())
				svc.Now = uniqueSessionClock()
				createTestManifest(t, svc.Store, "qm-master", "master", t.TempDir(), "master")
				cwd := t.TempDir()
				projectID := addMemoryFolderProject(t, svc.Store.Root(), cwd, headlessMemoryNote)
				if tc.apply != nil {
					tc.apply(t, svc.Store.Root(), projectID)
				}

				// A spawn and then a Continue of the same worker follow the switches.
				result, err := svc.Start(t.Context(), StartOpts{Cwd: cwd, MasterID: "qm-master", Title: "memory worker", Prompt: "do the thing"})
				if err != nil {
					t.Fatalf("Start worker: %v", err)
				}
				cmd := findLaunchArgContaining(runner, h.launcherMarker())
				if cmd == "" {
					t.Fatalf("worker was not launched under the %s launcher", h.name)
				}
				requireWorkerPrompt(t, h.name, cmd, tc.wantNote, note, "")

				stopWithConversation(t, svc, runner, result.SessionID)
				if _, err := svc.Continue(t.Context(), result.SessionID); err != nil {
					t.Fatalf("Continue: %v", err)
				}
				cmd = findLaunchArgContaining(runner, h.launcherMarker())
				if cmd == "" {
					t.Fatalf("worker was not resumed under the %s launcher", h.name)
				}
				requireWorkerPrompt(t, h.name, cmd, tc.wantNote, note, "")
			})
		}
	}
}

// launchCallMatching returns the last respawn-pane call whose command, with a
// staged script expanded as the mock does, satisfies match.
func launchCallMatching(runner *mockRunner, match func(string) bool) (callRecord, bool) {
	for i := len(runner.calls) - 1; i >= 0; i-- {
		c := runner.calls[i]
		if len(c.args) > 0 && c.args[0] == "respawn-pane" && match(c.args[len(c.args)-1]) {
			return c, true
		}
	}
	return callRecord{}, false
}

// requireStagedLaunch checks that tmux was sent only the short command that runs
// the private launch script, and that the full command (the prompt included)
// is in the script, past the size tmux accepts in one argument.
func requireStagedLaunch(t *testing.T, call callRecord) {
	t.Helper()
	sent := call.sent[len(call.sent)-1]
	match := stagedLaunchCommand.FindStringSubmatch(sent)
	if match == nil || filepath.Base(match[1]) != launchScriptName {
		t.Fatalf("tmux received %q, want a command that runs the staged %s", sent, launchScriptName)
	}
	if len(sent) >= tmuxCommandLimit {
		t.Fatalf("tmux received a %d byte command, over the %d byte budget", len(sent), tmuxCommandLimit)
	}
	if full := call.args[len(call.args)-1]; len(full) <= tmuxCommandLimit {
		t.Fatalf("the unstaged launch is %d bytes, under the %d byte limit: the note no longer exercises staging", len(full), tmuxCommandLimit)
	}
}

// A headless worker's launch command carries the same system prompt as a TUI
// worker's, so it passes the size tmux accepts when the project note is large.
// Every launch kind sends tmux the short staged command: spawn, Continue of a
// stopped worker, restart of an exited agent and the jump of a stopped worker.
// (A handoff stages in respawnHandoffAgent, with the same stageLaunchCommand.)
func TestHeadlessWorkerLaunchesAreStaged(t *testing.T) {
	note := maxNote("'") // shell quoting makes every apostrophe four bytes
	for _, h := range headlessMemoryHarnesses() {
		t.Run(h.name, func(t *testing.T) {
			t.Run("spawn", func(t *testing.T) {
				svc, runner := headlessMemoryService(t, h.name)
				memoryWorker(t, svc, note)
				call, ok := launchCallMatching(runner, func(c string) bool { return strings.Contains(c, h.launcherMarker()) })
				if !ok {
					t.Fatalf("worker was not launched under the %s launcher", h.name)
				}
				requireStagedLaunch(t, call)
			})
			t.Run("continue", func(t *testing.T) {
				svc, runner := headlessMemoryService(t, h.name)
				id, _ := memoryWorker(t, svc, note)
				stopWithConversation(t, svc, runner, id)
				if _, err := svc.Continue(t.Context(), id); err != nil {
					t.Fatalf("Continue: %v", err)
				}
				call, ok := launchCallMatching(runner, func(c string) bool { return strings.Contains(c, h.launcherMarker()) })
				if !ok {
					t.Fatalf("worker was not resumed under the %s launcher", h.name)
				}
				requireStagedLaunch(t, call)
			})
			t.Run("restart of an exited agent", func(t *testing.T) {
				svc, runner := headlessMemoryService(t, h.name)
				id, _ := memoryWorker(t, svc, note)
				if err := svc.Store.Update(id, func(m *state.Manifest) { m.Agents[0].ResumeID = "conversation-1" }); err != nil {
					t.Fatal(err)
				}
				runner.deadPanes[runner.sessionPane(id)] = "17"
				runner.calls = nil
				if result, err := svc.Continue(t.Context(), id); err != nil || !result.Respawned {
					t.Fatalf("Continue = %+v, %v; want the agent respawned", result, err)
				}
				call, ok := launchCallMatching(runner, func(c string) bool { return strings.Contains(c, h.launcherMarker()) })
				if !ok {
					t.Fatalf("agent was not respawned under the %s launcher", h.name)
				}
				requireStagedLaunch(t, call)
			})
			t.Run("jump of a stopped worker", func(t *testing.T) {
				svc, runner := headlessMemoryService(t, h.name)
				id, _ := memoryWorker(t, svc, note)
				stopWithConversation(t, svc, runner, id)
				if result, err := svc.SwitchToTUI(t.Context(), id); err != nil || !result.Switched || result.Mode != state.ModeTUI {
					t.Fatalf("SwitchToTUI = %+v, %v", result, err)
				}
				call, ok := launchCallMatching(runner, h.tuiMarker)
				if !ok {
					t.Fatalf("worker was not relaunched as a %s TUI", h.name)
				}
				requireStagedLaunch(t, call)
			})
		})
	}
}
