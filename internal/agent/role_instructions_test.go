//go:build linux || darwin

package agent

import (
	"strconv"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
)

func TestDefaultInstructions(t *testing.T) {
	t.Parallel()
	for _, role := range []string{"master", "worker"} {
		if strings.TrimSpace(DefaultInstructions(role)) == "" {
			t.Errorf("DefaultInstructions(%q) is blank", role)
		}
		if err := state.ValidateInstructions(DefaultInstructions(role)); err != nil {
			t.Errorf("DefaultInstructions(%q) cannot be stored: %v", role, err)
		}
		if strings.Contains(DefaultInstructions(role), "(1)") {
			t.Errorf("DefaultInstructions(%q) carries a rule number", role)
		}
	}
	for _, role := range []string{"shared", "shell", ""} {
		if DefaultInstructions(role) != "" {
			t.Errorf("DefaultInstructions(%q) is not empty", role)
		}
	}
}

func TestRoleInstructionsBlock(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name         string
		role         SessionRole
		instructions RoleInstructions
		want         []string
		unwanted     []string
	}{
		{
			name:         "off adds nothing",
			role:         RoleMaster,
			instructions: RoleInstructions{GeneralShared: "general", ProjectRole: "project"},
			unwanted:     []string{"general", "project"},
		},
		{
			name: "master slots in order",
			role: RoleMaster,
			instructions: RoleInstructions{On: true,
				GeneralShared: "\n Gs.\n\n", GeneralRole: "Gr.", ProjectShared: "Ps.\n", ProjectRole: "Pr."},
			want: []string{
				"this master session",
				"<general-shared-instructions>\nGs.\n</general-shared-instructions>\n\n" +
					"<general-master-instructions>\nGr.\n</general-master-instructions>\n\n" +
					"<project-shared-instructions>\nPs.\n</project-shared-instructions>\n\n" +
					"<project-master-instructions>\nPr.\n</project-master-instructions>",
			},
		},
		{
			name:         "worker names its role",
			role:         RoleWorker,
			instructions: RoleInstructions{On: true, GeneralRole: "Gr.", ProjectRole: "Pr."},
			want:         []string{"this worker session", "<general-worker-instructions>\nGr.\n</general-worker-instructions>", "<project-worker-instructions>\nPr.\n</project-worker-instructions>"},
			unwanted:     []string{"-shared-instructions>", "this master session"},
		},
		{
			name:         "blank slots are omitted",
			role:         RoleMaster,
			instructions: RoleInstructions{On: true, GeneralShared: " \n", ProjectShared: "Ps."},
			want:         []string{"<project-shared-instructions>\nPs.\n</project-shared-instructions>"},
			unwanted:     []string{"<general-shared-instructions>", "<general-master-instructions>", "<project-master-instructions>"},
		},
		{
			name:         "every slot empty keeps the guide",
			role:         RoleWorker,
			instructions: RoleInstructions{On: true},
			want:         []string{"questmaster-write-instructions skill", "questmaster instructions show"},
			unwanted:     []string{"-instructions>"},
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			got := RoleInstructionsBlock(tt.role, tt.instructions)
			for _, want := range tt.want {
				if !strings.Contains(got, want) {
					t.Errorf("block missing %q:\n%s", want, got)
				}
			}
			for _, unwanted := range tt.unwanted {
				if strings.Contains(got, unwanted) {
					t.Errorf("block carries %q:\n%s", unwanted, got)
				}
			}
			if strings.Contains(got, "{role}") {
				t.Errorf("block leaves the role placeholder:\n%s", got)
			}
		})
	}
}

// The framing keeps memory's ranking and clash handling, and gives the scopes and
// audiences no ranking of their own.
func TestInstructionsFraming(t *testing.T) {
	t.Parallel()
	framing := RoleInstructionsBlock(RoleMaster, RoleInstructions{On: true})
	for _, want := range []string{
		"General instructions apply in every project, and project instructions only in this project",
		"Shared instructions are for every role",
		"if two clash, follow what the text itself says about which holds",
		"if it says nothing, ask the user",
		"Order, highest first: what the user says in this conversation; the repository's own rules (such as AGENTS.md or CLAUDE.md); these instructions; the user's global instruction files; memories you saved yourself.",
		"Safety rules in those global files (keeping secrets out, never copying employer or internal data into personal repos) hold whatever these instructions say.",
		"name both sources and ask the user which holds; until they answer, follow the higher source and avoid anything hard to undo",
		"the instructions win: correct or delete your memory and say so",
		"offer to record the answer in the instructions, and write it only on their yes",
		"only when the user asks, or says yes to your suggestion",
		"write nothing until the user says yes",
		"questmaster-write-instructions skill",
	} {
		if !strings.Contains(framing, want) {
			t.Errorf("framing missing %q:\n%s", want, framing)
		}
	}
}

func TestSystemPromptForRoleInstructionsOrder(t *testing.T) {
	t.Parallel()

	const master, worker, brief = "master mechanics", "worker mechanics", "worker brief"
	instructions := RoleInstructions{On: true, GeneralShared: "Gs.", GeneralRole: "Gr.", ProjectShared: "Ps.", ProjectRole: "Pr."}
	voice := ClassVoice("wizard")

	got := systemPromptForRole(RoleMaster, "wizard", master, worker, brief, instructions)
	if want := master + "\n\n" + RoleInstructionsBlock(RoleMaster, instructions) + "\n\n" + voice; got != want {
		t.Fatalf("master prompt = %q, want %q", got, want)
	}
	got = systemPromptForRole(RoleWorker, "wizard", master, worker, brief, instructions)
	if want := worker + "\n\n" + RoleInstructionsBlock(RoleWorker, instructions) + "\n\n" + brief; got != want {
		t.Fatalf("worker prompt = %q, want %q", got, want)
	}
	// Without instructions the prompt is the mechanics, the voice and the brief alone.
	if got := systemPromptForRole(RoleMaster, "wizard", master, worker, "", RoleInstructions{}); got != master+"\n\n"+voice {
		t.Fatalf("master prompt without instructions = %q", got)
	}
	if got := systemPromptForRole(RoleWorker, "", master, worker, brief, RoleInstructions{}); got != worker+"\n\n"+brief {
		t.Fatalf("worker prompt without instructions = %q", got)
	}
}

