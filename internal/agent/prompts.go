package agent

import (
	"embed"
	"fmt"
	"strings"
)

// Prompt text lives in prompts/*.md (not here) so it can be read and edited
// as plain markdown instead of Go string literals. Each file holds one
// self-contained fragment; the numbered "common guide", "quest guide" and
// "artifact guide" rules are appended by the role prompts below, and the
// instructions fragment frames the user's instructions, so the shared
// fragments stay unnumbered and reusable across roles. The role prompts hold
// Questmaster's mechanics only. Behaviour policy (when to delegate, how a
// worker decides) is the user's editable instructions, whose defaults live in
// prompts/instruction_defaults.

//go:embed prompts/artifact_guide.md
var artifactGuideMD string

//go:embed prompts/common_guide.md
var commonGuideMD string

//go:embed prompts/quest_guide.md
var questGuideMD string

//go:embed prompts/master.md
var masterPromptMD string

//go:embed prompts/worker.md
var workerPromptMD string

//go:embed prompts/instructions.md
var instructionsMD string

//go:embed prompts/instruction_defaults/master.md
var defaultMasterInstructionsMD string

//go:embed prompts/instruction_defaults/worker.md
var defaultWorkerInstructionsMD string

var artifactPromptGuide = strings.TrimSpace(artifactGuideMD)

// commonPromptGuide covers CLI discovery, messaging, and PR alerts for both roles.
var commonPromptGuide = strings.TrimSpace(commonGuideMD)

var questPromptGuide = strings.TrimSpace(questGuideMD)

// masterPrompt is the canonical system prompt for master sessions.
var masterPrompt = strings.Replace(strings.TrimRight(masterPromptMD, "\n"), harnessNotesMark, harnessNotes(), 1) + `
(6) ` + commonPromptGuide + `
(7) ` + questPromptGuide + `
(8) ` + artifactPromptGuide

// harnessNotesMark is where master.md takes the notes on the harnesses that
// differ from the rest.
const harnessNotesMark = "{{harness_notes}}"

// harnessNotes tells a master which harnesses take only a headless worker, in
// providerDefs order.
func harnessNotes() string {
	var notes strings.Builder
	for _, d := range providerDefs {
		if d.spec.WorkerOnly && d.spec.HeadlessOnly {
			fmt.Fprintf(&notes, " %s (`%s`) runs workers only, always headless, with no terminal to switch to.", d.spec.DisplayName, d.spec.Name)
		}
	}
	return notes.String()
}

// workerPrompt is the canonical system prompt for worker sessions.
var workerPrompt = strings.TrimRight(workerPromptMD, "\n") + `
(5) ` + commonPromptGuide + `
(6) ` + questPromptGuide + `
(7) ` + artifactPromptGuide

//go:embed prompts/class_voice.md
var classVoiceMD string

//go:embed prompts/class_voice/*.md prompts/voice_archetypes/*.md
var classVoiceFS embed.FS

type classVoiceSpec struct {
	archetype string
}

func classVoiceSpecFor(class string) (classVoiceSpec, bool) {
	if class == "" {
		return classVoiceSpec{}, false
	}
	data, err := classVoiceFS.ReadFile("prompts/class_voice/" + class + ".md")
	if err != nil {
		return classVoiceSpec{}, false
	}
	var spec classVoiceSpec
	for _, line := range strings.Split(strings.TrimSpace(string(data)), "\n") {
		key, value, ok := strings.Cut(strings.TrimSpace(line), ":")
		if !ok {
			return classVoiceSpec{}, false
		}
		value = strings.TrimSpace(value)
		switch strings.TrimSpace(key) {
		case "Archetype":
			spec.archetype = value
		default:
			return classVoiceSpec{}, false
		}
	}
	return spec, spec.archetype != ""
}

// ClassVoice returns the shared voice rules and mapped archetype for a master
// session of the given class.
// A blank or unknown class has no voice and returns "".
//
// The voice is part of the system prompt fixed at launch. Reclassing a live
// session does not change its current process. The next fresh launch uses the
// new class; a continue or restart that resumes a recorded Claude or Codex
// conversation keeps the voice it recorded until that conversation is compacted.
func ClassVoice(class string) string {
	spec, ok := classVoiceSpecFor(class)
	if !ok {
		return ""
	}
	archetype, err := classVoiceFS.ReadFile("prompts/voice_archetypes/" + strings.ToLower(spec.archetype) + ".md")
	if err != nil {
		return ""
	}
	name := strings.ToUpper(class[:1]) + class[1:]
	shared := strings.ReplaceAll(strings.TrimSpace(classVoiceMD), "{Class}", name)
	return strings.Join([]string{
		shared,
		strings.TrimSpace(string(archetype)),
	}, "\n\n")
}

// DefaultInstructions returns the built-in general instructions for role
// ("master" or "worker"), which apply until the user saves their own. Any other
// role has none.
func DefaultInstructions(role string) string {
	switch role {
	case "master":
		return defaultMasterInstructionsMD
	case "worker":
		return defaultWorkerInstructionsMD
	}
	return ""
}

// RoleInstructionsBlock frames a launch's instructions: the framing, which holds
// the guide, the ranking and the editing rules and is present even when every slot is
// empty, then the slots that have text, each in its own tag: general shared, general
// for the role, then the project's. A launch with instructions off
// adds nothing.
func RoleInstructionsBlock(role SessionRole, instructions RoleInstructions) string {
	if !instructions.On {
		return ""
	}
	name := "master"
	if role == RoleWorker {
		name = "worker"
	}
	parts := []string{strings.ReplaceAll(strings.TrimSpace(instructionsMD), "{role}", name)}
	for _, slot := range []struct{ tag, text string }{
		{"general-shared-instructions", instructions.GeneralShared},
		{"general-" + name + "-instructions", instructions.GeneralRole},
		{"project-instructions", instructions.Project},
	} {
		if text := strings.TrimSpace(slot.text); text != "" {
			parts = append(parts, "<"+slot.tag+">\n"+text+"\n</"+slot.tag+">")
		}
	}
	return strings.Join(parts, "\n\n")
}
