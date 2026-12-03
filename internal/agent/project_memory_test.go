package agent

import (
	"strconv"
	"strings"
	"testing"
)

// projectMemoryTestNote is the note the project memory tests inject.
const projectMemoryTestNote = "Prefer table-driven tests."

// projectMemoryTestBlock is the framed block projectMemoryTestNote becomes.
const projectMemoryTestBlock = `Project memory: the user's local notes about this project, kept on this machine and not part of the repository. Read them as background on the user's preferences and this project's context.

Order, highest first: what the user says in this conversation; the repository's own rules (such as AGENTS.md or CLAUDE.md); this note; the user's global instruction files; memories you saved yourself. Safety rules in those global files (keeping secrets out, never copying employer or internal data into personal repos) hold whatever this note says.

Repository rules usually win over memories. If this note or your own memory clashes with a repository rule, name both sources and ask the user which holds; until they answer, follow the higher source and avoid anything hard to undo. If your own memory clashes with this note, the note wins: correct or delete your memory and say so. When the user settles a clash, offer to record the answer in the note, and write it only on their yes.

<project-memory>
Prefer table-driven tests.
</project-memory>`

func TestSystemPromptForRoleProjectMemory(t *testing.T) {
	t.Parallel()

	const master, worker, brief = "master prompt", "worker prompt", "worker brief"
	voice := ClassVoice("wizard")
	tests := []struct {
		name   string
		role   SessionRole
		class  string
		brief  string
		memory ProjectMemory
		want   string
	}{
		{
			name:   "master places the guide and note after the class voice",
			role:   RoleMaster,
			class:  "wizard",
			memory: ProjectMemory{On: true, Note: projectMemoryTestNote},
			want:   master + "\n\n" + voice + "\n\n" + memoryPromptGuide + "\n\n" + projectMemoryTestBlock,
		},
		{
			name:   "classless master places the guide and note after the master prompt",
			role:   RoleMaster,
			memory: ProjectMemory{On: true, Note: projectMemoryTestNote},
			want:   master + "\n\n" + memoryPromptGuide + "\n\n" + projectMemoryTestBlock,
		},
		{
			name:   "worker places the guide and note before the parent brief",
			role:   RoleWorker,
			class:  "wizard",
			brief:  brief,
			memory: ProjectMemory{On: true, Note: projectMemoryTestNote},
			want:   worker + "\n\n" + memoryPromptGuide + "\n\n" + projectMemoryTestBlock + "\n\n" + brief,
		},
		{
			name:   "worker without a brief ends with the note",
			role:   RoleWorker,
			memory: ProjectMemory{On: true, Note: projectMemoryTestNote},
			want:   worker + "\n\n" + memoryPromptGuide + "\n\n" + projectMemoryTestBlock,
		},
		{
			name:   "surrounding whitespace is trimmed before framing",
			role:   RoleWorker,
			memory: ProjectMemory{On: true, Note: "\n  " + projectMemoryTestNote + "\n\n"},
			want:   worker + "\n\n" + memoryPromptGuide + "\n\n" + projectMemoryTestBlock,
		},
		{
			name:   "master with memory on and a blank note adds only the guide",
			role:   RoleMaster,
			class:  "wizard",
			memory: ProjectMemory{On: true},
			want:   master + "\n\n" + voice + "\n\n" + memoryPromptGuide,
		},
		{
			name:   "worker with memory on and a blank note adds only the guide before its brief",
			role:   RoleWorker,
			brief:  brief,
			memory: ProjectMemory{On: true, Note: " \n\t\r\n"},
			want:   worker + "\n\n" + memoryPromptGuide + "\n\n" + brief,
		},
		{
			name:   "master with memory off keeps only the class voice",
			role:   RoleMaster,
			class:  "wizard",
			memory: ProjectMemory{Note: projectMemoryTestNote},
			want:   master + "\n\n" + voice,
		},
		{
			name:   "worker with memory off keeps only its brief",
			role:   RoleWorker,
			brief:  brief,
			memory: ProjectMemory{Note: projectMemoryTestNote},
			want:   worker + "\n\n" + brief,
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			if got := systemPromptForRole(tt.role, tt.class, master, worker, tt.brief, tt.memory); got != tt.want {
				t.Fatalf("systemPromptForRole() = %q, want %q", got, tt.want)
			}
		})
	}
}

