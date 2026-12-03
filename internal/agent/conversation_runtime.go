package agent

import (
	"bytes"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/alexivison/questmaster/internal/state"
)

// conversationTailBytes bounds how much of a conversation record is read to find
// the model and effort it last ran with: the newest part of the file, which holds
// the latest turn and the latest /model or /effort. A record with neither in that
// window gives no answer, and the caller keeps what it already recorded.
const conversationTailBytes = 4 << 20

// ConversationRuntime reports the model and reasoning effort the session's
// conversation last ran with, read from the harness's own record of it (Claude's
// transcript, Pi's session file, Codex's rollout). A change made inside a TUI (a
// /model or /effort) lands only there: the manifest holds what the worker was
// launched with, and a TUI reports nothing else to Questmaster. Either value is
// empty when the record does not say, and both are when the harness has no reader.
// The values are for a relaunch to pass verbatim, so a caller validates an effort.
func (r Runtime) ConversationRuntime(stateRoot string, m state.Manifest) (model, effort string) {
	if r.conversationRuntime == nil {
		return "", ""
	}
	return r.conversationRuntime(stateRoot, m)
}

// agentPane is the agent pane of the session's hook state, empty when there is none.
func agentPane(stateRoot, sessionID string) state.PaneState {
	ss, err := state.LoadSessionStateAt(stateRoot, sessionID)
	if err != nil || ss == nil {
		return state.PaneState{}
	}
	return ss.Panes["agent"]
}

// tailLines returns the lines in the last conversationTailBytes of path, newest
// first. A cut first line is left out, since it cannot be decoded. A file that
// cannot be read has none.
func tailLines(path string) [][]byte {
	if path == "" {
		return nil
	}
	file, err := os.Open(path)
	if err != nil {
		return nil
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() {
		return nil
	}
	start := int64(0)
	if info.Size() > conversationTailBytes {
		start = info.Size() - conversationTailBytes
	}
	if _, err := file.Seek(start, io.SeekStart); err != nil {
		return nil
	}
	data, err := io.ReadAll(io.LimitReader(file, conversationTailBytes+1))
	if err != nil {
		return nil
	}
	if start > 0 {
		if i := bytes.IndexByte(data, '\n'); i >= 0 {
			data = data[i+1:]
		} else {
			return nil
		}
	}
	raw := bytes.Split(data, []byte{'\n'})
	lines := make([][]byte, 0, len(raw))
	for i := len(raw) - 1; i >= 0; i-- {
		if line := bytes.TrimSpace(raw[i]); len(line) > 0 {
			lines = append(lines, line)
		}
	}
	return lines
}

// effortWord is a reasoning effort as a harness prints it: one lower-case word.
var effortWord = regexp.MustCompile(`^[a-z]+$`)

// claudeEffortPatterns find an effort in the output of Claude's /effort ("Set
// effort level to medium (saved as ...)") and of /model ("Set model to `Haiku 5.5`
// ... with `medium` effort").
var claudeEffortPatterns = []*regexp.Regexp{
	regexp.MustCompile("Set effort level to ([a-z]+)"),
	regexp.MustCompile("with `([a-z]+)` effort"),
}

// claudeConversationRuntime reads the Claude transcript. The model is the one
// that wrote the newest assistant message of the main conversation (a sub-agent's
// turn runs on its own model and is a sidechain; "<synthetic>" is Claude's own
// error text). The effort is the newest one a /effort or /model command set: a
// turn records no effort.
func claudeConversationRuntime(stateRoot string, m state.Manifest) (model, effort string) {
	for _, line := range tailLines(claudeTranscriptPath(stateRoot, m)) {
		if model == "" && bytes.Contains(line, []byte(`"type":"assistant"`)) {
			var entry struct {
				Type        string `json:"type"`
				IsSidechain bool   `json:"isSidechain"`
				Message     struct {
					Model string `json:"model"`
				} `json:"message"`
			}
			if json.Unmarshal(line, &entry) == nil && entry.Type == "assistant" && !entry.IsSidechain {
				if id := strings.TrimSpace(entry.Message.Model); id != "" && !strings.HasPrefix(id, "<") {
					model = id
				}
			}
		}
		if effort == "" && bytes.Contains(line, []byte("local-command-stdout")) {
			effort = claudeCommandEffort(line)
		}
		if model != "" && effort != "" {
			break
		}
	}
	return model, effort
}

// claudeCommandEffort returns the effort a local-command output line reports.
func claudeCommandEffort(line []byte) string {
	var entry struct {
		Message struct {
			Content json.RawMessage `json:"content"`
		} `json:"message"`
	}
	if json.Unmarshal(line, &entry) != nil {
		return ""
	}
	var text string
	if json.Unmarshal(entry.Message.Content, &text) != nil || !strings.Contains(text, "<local-command-stdout>") {
		return ""
	}
	for _, pattern := range claudeEffortPatterns {
		if match := pattern.FindStringSubmatch(text); match != nil {
			return match[1]
		}
	}
	return ""
}

// claudeTranscriptPath is the transcript of the session's conversation: the path
// a Stop hook recorded, else <config>/projects/<project>/<id>.jsonl, which Claude
// names after the working directory by a rule that has changed before, so the ID
// is looked for in every project.
func claudeTranscriptPath(stateRoot string, m state.Manifest) string {
	pane := agentPane(stateRoot, m.SessionID)
	for _, path := range []string{pane.ClaudeLastStopTranscript, pane.ClaudeLastSayTranscript} {
		if path != "" && filepath.IsAbs(path) {
			if info, err := os.Stat(path); err == nil && info.Mode().IsRegular() {
				return path
			}
		}
	}
	id := state.SanitizeResumeID(m.ExtraString("claude_session_id"))
	if id == "" {
		for _, spec := range m.Agents {
			if spec.Role == "agent" {
				id = state.SanitizeResumeID(spec.ResumeID)
			}
		}
	}
	dir := os.Getenv("CLAUDE_CONFIG_DIR")
	if dir == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return ""
		}
		dir = filepath.Join(home, ".claude")
	}
	if id == "" {
		return ""
	}
	matches, err := filepath.Glob(filepath.Join(dir, "projects", "*", id+".jsonl"))
	if err != nil || len(matches) == 0 {
		return ""
	}
	return matches[0]
}

