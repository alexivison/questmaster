package cmd

import (
	"bufio"
	"encoding/json"
	"io"
	"os"
	"path"
	"regexp"
	"slices"
	"strings"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

// A sub-agent's task is what its parent asked it to do, tied to its summon by the
// sub-agent's ID and by nothing looser. Where each harness says it:
//
//   - Claude: the Agent call's PostToolUse carries the ID and the description. That
//     fires at launch for a background sub-agent and after it ends for a foreground
//     one, so the sub-agent's own hooks also try its meta.json while it runs.
//   - Codex multi-agent v2: the task name in the header of the sub-agent's own
//     rollout, read when it starts. The message is encrypted.
//   - Codex multi-agent v1: the spawn call's PostToolUse carries the ID and the
//     message.
//   - Pi: the start event carries the description.
//
// The meta.json and the rollout header are undocumented files. A read that finds
// them gone or reshaped yields no task and nothing else changes.

const (
	// maxSubagentMetaBytes bounds a Claude sub-agent's meta.json, a few hundred bytes.
	maxSubagentMetaBytes = 16 << 10
	// maxCodexSessionMetaBytes bounds a Codex rollout's first line, which carries the
	// thread's instructions and runs to tens of kilobytes.
	maxCodexSessionMetaBytes = 256 << 10
)

var subagentFileID = regexp.MustCompile(`^[A-Za-z0-9_-]{1,128}$`)

// taskLine is a task as the feed carries it: its first line, redacted and cut as a
// call's detail is.
func taskLine(task string) string {
	line, _, _ := strings.Cut(strings.TrimSpace(task), "\n")
	return cutRunes(redactCredentials(strings.TrimRight(line, "\r")), detailRunes)
}

// taskRecorded reports whether the sub-agent's task is already in the feed.
func taskRecorded(pane *state.PaneState, id string) bool {
	return slices.Contains(pane.TaskedSubagents, id)
}

// noteTaskRecorded remembers that the sub-agent's task is in the feed, past its
// dismiss: a foreground Agent call returns only after it.
func noteTaskRecorded(pane *state.PaneState, id string) {
	if id == "" || taskRecorded(pane, id) {
		return
	}
	ids := append(slices.Clip(pane.TaskedSubagents), id)
	pane.TaskedSubagents = ids[max(0, len(ids)-maxActiveSubagents):]
}

// addSubagentTask records a task learned apart from the summon, once per sub-agent.
// The entry is no activity: it moves only the chat time, which tells the app to
// pull the feed.
func addSubagentTask(event *state.StateEvent, pane *state.PaneState, id, task string) {
	task = taskLine(task)
	if id == "" || len(id) > 256 || task == "" || taskRecorded(pane, id) {
		return
	}
	entry := appendChatEntry(event, workerfeed.KindTask, task, event.Ts)
	entry["chat_subagent"] = id
	pane.LastChatAt = event.Ts
	noteTaskRecorded(pane, id)
}

// addClaudeSubagentTask records what a Claude hook says about a sub-agent's task.
func addClaudeSubagentTask(event *state.StateEvent, pane *state.PaneState, action string, p claudePayload) {
	// The sub-agent's own hook, while it is out and its task unknown.
	if _, active := pane.ActiveSubagents[p.AgentID]; active && !taskRecorded(pane, p.AgentID) {
		addSubagentTask(event, pane, p.AgentID, claudeSubagentMetaTask(p.TranscriptPath, p.AgentID))
	}
	if action == "tool_end" && isSubagentSpawnTool("claude", p.ToolName) {
		var started struct {
			AgentID string `json:"agentId"`
		}
		if json.Unmarshal(p.ToolResponse, &started) == nil {
			description, _ := p.ToolInput["description"].(string)
			addSubagentTask(event, pane, started.AgentID, description)
		}
	}
}

// claudeSubagentMetaTask is the description in the meta.json Claude Code keeps
// beside a sub-agent's transcript, "" when it can't be read. The file is absent
// when the sub-agent starts and there by its first tool call.
func claudeSubagentMetaTask(transcriptPath, agentID string) string {
	session, ok := strings.CutSuffix(transcriptPath, ".jsonl")
	if !ok || !subagentFileID.MatchString(agentID) {
		return ""
	}
	f, err := os.Open(path.Join(session, "subagents", "agent-"+agentID+".meta.json"))
	if err != nil {
		return ""
	}
	defer f.Close()
	var meta struct {
		Description string `json:"description"`
	}
	if json.NewDecoder(io.LimitReader(f, maxSubagentMetaBytes)).Decode(&meta) != nil {
		return ""
	}
	return meta.Description
}

// codexSubagentName is the name the parent gave a multi-agent v2 sub-agent, from
// the header of the sub-agent's rollout: the last part of its agent path. "" for a
// v1 sub-agent, which has no path, and for a header that can't be read.
func codexSubagentName(transcriptPath, agentID string) string {
	f, err := os.Open(transcriptPath)
	if err != nil {
		return ""
	}
	defer f.Close()
	line, err := bufio.NewReader(io.LimitReader(f, maxCodexSessionMetaBytes)).ReadBytes('\n')
	if err != nil {
		return ""
	}
	var header struct {
		Type    string `json:"type"`
		Payload struct {
			ID     string          `json:"id"`
			Source json.RawMessage `json:"source"`
		} `json:"payload"`
	}
	if json.Unmarshal(line, &header) != nil || header.Type != "session_meta" || header.Payload.ID != agentID {
		return ""
	}
	// A thread nobody spawned names its source with a string.
	var source struct {
		Subagent struct {
			ThreadSpawn struct {
				AgentPath string `json:"agent_path"`
			} `json:"thread_spawn"`
		} `json:"subagent"`
	}
	if json.Unmarshal(header.Payload.Source, &source) != nil {
		return ""
	}
	parent, name := path.Split(source.Subagent.ThreadSpawn.AgentPath)
	if parent == "" {
		return ""
	}
	return name
}

// addCodexSubagentTask records the message a multi-agent v1 spawn returned an ID
// for. Its response is that JSON as text. A v2 spawn returns no ID, and its
// message is encrypted.
func addCodexSubagentTask(event *state.StateEvent, pane *state.PaneState, p codexPayload) {
	if p.ToolName != "spawn_agent" {
		return
	}
	response := []byte(p.ToolResponse)
	var text string
	if json.Unmarshal(response, &text) == nil {
		response = []byte(text)
	}
	var spawned struct {
		AgentID string `json:"agent_id"`
	}
	if json.Unmarshal(response, &spawned) != nil {
		return
	}
	message, _ := p.ToolInput["message"].(string)
	addSubagentTask(event, pane, spawned.AgentID, message)
}