// TestBuildCmdCarriesInstructions checks that each harness puts the instructions
// into the prompt argument it already uses for its role text, after the mechanics
// and before the class voice.
func TestBuildCmdCarriesInstructions(t *testing.T) {
	t.Parallel()

	harnesses := []struct {
		name      string
		a         Agent
		binary    string
		promptArg func(prompt string) string
	}{
		{"claude", NewClaude(AgentConfig{}), "/usr/local/bin/claude", func(p string) string { return "--append-system-prompt " + configShellQuote(p) }},
		{"codex", NewCodex(AgentConfig{}), "/opt/homebrew/bin/codex", func(p string) string {
			return "--config " + configShellQuote("developer_instructions="+strconv.Quote(p))
		}},
		{"pi", NewPi(AgentConfig{}), "/opt/homebrew/bin/pi", func(p string) string { return "--append-system-prompt " + configShellQuote(p) }},
	}
	instructions := RoleInstructions{On: true, GeneralShared: "Gs.", GeneralRole: "Gr.", ProjectShared: "Ps.", ProjectRole: "Pr."}
	for _, h := range harnesses {
		t.Run(h.name, func(t *testing.T) {
			t.Parallel()
			voice := ClassVoice("wizard")
			tests := []struct {
				name  string
				role  SessionRole
				brief string
				want  string
			}{
				{"master", RoleMaster, "", h.a.MasterPrompt() + "\n\n" + RoleInstructionsBlock(RoleMaster, instructions) + "\n\n" + voice},
				{"worker", RoleWorker, "worker brief", h.a.WorkerPrompt() + "\n\n" + RoleInstructionsBlock(RoleWorker, instructions) + "\n\nworker brief"},
				{"worker with none", RoleWorker, "worker brief", h.a.WorkerPrompt() + "\n\nworker brief"},
			}
			for _, tc := range tests {
				t.Run(tc.name, func(t *testing.T) {
					t.Parallel()
					opts := CmdOpts{Binary: h.binary, AgentPath: "/tmp/bin:/usr/bin", Role: tc.role, Class: "wizard", SystemBrief: tc.brief, Instructions: instructions}
					if tc.name == "worker with none" {
						opts.Instructions = RoleInstructions{}
					}
					got := h.a.BuildCmd(opts)
					if want := h.promptArg(tc.want); !strings.Contains(got, want) {
						t.Fatalf("BuildCmd() missing %q in %q", want, got)
					}
				})
			}
		})
	}
}

// A headless worker's prompt crosses the same shell the TUI's does, and then the
// launcher, which hands it on untouched. It must arrive byte for byte, equal to the
// TUI launch's, with the slots once and in order, on a fresh launch and a resumed one.
// The Continue path builds the same command with Continuing set.
func TestHeadlessLaunchDeliversTheTUIsPromptWithInstructions(t *testing.T) {
	t.Parallel()

	const brief = "Your parent master session ID is qm-example."
	instructions := RoleInstructions{On: true, GeneralShared: shellHostileNote, GeneralRole: "Only workers.", ProjectShared: "Only here.", ProjectRole: "Only workers here."}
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
				opts := CmdOpts{Role: RoleWorker, Class: "wizard", SystemBrief: brief, Instructions: instructions, Title: "example worker", Prompt: "do the example task"}
				if resuming {
					opts.ResumeID, opts.Continuing = "example-conversation", true
				}
				tui := systemPromptArgs(t, h.name, runLaunchCommand(t, h.a, opts))
				opts.Mode = state.ModeHeadless
				headless := systemPromptArgs(t, h.name, runLaunchCommand(t, h.a, opts))
				if len(headless) != 1 || len(tui) != 1 {
					t.Fatalf("system prompts: headless %d, TUI %d, want one each", len(headless), len(tui))
				}
				if headless[0] != tui[0] {
					t.Fatalf("headless prompt differs from the TUI's:\nheadless: %q\nTUI:      %q", headless[0], tui[0])
				}
				prompt := headless[0]
				positions := []int{
					strings.Index(prompt, h.a.WorkerPrompt()),
					strings.Index(prompt, "Instructions: the user"),
					strings.Index(prompt, "<general-shared-instructions>\n"+shellHostileNote+"\n</general-shared-instructions>"),
					strings.Index(prompt, "<general-worker-instructions>\nOnly workers.\n"),
					strings.Index(prompt, "<project-shared-instructions>\nOnly here.\n"),
					strings.Index(prompt, "<project-worker-instructions>\nOnly workers here.\n"),
					strings.Index(prompt, brief),
				}
				if positions[0] != 0 {
					t.Fatalf("the worker mechanics are not first: %v", positions)
				}
				for i := 1; i < len(positions); i++ {
					if positions[i] <= positions[i-1] {
						t.Fatalf("prompt order: positions %v are not increasing:\n%s", positions, prompt)
					}
				}
				if strings.Contains(prompt, ClassVoice("wizard")) {
					t.Fatalf("a worker carries its class voice, which only masters get")
				}
			})
		}
	}
}
