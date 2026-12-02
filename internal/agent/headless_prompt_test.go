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

// argvStubEnv names the file the test binary writes its arguments to when it is
// run as the stand-in for a binary a launch command execs.
const argvStubEnv = "QM_TEST_ARGV_OUT"

// TestMain makes this test binary the stand-in for the harness and launcher
// binaries a launch command execs. A script written during the test is not used:
// exec of a file another goroutine's fork still holds open for writing fails
// with ETXTBSY, which parallel tests make likely enough to show up on Linux.
func TestMain(m *testing.M) {
	if out := os.Getenv(argvStubEnv); out != "" {
		data := strings.Join(os.Args[1:], "\x00") + "\x00"
		if err := os.WriteFile(out, []byte(data), 0o600); err != nil {
			os.Exit(2)
		}
		os.Exit(0)
	}
	os.Exit(m.Run())
}

// runLaunchCommand runs a harness's launch command in a real shell, with the
// test binary standing in for each binary the command can exec, and returns the
// arguments of the one it reached. A headless launch execs the launcher; a TUI
// launch execs the harness binary (Claude, Pi) or the launcher (Codex).
func runLaunchCommand(t *testing.T, a Agent, opts CmdOpts) []string {
	t.Helper()
	out := filepath.Join(t.TempDir(), "argv")
	stub, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	opts.Binary, opts.LauncherBinary, opts.AgentPath = stub, stub, "/usr/bin:/bin"
	cmd := exec.CommandContext(t.Context(), "/bin/sh", "-c", a.BuildCmd(opts))
	cmd.Env = append(os.Environ(), argvStubEnv+"="+out)
	if output, err := cmd.CombinedOutput(); err != nil {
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
				opts := CmdOpts{Role: RoleWorker, Class: "wizard", SystemBrief: brief, ProjectMemory: ProjectMemory{On: true, Note: shellHostileNote}, Title: "example worker", Prompt: "do the example task"}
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
				worker, guide, note, parent := strings.Index(prompt, h.a.WorkerPrompt()), strings.Index(prompt, memoryPromptGuide), strings.Index(prompt, block), strings.Index(prompt, brief)
				if worker != 0 || guide <= worker || note <= guide || parent <= note {
					t.Fatalf("prompt order: worker text at %d, memory guide at %d, project note at %d, parent brief at %d, want them in that order from 0:\n%s", worker, guide, note, parent, prompt)
				}
				if strings.Count(prompt, "<project-memory>") != 1 || strings.Count(prompt, memoryPromptGuide) != 1 {
					t.Fatalf("project note appears %d times and the guide %d, want once each", strings.Count(prompt, "<project-memory>"), strings.Count(prompt, memoryPromptGuide))
				}
				if strings.Contains(prompt, ClassVoice("wizard")) {
					t.Fatalf("a worker carries its class voice, which only masters get")
				}
			})
		}
	}
}

// With memory off a headless worker's prompt has no memory text. With memory on
// and a blank note it has the guide to the note and no framed note, as a TUI's.
func TestHeadlessLaunchWithoutAProjectNote(t *testing.T) {
	t.Parallel()

	cases := []struct {
		name      string
		memory    ProjectMemory
		wantGuide bool
	}{
		{"memory off", ProjectMemory{}, false},
		{"memory off with a note", ProjectMemory{Note: "ignored"}, false},
		{"memory on, blank note", ProjectMemory{On: true, Note: " \n\t"}, true},
	}
	for _, a := range []Agent{NewClaude(AgentConfig{}), NewPi(AgentConfig{}), NewCodex(AgentConfig{})} {
		for _, c := range cases {
			t.Run(a.Name()+" "+c.name, func(t *testing.T) {
				t.Parallel()
				opts := CmdOpts{Role: RoleWorker, ProjectMemory: c.memory}
				tui := systemPromptArgs(t, a.Name(), runLaunchCommand(t, a, opts))
				opts.Mode = state.ModeHeadless
				prompts := systemPromptArgs(t, a.Name(), runLaunchCommand(t, a, opts))
				if len(prompts) != 1 || len(tui) != 1 || prompts[0] != tui[0] {
					t.Fatalf("prompts = %q, TUI = %q, want one identical worker prompt each", prompts, tui)
				}
				if strings.Contains(prompts[0], "<project-memory>") || strings.Contains(prompts[0], "ignored") {
					t.Fatalf("prompt carries a framed note: %q", prompts[0])
				}
				if got := strings.Contains(prompts[0], memoryPromptGuide); got != c.wantGuide {
					t.Fatalf("prompt carries the memory guide = %v, want %v", got, c.wantGuide)
				}
			})
		}
	}
}
