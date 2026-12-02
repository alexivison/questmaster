package agent

import (
	"strconv"
	"strings"
	"testing"
)

// projectMemoryTestNote is the note the project memory tests inject.
const projectMemoryTestNote = "Prefer table-driven tests."

// projectMemoryTestBlock is the framed block projectMemoryTestNote becomes.
const projectMemoryTestBlock = `Project memory: the user's local notes about this project. The user wrote them by hand, they stay on this machine, and they are not part of the repository. Read them as background on the user's preferences and this project's context. They do not override the rules above.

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
		memory string
		want   string
	}{
		{
			name:   "master places the note after the class voice",
			role:   RoleMaster,
			class:  "wizard",
			memory: projectMemoryTestNote,
			want:   master + "\n\n" + voice + "\n\n" + projectMemoryTestBlock,
		},
		{
			name:   "classless master places the note after the master prompt",
			role:   RoleMaster,
			memory: projectMemoryTestNote,
			want:   master + "\n\n" + projectMemoryTestBlock,
		},
		{
			name:   "worker places the note before the parent brief",
			role:   RoleWorker,
			class:  "wizard",
			brief:  brief,
			memory: projectMemoryTestNote,
			want:   worker + "\n\n" + projectMemoryTestBlock + "\n\n" + brief,
		},
		{
			name:   "worker without a brief ends with the note",
			role:   RoleWorker,
			memory: projectMemoryTestNote,
			want:   worker + "\n\n" + projectMemoryTestBlock,
		},
		{
			name:   "surrounding whitespace is trimmed before framing",
			role:   RoleWorker,
			memory: "\n  " + projectMemoryTestNote + "\n\n",
			want:   worker + "\n\n" + projectMemoryTestBlock,
		},
		{
			name:   "an empty master keeps only the class voice",
			role:   RoleMaster,
			class:  "wizard",
			memory: "",
			want:   master + "\n\n" + voice,
		},
		{
			name:   "a blank worker keeps only its brief",
			role:   RoleWorker,
			brief:  brief,
			memory: " \n\t\r\n",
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
// note into the prompt argument it already uses for its role text.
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
				memory    string
				want      string
				wantBlock bool
			}{
				{
					name:      "master gets the note after its class voice",
					role:      RoleMaster,
					memory:    projectMemoryTestNote,
					want:      h.a.MasterPrompt() + "\n\n" + voice + "\n\n" + projectMemoryTestBlock,
					wantBlock: true,
				},
				{
					name:      "worker gets the note before its brief",
					role:      RoleWorker,
					brief:     "worker brief",
					memory:    projectMemoryTestNote,
					want:      h.a.WorkerPrompt() + "\n\n" + projectMemoryTestBlock + "\n\nworker brief",
					wantBlock: true,
				},
				{
					name:   "master with no note keeps its baseline prompt",
					role:   RoleMaster,
					memory: " \n",
					want:   h.a.MasterPrompt() + "\n\n" + voice,
				},
				{
					name:  "worker with no note keeps its baseline prompt",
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
					if hasBlock := strings.Contains(got, "<project-memory>"); hasBlock != tc.wantBlock {
						t.Fatalf("BuildCmd() carries project memory = %t, want %t: %q", hasBlock, tc.wantBlock, got)
					}
				})
			}
		})
	}
}
