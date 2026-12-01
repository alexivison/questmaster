# Session health research

Questmaster can measure session age and observed context compactions for each master and worker. Recent automatic compaction is a reason to check whether important constraints and decisions are still carried forward. Session age supplies context for that judgment. Compaction thresholds and token estimates vary by harness and model.

## Compaction events

| Harness | Successful completion |
| --- | --- |
| Claude Code | `PostCompact` supplies `session_id` and `trigger`. `SessionStart` can also report `source: "compact"` for the same operation. [Claude Code hooks](https://code.claude.com/docs/en/hooks#postcompact) |
| Codex CLI | `PostCompact` supplies the thread as `session_id`, the active `turn_id`, and `trigger`. [Codex hooks](https://learn.chatgpt.com/docs/hooks#postcompact) |
| Pi | The extension receives `session_compact` after a compaction is saved. Failed and aborted attempts use `session_compact_failed`. [Pi extension events](https://github.com/earendil-works/pi/blob/v1.6.1/packages/coding-agent/docs/extensions.md#session_before_compact--session_compact) |

The backend counts only completion events. It recognizes `auto` for Claude and Codex, and `threshold` and `overflow` for Pi. Older harness versions can miss events. For example, Claude Code 2.1.214 had a reported gap for interactive manual compaction. The conversation summary is unnecessary for these measurements. [Claude Code issue #78760](https://github.com/anthropics/claude-code/issues/78760)

Codex already called `PostCompact` in v0.129.0. The v0.172.0 source covers successful local, remote, and token-budget compactions. Multiple compactions can share a `turn_id`. Codex runs the compact-source `SessionStart` before the next model request, so Questmaster counts the completion hook alone. [v0.129.0 source](https://github.com/openai/codex/blob/rust-v0.129.0/codex-rs/core/src/compact.rs) · [Local](https://github.com/openai/codex/blob/rust-v0.172.0/codex-rs/core/src/compact.rs) · [Remote](https://github.com/openai/codex/blob/rust-v0.172.0/codex-rs/core/src/compact_remote_v2.rs) · [Token budget](https://github.com/openai/codex/blob/rust-v0.172.0/codex-rs/core/src/compact_token_budget.rs) · [SessionStart](https://learn.chatgpt.com/docs/hooks#sessionstart)

## Context occupancy

- **Pi** already supplies `getContextUsage()` in its extension. Its token estimate becomes unknown after compaction until an assistant response provides fresh usage. Questmaster records the estimate and window size at session or turn boundaries, and clears the sample on compaction. [Pi extension API](https://github.com/earendil-works/pi/blob/v1.6.1/packages/coding-agent/docs/extensions.md#ctxgetcontextusage) · [Pi implementation](https://github.com/earendil-works/pi/blob/v1.6.1/packages/coding-agent/src/core/agent-session.ts)
- **Claude Code** can provide occupancy from its configured status line as `context_window.used_percentage` and `context_window_size`. The figures come from the latest API response. Collecting them would require integrating with the user's status line. [Claude Code status-line fields](https://code.claude.com/docs/en/statusline#context-window-fields)
- **Codex** can provide occupancy through the app-server `thread/tokenUsage/updated` notification. Its latest usage and optional window size are suitable inputs. The TUI also applies a baseline when calculating context remaining. Collection would require consuming notifications from the session-owned app-server. [Codex usage schema](https://github.com/openai/codex/blob/rust-v0.172.0/codex-rs/app-server-protocol/schema/json/v2/ThreadTokenUsageUpdatedNotification.json) · [Codex TUI calculation](https://github.com/openai/codex/blob/rust-v0.172.0/codex-rs/tui/src/token_usage.rs)

## Backend contract

The optional `health` object is available in `qm status <session-id>` and in the daemon's tracker rows. Each row carries its own measurements, including stopped sessions. Status and age are independent. Use the timestamps to calculate wall-clock age.

- `created_at` is the Questmaster manifest's creation time.
- `conversation.observed_since` marks when Questmaster began observing the current native conversation. `last_started_at` is the latest start or resume observed for it, when available.
- `compactions` and `automatic_compactions` are counts for that conversation. `last_compaction_at` and `last_automatic_compaction_at` are present once the corresponding event has been observed.
- `context_usage` is an optional Pi sample with `tokens`, `context_window`, and `observed_at`.

A native resume keeps its conversation ID and observations. A fresh conversation has a new native ID, so the next observed start or first turn of a handoff starts new measurements under the same Questmaster ID. Clearing or switching the conversation in the harness can also change that identity. [Claude Code session starts](https://code.claude.com/docs/en/hooks#sessionstart) · [Codex session starts](https://learn.chatgpt.com/docs/hooks#sessionstart) · [Pi session starts](https://github.com/earendil-works/pi/blob/v1.6.1/packages/coding-agent/docs/extensions.md#session_start)

Counts begin as the updated hooks run. Existing sessions may need a resume to load the current hooks or Pi extension. When the conversation is unknown, the object carries the available creation time. Future clients can weigh age, automatic compaction recency, and available context usage when suggesting a handoff.
