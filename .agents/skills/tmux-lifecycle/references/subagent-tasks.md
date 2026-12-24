# Sub-agents in the feed, and their tasks

A sub-agent's start and stop hooks keep `PaneState.ActiveSubagents` (what `active_subagents` counts) and write `summon` and
`dismiss` feed entries (`updateSubagentChat`, all three harnesses). The task is what the parent asked the sub-agent to do
(`cmd/hook_subagent_task.go`). It is tied to the summon by the sub-agent's id (`subagent_id` on all three entry kinds) and
by nothing looser: never by order or timing.

## Where each harness says it

| Harness | Source | Entry |
|---|---|---|
| Claude, any sub-agent | `PostToolUse(Agent)`: `tool_response.agentId` with `tool_input.description`. At launch for a background one, after it ends for a foreground one | `task` |
| Claude, while it runs | `<transcript_path without .jsonl>/subagents/agent-<id>.meta.json`, `description` | `task` |
| Codex multi-agent v2 | First line of the sub-agent's own rollout (`SubagentStart`'s `transcript_path`): the last part of `session_meta.payload.source.subagent.thread_spawn.agent_path` | the summon's `summary` |
| Codex multi-agent v1 | `PostToolUse(spawn_agent)`: `tool_response.agent_id` with `tool_input.message` | `task` |
| Pi | `subagents:started` `description`, forwarded by the extension | the summon's `summary` |

- The task is its first line, redacted, cut to 200 characters.
- On Codex v2 it is the short name the parent picked (`review_auth_flow`): the message is encrypted.
- The Codex paths were written from Codex's source and the shapes of recorded rollouts, not run against a live Codex.
- At most one task per sub-agent: `PaneState.TaskedSubagents` keeps the newest 128 ids whose task is in the feed.
- A `task` entry is not activity. It leaves the pane's state, snippet, latest line and latest message alone, and moves only
  `LastChatAt`, which is what makes the app pull the feed. The app, `qm worker log` and `qm session read` put it on its
  summon; it draws no line of its own. It can be written before its summon.
- Old entries have no `subagent_id` and read as before.

## The two undocumented files

Neither is a documented interface, so a new harness version may move or reshape either. A read that finds the file gone,
malformed or changed yields no task and nothing else changes.

- **Claude's meta.json** is absent when the sub-agent starts and there by its first tool call, so it is read from that
  sub-agent's own hooks, only while its task is unknown (16 KiB at most). Without it a background sub-agent still gets its
  task at launch and a foreground one gets it when it ends.
- **Codex's rollout header** is read once, at the start (first line, 256 KiB at most). Without it a v2 summon says the
  sub-agent's type alone; nothing else supplies the name.