// TestBuildCmdCarriesProjectMemory checks that each harness puts the framed
// note and its guide into the prompt argument it already uses for its role text.
func TestBuildCmdCarriesProjectMemory(t *testing.T) {
	t.Parallel()

	harnesses := []struct {
		name      string
		a         Agent
		binary    string
		promptArg func(prompt string) string
	}{
		{
			name:      "claude",
			a:         NewClaude(AgentConfig{}),
			binary:    "/usr/local/bin/claude",
			promptArg: func(p string) string { return "--append-system-prompt " + configShellQuote(p) },
		},
		{
			name:   "codex",
			a:      NewCodex(AgentConfig{}),
			binary: "/opt/homebrew/bin/codex",
			promptArg: func(p string) string {
				return "--config " + configShellQuote("developer_instructions="+strconv.Quote(p))
			},
		},
		{
			name:      "pi",
			a:         NewPi(AgentConfig{}),
			binary:    "/opt/homebrew/bin/pi",
			promptArg: func(p string) string { return "--append-system-prompt " + configShellQuote(p) },
		},
	}
	for _, h := range harnesses {
		t.Run(h.name, func(t *testing.T) {
			t.Parallel()
			voice := ClassVoice("wizard")
			tests := []struct {
				name      string
				role      SessionRole
				brief     string
				memory    ProjectMemory
				want      string
				wantGuide bool
				wantBlock bool
			}{
				{
					name:      "master gets the guide and note after its class voice",
					role:      RoleMaster,
					memory:    ProjectMemory{On: true, Note: projectMemoryTestNote},
					want:      h.a.MasterPrompt() + "\n\n" + voice + "\n\n" + memoryPromptGuide + "\n\n" + projectMemoryTestBlock,
					wantGuide: true,
					wantBlock: true,
				},
				{
					name:      "worker gets the guide and note before its brief",
					role:      RoleWorker,
					brief:     "worker brief",
					memory:    ProjectMemory{On: true, Note: projectMemoryTestNote},
					want:      h.a.WorkerPrompt() + "\n\n" + memoryPromptGuide + "\n\n" + projectMemoryTestBlock + "\n\nworker brief",
					wantGuide: true,
					wantBlock: true,
				},
				{
					name:      "master with memory on and no note gets only the guide",
					role:      RoleMaster,
					memory:    ProjectMemory{On: true, Note: " \n"},
					want:      h.a.MasterPrompt() + "\n\n" + voice + "\n\n" + memoryPromptGuide,
					wantGuide: true,
				},
				{
					name:   "master with memory off keeps its baseline prompt",
					role:   RoleMaster,
					memory: ProjectMemory{Note: projectMemoryTestNote},
					want:   h.a.MasterPrompt() + "\n\n" + voice,
				},
				{
					name:  "worker with memory off keeps its baseline prompt",
					role:  RoleWorker,
					brief: "worker brief",
					want:  h.a.WorkerPrompt() + "\n\nworker brief",
				},
			}
			for _, tc := range tests {
				t.Run(tc.name, func(t *testing.T) {
					t.Parallel()
					got := h.a.BuildCmd(CmdOpts{
						Binary:        h.binary,
						AgentPath:     "/tmp/bin:/usr/bin",
						Role:          tc.role,
						Class:         "wizard",
						SystemBrief:   tc.brief,
						ProjectMemory: tc.memory,
					})
					if want := h.promptArg(tc.want); !strings.Contains(got, want) {
						t.Fatalf("BuildCmd() missing %q in %q", want, got)
					}
					if hasGuide := strings.Contains(got, memoryPromptGuide); hasGuide != tc.wantGuide {
						t.Fatalf("BuildCmd() carries the memory guide = %t, want %t: %q", hasGuide, tc.wantGuide, got)
					}
					if hasBlock := strings.Contains(got, "<project-memory>"); hasBlock != tc.wantBlock {
						t.Fatalf("BuildCmd() carries project memory = %t, want %t: %q", hasBlock, tc.wantBlock, got)
					}
				})
			}
		})
	}
}
