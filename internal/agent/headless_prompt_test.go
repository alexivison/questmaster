//go:build linux || darwin

package agent

import (
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
)

// shellHostileNote is a project note the shell would mangle if the launch
// command quoted it wrongly: quotes of both kinds, a variable, a command
// substitution, a backslash, a blank line, non-ASCII text and a line ending
// with a space.
const shellHostileNote = "Don't use \"fmt.Println\" in services; run $HOME/bin/lint and `date`.\n\nPath C:\\temp\\x, naïve café 日本語 \nLast line."

// runLaunchCommand runs a harness's launch command in a real shell, with a stub
// standing in for each binary the command can exec, and returns the arguments
// of the one it reached. A headless launch execs the launcher; a TUI launch
// execs the harness binary (Claude, Pi) or the launcher (Codex).
func runLaunchCommand(t *testing.T, a Agent, opts CmdOpts) []string {
	t.Helper()
	dir := t.TempDir()
	out := filepath.Join(dir, "argv")
	stub := filepath.Join(dir, "stub")
	script := "#!/bin/sh\nfor a in \"$@\"; do printf '%s\\0' \"$a\"; done > " + strconv.Quote(out) + "\n"
	if err := os.WriteFile(stub, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	opts.Binary, opts.LauncherBinary, opts.AgentPath = stub, stub, "/usr/bin:/bin"
	if output, err := exec.CommandContext(t.Context(), "/bin/sh", "-c", a.BuildCmd(opts)).CombinedOutput(); err != nil {
		t.Fatalf("launch command failed: %v\n%s", err, output)
	}
	data, err := os.ReadFile(out)
	if err != nil {
		t.Fatalf("launch command did not reach the stub: %v", err)
	}
	return strings.Split(strings.TrimSuffix(string(data), "\x00"), "\x00")
}

// systemPromptArgs returns the system prompt text the harness is handed in
// argv: every --append-system-prompt value for Claude and Pi, the
// developer_instructions override for Codex.
func systemPromptArgs(t *testing.T, harness string, argv []string) []string {
	t.Helper()
	var prompts []string
	for i := 0; i+1 < len(argv); i++ {
		switch {
		case harness != "codex" && argv[i] == "--append-system-prompt":
			prompts = append(prompts, argv[i+1])
		case harness == "codex" && argv[i] == "--config" && strings.HasPrefix(argv[i+1], "developer_instructions="):
			text, err := strconv.Unquote(strings.TrimPrefix(argv[i+1], "developer_instructions="))
			if err != nil {
				t.Fatalf("developer_instructions is not a quoted string: %v", err)
			}
			prompts = append(prompts, text)
		}
	}
	return prompts
}

// A headless worker's prompt crosses the same shell the TUI's does, and then the
// launcher, which hands it on untouched. The prompt must arrive byte for byte,
// equal to the TUI launch's, carrying the project note once and in its place:
// after the worker's own text and before the parent brief.
func TestHeadlessLaunchDeliversTheTUIsPromptWithProjectMemory(t *testing.T) {
	t.Parallel()

	const brief = "Your parent master session ID is qm-example."
	harnesses := []struct {
		name string
		a    Agent
	}{
		{"claude", NewClaude(AgentConfig{})},
		{"pi", NewPi(AgentConfig{})},
		{"codex", NewCodex(AgentConfig{})},
	}
	for _, h := range harnesses {
		for _, resuming := range []bool{false, true} {
			name := h.name + " fresh"
			if resuming {
				name = h.name + " resumed"
			}
			t.Run(name, func(t *testing.T) {
				t.Parallel()
				opts := CmdOpts{Role: RoleWorker, Class: "wizard", SystemBrief: brief, ProjectMemory: shellHostileNote, Title: "example worker", Prompt: "do the example task"}
				if resuming {
					opts.ResumeID, opts.Continuing = "example-conversation", true
				}
				tui := systemPromptArgs(t, h.name, runLaunchCommand(t, h.a, opts))
				opts.Mode = state.ModeHeadless
				headlessArgv := runLaunchCommand(t, h.a, opts)
				headless := systemPromptArgs(t, h.name, headlessArgv)

				if len(headless) != 1 || len(tui) != 1 {
					t.Fatalf("system prompts: headless %d, TUI %d, want one each", len(headless), len(tui))
				}
				if headless[0] != tui[0] {
					t.Fatalf("headless prompt differs from the TUI's:\nheadless: %q\nTUI:      %q", headless[0], tui[0])
				}
				prompt := headless[0]
				block := "<project-memory>\n" + shellHostileNote + "\n</project-memory>"
				worker, note, parent := strings.Index(prompt, h.a.WorkerPrompt()), strings.Index(prompt, block), strings.Index(prompt, brief)
				if worker != 0 || note <= worker || parent <= note {
					t.Fatalf("prompt order: worker text at %d, project note at %d, parent brief at %d, want them in that order from 0:\n%s", worker, note, parent, prompt)
				}
				if strings.Count(prompt, "<project-memory>") != 1 {
					t.Fatalf("project note appears %d times, want once", strings.Count(prompt, "<project-memory>"))
				}
				if strings.Contains(prompt, ClassVoice("wizard")) {
					t.Fatalf("a worker carries its class voice, which only masters get")
				}
			})
		}
	}
}

// A launch without a note adds no block to a headless worker either.
func TestHeadlessLaunchWithoutProjectMemoryHasNoBlock(t *testing.T) {
	t.Parallel()

	for _, a := range []Agent{NewClaude(AgentConfig{}), NewPi(AgentConfig{}), NewCodex(AgentConfig{})} {
		t.Run(a.Name(), func(t *testing.T) {
			t.Parallel()
			argv := runLaunchCommand(t, a, CmdOpts{Role: RoleWorker, Mode: state.ModeHeadless, ProjectMemory: " \n\t"})
			prompts := systemPromptArgs(t, a.Name(), argv)
			if len(prompts) != 1 || strings.Contains(prompts[0], "project-memory") {
				t.Fatalf("prompts = %q, want one worker prompt with no project memory", prompts)
			}
		})
	}
}