// piConversationRuntime reads Pi's session file, which holds a model_change and a
// thinking_level_change entry for every change, so the newest of each is what the
// conversation ran with. The model is "provider/id", as Pi's --model takes it.
func piConversationRuntime(stateRoot string, m state.Manifest) (model, effort string) {
	for _, line := range tailLines(agentPane(stateRoot, m.SessionID).SessionFile) {
		switch {
		case model == "" && bytes.Contains(line, []byte(`"model_change"`)):
			var entry struct {
				Type     string `json:"type"`
				Provider string `json:"provider"`
				ModelID  string `json:"modelId"`
			}
			if json.Unmarshal(line, &entry) == nil && entry.Type == "model_change" && entry.ModelID != "" {
				model = entry.ModelID
				if entry.Provider != "" {
					model = entry.Provider + "/" + entry.ModelID
				}
			}
		case effort == "" && bytes.Contains(line, []byte(`"thinking_level_change"`)):
			var entry struct {
				Type  string `json:"type"`
				Level string `json:"thinkingLevel"`
			}
			if json.Unmarshal(line, &entry) == nil && entry.Type == "thinking_level_change" && effortWord.MatchString(entry.Level) {
				effort = entry.Level
			}
		}
		if model != "" && effort != "" {
			break
		}
	}
	return model, effort
}

// codexConversationRuntime reads Codex's rollout, where every turn records a
// turn_context with the model and effort it ran with. Codex is not testable here:
// the shape is the one openai/codex writes (codex-rs rollout, "turn_context"), and
// only a live run settles whether a /model in the TUI lands in it.
func codexConversationRuntime(stateRoot string, m state.Manifest) (model, effort string) {
	for _, line := range tailLines(agentPane(stateRoot, m.SessionID).CodexTranscriptPath) {
		if !bytes.Contains(line, []byte(`"turn_context"`)) {
			continue
		}
		var entry struct {
			Type    string `json:"type"`
			Payload struct {
				Model  string `json:"model"`
				Effort string `json:"effort"`
			} `json:"payload"`
		}
		if json.Unmarshal(line, &entry) != nil || entry.Type != "turn_context" || entry.Payload.Model == "" {
			continue
		}
		model = entry.Payload.Model
		if effortWord.MatchString(entry.Payload.Effort) {
			effort = entry.Payload.Effort
		}
		break
	}
	return model, effort
}
