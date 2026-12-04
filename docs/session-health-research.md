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
- **Claude Code** can provide occupancy from its configured status line as `context_window.used_percentage` and `context_window_size`. The figures come from the latest API response. Collecting them would require integrating with the user's status line. Questmaster reads the transcript instead (see Session size). [Claude Code status-line fields](https://code.claude.com/docs/en/statusline#context-window-fields)
- **Codex** can provide occupancy through the app-server `thread/tokenUsage/updated` notification. Its latest usage and optional window size are suitable inputs. The TUI also applies a baseline when calculating context remaining. Collection would require consuming notifications from the session-owned app-server. Questmaster reads the rollout instead, which carries the same figures as `token_count` events (see Session size). [Codex usage schema](https://github.com/openai/codex/blob/rust-v0.172.0/codex-rs/app-server-protocol/schema/json/v2/ThreadTokenUsageUpdatedNotification.json) · [Codex TUI calculation](https://github.com/openai/codex/blob/rust-v0.172.0/codex-rs/tui/src/token_usage.rs)

## Session size

Claude Code and Codex write every model request's token usage to their own transcript, so Questmaster reads that file and needs no status line or app-server connection. Each hook that carries a `transcript_path` (any non-sub-agent hook, and `PostCompact`) folds the lines written since the previous hook into the conversation's `size`.

| | Claude Code | Codex |
| --- | --- | --- |
| File | `~/.claude/projects/<cwd, non-alphanumerics as "-">/<session-id>.jsonl` | rollout under `~/.codex/sessions/<date>/` |
| Entry | `assistant` entries, `message.usage` | `event_msg` / `token_count` events, `payload.info` |
| `context_tokens` | latest request's `input_tokens + cache_read_input_tokens + cache_creation_input_tokens` | latest `last_token_usage.input_tokens` (Codex counts cached tokens inside it) |
| `totals` | summed per request | the cumulative `total_token_usage`, with `cached_input_tokens` moved out of `input_tokens` into `cache_read_tokens` |
| `requests` | distinct `(message.id, requestId)` | `token_count` events whose cumulative total changed (Codex repeats events) |
| `context_window` | not reported, so absent | `model_context_window` |

- **Deduplication.** Claude Code writes each content block of a response as its own entry with the same usage. An entry repeating the previous request's key replaces it, so a rewritten entry is not counted twice. Repeats were always adjacent in the transcripts inspected.
- **Sub-agents.** Current Claude Code versions keep sub-agent traffic in `<session-id>/subagents/*.jsonl`, which Questmaster never opens. Entries marked `isSidechain` in the main file (older versions) and `<synthetic>` entries (no model call) are skipped. Totals therefore describe the main conversation's own requests; sub-agent spend is not included. Codex sub-agent threads have their own rollouts.
- **Compaction.** `PostCompact` clears `context_tokens` (the next request reports the compacted size) and keeps the totals and request count.
- **Incremental reads.** The state remembers the transcript path and byte offset. An update reads at most 8 chunks of 2 MiB from the offset, parses only complete lines (a truncated last line waits for the next hook), and skips a line longer than one chunk. A transcript Questmaster meets late is caught up over several hooks, and the numbers rise as it does. A different path, or a file shorter than the offset, restarts the measurement from the beginning of that file.
- **Absence.** A missing, unreadable or unrecognised transcript leaves `size` as it was, or absent when it never had a value. Claude Code flushes its transcript after `Stop`, so the latest request can appear one hook late.
- **Pi.** Pi supplies no transcript and keeps its `context_usage` sample alone.

## Health score

`score` condenses context growth and compactions into 0 (hand off) to 1 (a conversation at its own starting context). Cost follows absolute context tokens, not the share of the window, and each conversation starts from its own baseline, so the score measures the growth since that start:

```
B        = baseline_tokens: the smallest context seen in the current conversation, 25,000 until one is known
L        = the hand-off limit; min(limit, 0.6 × window) when the agent reports a context window
p        = (context_tokens − B) / (L − B)      (L ≤ B: p is 1 when context ≥ L, else 0; p never below 0)
score    = clamp(1 − p − 0.05 × min(compactions, 3), 0, 1)     rounded to 2 decimals
```

- `context_tokens` is `size.context_tokens`, or Pi's `context_usage.tokens` when there is no `size`. `compactions` is the current conversation's count, so a handoff's fresh conversation scores 1 again.
- `conversation.baseline_tokens` (B) is the smallest context size seen since the conversation started or was last compacted: the first request's, or the first after a compaction. Transcript requests (Claude, Codex) and Pi's `context_usage` samples feed it. A compaction, a new conversation, and a transcript measured afresh reset it to 0 (unknown, so 25,000).
- The hand-off limit (L, reported as `budget_tokens`) is a user setting, `context_limit_tokens` in `<state root>/health-settings.json`, set in Settings (Models and Reasoning, Session health) through the daemon's `health.settings` mutation (`{context_limit_tokens}`; it refuses a value that is not positive and replies with the saved value). A missing, malformed or non-positive value means 250,000. When the agent reports a window (Codex `size.context_window`, Pi `context_usage.context_window`), the limit is capped at 0.6 × that window, so a small window hands off before it fills; a larger window never raises it. The tracker snapshot's `health_limit_tokens` carries the saved limit (additive). A change applies at the next snapshot, because scores are computed at read time.
- With no context figure and no compaction (no request seen yet), the score fields are omitted. With compactions but no context figure, as right after a compaction, there is no context pressure.
- `score_reason` names the larger term, with the limit actually used: `context 180K of 250K`, or `3 compactions` when the compaction penalty exceeds the pressure.
- `cache_cold` is true when `size.observed_at` is more than an hour old and `size.context_tokens` is at least 100,000: the prompt cache has probably expired, so the next turn re-reads the context uncached. It is separate from the score. Questmaster computes it, and the score, when it builds a status or tracker snapshot, not in hooks, so a flip appears at the next snapshot. The periodic clock refresh covers idle (`done` or `starting`) sessions.

## Backend contract

The optional `health` object is available in `qm status <session-id>` and in the daemon's tracker rows. Each row carries its own measurements, including stopped sessions. Status and age are independent. Use the timestamps to calculate wall-clock age.

- `created_at` is the Questmaster manifest's creation time.
- `conversation.observed_since` marks when Questmaster began observing the current native conversation. `last_started_at` is the latest start or resume observed for it, when available.
- `compactions` and `automatic_compactions` are counts for that conversation. `last_compaction_at` and `last_automatic_compaction_at` are present once the corresponding event has been observed.
- `context_usage` is an optional Pi sample with `tokens`, `context_window`, and `observed_at`. `baseline_tokens` is the conversation's own starting context (see Health score); it is omitted until a request or sample shows one.
- `score`, `score_reason`, `budget_tokens` (the limit used) and `cache_cold` sit beside `conversation`, not inside it. They are optional, computed at read time from the measurements (see Health score), and carry no thresholds or states.
- `size` is the optional transcript-based measurement for Claude Code and Codex: `requests`, `context_tokens`, `context_window`, `totals` (`input_tokens`, `output_tokens`, `cache_read_tokens`, `cache_write_tokens`; input excludes cached tokens) and `observed_at`, the time of the latest request. `context_tokens` and `context_window` are omitted when unknown. Totals count tokens, not money, and carry no thresholds.

A native resume keeps its conversation ID and observations. A fresh conversation has a new native ID, so the next observed start or first turn of a handoff starts new measurements under the same Questmaster ID. Clearing or switching the conversation in the harness can also change that identity. [Claude Code session starts](https://code.claude.com/docs/en/hooks#sessionstart) · [Codex session starts](https://learn.chatgpt.com/docs/hooks#sessionstart) · [Pi session starts](https://github.com/earendil-works/pi/blob/v1.6.1/packages/coding-agent/docs/extensions.md#session_start)

Counts begin as the updated hooks run. Existing sessions may need a resume to load the current hooks or Pi extension. When the conversation is unknown, the object carries the available creation time. Future clients can weigh age, automatic compaction recency, and available context usage when suggesting a handoff.
