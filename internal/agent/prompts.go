package agent

import (
	"embed"
	"strings"
)

// Prompt text lives in prompts/*.md (not here) so it can be read and edited
// as plain markdown instead of Go string literals. Each file holds one
// self-contained fragment; the numbered "common guide", "quest guide" and
// "artifact guide" rules are appended by the role prompts below, and the
// memory guide is framed with the project memory block, so the shared
// fragments stay unnumbered and reusable across roles.

//go:embed prompts/artifact_guide.md
var artifactGuideMD string

//go:embed prompts/common_guide.md
var commonGuideMD string

//go:embed prompts/quest_guide.md
var questGuideMD string

//go:embed prompts/memory_guide.md
var memoryGuideMD string

//go:embed prompts/master.md
var masterPromptMD string

//go:embed prompts/worker.md
var workerPromptMD string

//go:embed prompts/project_memory.md
var projectMemoryMD string

var artifactPromptGuide = strings.TrimSpace(artifactGuideMD)

// commonPromptGuide covers CLI discovery, messaging, and PR alerts for both roles.
var commonPromptGuide = strings.TrimSpace(commonGuideMD)

var questPromptGuide = strings.TrimSpace(questGuideMD)

// memoryPromptGuide says where the project memory note is. The project memory
// block carries it only while memory is on for the session's project.
var memoryPromptGuide = strings.TrimSpace(memoryGuideMD)

// masterPrompt is the canonical system prompt for master sessions.
var masterPrompt = strings.TrimRight(masterPromptMD, "\n") + `
(4) ` + commonPromptGuide + `
(5) ` + questPromptGuide + `
(6) ` + artifactPromptGuide

// workerPrompt is the canonical system prompt for worker sessions.
var workerPrompt = strings.TrimRight(workerPromptMD, "\n") + `
(3) ` + commonPromptGuide + `
(4) ` + questPromptGuide + `
(5) ` + artifactPromptGuide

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

// projectMemoryBlock frames a session's project memory. While memory is on it
// leads with the guide to the note, even when the note is blank, and then frames
// the note. With memory off it adds nothing.
func projectMemoryBlock(memory ProjectMemory) string {
	if !memory.On {
		return ""
	}
	note := strings.TrimSpace(memory.Note)
	if note == "" {
		return memoryPromptGuide
	}
	return memoryPromptGuide + "\n\n" + strings.Replace(strings.TrimSpace(projectMemoryMD), "{note}", note, 1)
}
