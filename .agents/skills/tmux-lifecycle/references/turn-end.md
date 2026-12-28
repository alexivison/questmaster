# How a turn ends, and what runs on after it

Code: `cmd/hook_turn_end.go` and `handleClaude` / `handleCodex` in `cmd/hook_claude.go` / `cmd/hook_codex.go`. Payload facts were captured from Claude Code
2.1.356 on 2026-12-23. Codex facts are from its source (rust-v0.172.0): no live Codex session has confirmed them.

## The four ends

| End | Claude event | Row | Feed |
| --- | --- | --- | --- |
| Reply | `Stop` (`done`) | `done` | the reply |
| Interrupt | `Interrupt` (`interrupted`) | `idle`, activity `Interrupted`, no tool | nothing: text the agent said earlier is not a reply |
| API error | `StopFailure` (`failed`) | `blocked`, activity `Error: <text>` | `message` entry `Error: <text>`, as a headless failure |
| Exit | `SessionEnd` (`stopped`) | `stopped` | |

- Codex has `Interrupt` (hook key `interrupt`) with the same meaning, and no failure hook. Pi's extension settles an
  abort (Esc, a pause, any `ctx.abort`) with `stopReason: aborted`, which ends the row `idle`, `Interrupted`, with no
  status feed entry, and a provider error as `blocked`. So an aborted Pi turn draws no turn-end bow and forces no pull
  request refresh, and an abort the user did not make with `session.interrupt` still raises the silent-worker alert.
- A pause (`references/interrupt.md`) writes the interrupted row itself when no hook did.
- A headless session's failure is the launcher's (`recordWorkerFailure`), so the `failed` hook is dropped there and one
  failure is recorded once. An interrupt that a jump to the TUI causes is dropped too (`switchingToTUI`).
- `Interrupt` also fires when the user presses Esc on a permission dialog or a question (`reason: permission_denied`). No
  `PostToolUse` or `Stop` follows it.
- A late interrupt or failure must not end a newer turn. `overtaken` drops a hook that started before the row's last event,
  and `endsPastTurn` one that carries the turn before the current one (`ClaudePastPromptID`, `CodexPastTurnID`). An ID never
  seen counts as the running turn, because a message queued behind an interrupted turn starts a new turn, with a new
  `prompt_id`, and fires no `UserPromptSubmit`. The row therefore reads `idle` until that turn's first tool or its `Stop`.

## What runs on

A turn can end with work left. The state stays `done` (or `idle`); `PaneState` records the rest beside it:

- `ActiveSubagents`: running sub-agents.
- `BackgroundTasks`: IDs of background shells, monitors and background sub-agents.
- `SessionCrons`: IDs of scheduled wakeups (cron, `/loop`). They are kept apart because a recurring one never ends.

`PaneState.WorkRunning()` is true for the first two. `Service.workAfterTurn` adds the crons and names the cause: the idle
return skips such a worker, and a handoff waits, then refuses with the cause.

`trackClaudeBackground` keeps the two lists:

- `Stop` and `SubagentStop` carry the full `background_tasks` and `session_crons` lists, which replace what was recorded. A
  `SubagentStop` still lists the sub-agent that is stopping, so its own ID is taken out.
- `Interrupt` and `StopFailure` carry no list. What a call starts is therefore added when the call returns, from `tool_response`:
  Bash `backgroundTaskId`, Monitor `taskId`, Agent `agentId` with `isAsync`, CronCreate `id`.
- A finished task wakes Claude for a turn, whose `Stop` clears it. A task the user kills in Claude's own UI stays recorded
  until the next `Stop`.
- A session start (not a compaction's), an exit and a launcher that ended clear both.

An interrupt ends the sub-agents the turn was waiting on and fires no `SubagentStop` for them, so
`dismissForegroundSubagents` drops them. Background sub-agents run on and stay counted.

## Notifications

`notificationNeedsUser` decides by `notification_type`. `idle_prompt`, `auth_success`, `elicitation_complete`,
`elicitation_response`, `agent_completed` and `quota_auto_resume_fired` are news and leave the state alone. Every other type,
known or not, is `blocked`. A payload without the field (an older Claude) is judged by its text (`isIdleWaitingNotification`).

## Installing the events

Claude 2.1.335 added `Interrupt`. An older Claude opens a "Settings Warning" dialog at every interactive start for a hook
event it does not know, so the entry is gated (`claudeEntry.Since`, `claude_version.go`). `hooks install` and `hooks status`
ask the claude binary Questmaster launches for its version:

- new enough: the entry is installed;
- older: it is left out, and ours is removed;
- unknown (no binary, a timeout, unreadable output): it is neither added nor removed, and `hooks status` accepts either.

Nothing runs `hooks install` for Claude or Codex by itself. An install made before these events, or a Claude upgraded past
2.1.335 later, reads `Outdated` in `hooks status` until the user runs `questmaster hooks install` (idempotent). Until then an
interrupted turn stays `working`, as before. Older Codex versions ignore an unknown hook name.
