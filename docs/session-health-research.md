# Session health research

Questmaster can measure session age and observed context compactions for each master and worker. Recent automatic compaction is a reason to check whether important constraints and decisions are still carried forward. Session age supplies context for that judgment. Compaction thresholds and token estimates vary by harness and model.

## Compaction events

| Harness | Successful completion |
| --- | --- |
| Claude Code | `PostCompact` supplies `session_id` and `trigger`. `SessionStart` can also report `source: "compact"` for the same operation. [Claude Code hooks](https://code.claude.com/docs/en/hooks#postcompact) |
| Codex CLI | `PostCompact` supplies the thread as `session_id`, the active `turn_id`, and `trigger`. [Codex hooks](https://learn.chatgpt.com/docs/hooks#postcompact) |
| Pi | The extension receives `session_compact` after a compaction is saved. Failed and aborted attempts use `session_compact_failed`. [Pi extension events](https://github.com/earendil-works/pi/blob/v1.6.1/packages/coding-agent/docs/extensions.md#session_before_compact--session_compact) |

The backend counts only completion events for health. It also records the start, for a live compacting state: Claude Code and Codex send `PreCompact` (`trigger` `manual` or `auto`; Codex adds `turn_id`), and Pi's extension reports `session_before_compact` with its `reason`. A failed or cancelled compaction sends nothing on Claude or Codex (Pi sends `session_compact_failed`), so there the state ends with the session's next event. Rules and wire shape: `.agents/skills/tmux-lifecycle/references/compaction.md`.

Health counts only completion events. It recognizes `auto` for Claude and Codex, and `threshold` and `overflow` for Pi. Older harness versions can miss events. For example, Claude Code 2.1.214 had a reported gap for interactive manual compaction. The conversation summary is unnecessary for these measurements. [Claude Code issue #78760](https://github.com/anthropics/claude-code/issues/78760)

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
| `context_tokens` | latest request's `input_tokens + cache_read_input_tokens + cache_creation_input_tokens` | latest non-zero `last_token_usage.input_tokens` (Codex counts cached tokens inside it, and writes a zero right after a compaction, which is ignored) |
| `totals` | summed per request | the cumulative `total_token_usage`, with `cached_input_tokens` moved out of `input_tokens` into `cache_read_tokens` |
| `requests` | distinct `(message.id, requestId)` | `token_count` events whose cumulative total changed (Codex repeats events) |
| `context_window` | not reported, so absent | `model_context_window` |

- **Deduplication.** Claude Code writes each content block of a response as its own entry with the same usage. An entry repeating the previous request's key replaces it, so a rewritten entry is not counted twice. Repeats were always adjacent in the transcripts inspected.
- **Sub-agents.** Current Claude Code versions keep sub-agent traffic in `<session-id>/subagents/*.jsonl`, which Questmaster never opens. Entries marked `isSidechain` in the main file (older versions) and `<synthetic>` entries (no model call) are skipped. Totals therefore describe the main conversation's own requests; sub-agent spend is not included. Codex sub-agent threads have their own rollouts.
- **Compaction.** `PostCompact` records the size of the context it summarised (see Health score), clears `context_tokens` (the next request reports the compacted size) and keeps the totals and request count.
- **Incremental reads.** The state remembers the transcript path and byte offset. An update reads at most 8 chunks of 2 MiB from the offset, parses only complete lines (a truncated last line waits for the next hook), and skips a line longer than one chunk. A transcript Questmaster meets late is caught up over several hooks, and the numbers rise as it does. A different path, or a file shorter than the offset, restarts the measurement from the beginning of that file.
- **Absence.** A missing, unreadable or unrecognised transcript leaves `size` as it was, or absent when it never had a value. Claude Code flushes its transcript after `Stop`, so the latest request can appear one hook late.
- **Pi.** Pi supplies no transcript and keeps its `context_usage` sample alone.

## Health score

`score` is what is left of a conversation's budget, from 1 (its first request) to 0 (hand this conversation off now). The research (the "Session health: when to hand off" artifact) found that context size is the best-supported signal, that a compaction is lossy and probably compounds because each summary re-summarises the previous one, and that no fixed compaction count has evidence behind it. So the score spends tokens, not compactions: every compaction adds the whole context it summarised, and the bar never rises.

```
L        = the hand-off limit, the size of one full context; min(limit, 0.6 × window) when the agent reports a context window
K        = the budget in full contexts (1 to 10, default 4)
summarised = the size of the context each compaction summarised, summed (the previous summary included)
context  = the current context size, what the next compaction would summarise
start    = the context size of the conversation's first request, at most 0.4 × L
score    = clamp(1 − (summarised + context − start) / (K × L − start), 0, 1)     rounded to 2 decimals
```

A compaction leaves the score where it was: `context` moves into `summarised`, and the next request's compacted context (the summary) is added on top. With the defaults (L 250,000, K 4) a conversation that started at 60K scores 1 there and 0.9 at 150K. A conversation that has already spent four full contexts across its compactions scores 0 whatever its current context.

- `context` is `size.context_tokens`, or Pi's `context_usage.tokens` when there is no `size`. `compactions` is the current conversation's count, so a handoff's fresh conversation scores 1 again.
- **Start** (`conversation.start_tokens`). The system prompt, tools, instructions and first message fill part of the context before any work is done: about 53K for a Claude Code worker and 59K to 67K for most masters in this repository (2026-12-28). A handoff's fresh conversation carries them again, so they cost no health, and the budget still runs out at K × L. It is the first request in the transcript for Claude Code and Codex, and the first sample above 0 for Pi. The 0.4 cap keeps a huge first message, or a Pi conversation first seen when already long, from passing as free. The smallest start seen is kept and none is taken after a compaction, so the score never rises. A conversation whose first request was read before starts were recorded has none and scores as if it were 0. `score_reason`, `spent_tokens` and `budget_tokens` count the start.
- **Size at a compaction** (`conversation.summarised_tokens`, over `sized_compactions` of the `compactions`). The first figure that exists is used:
  1. Pi: `compactionEntry.tokensBefore` of `session_compact`, which the extension sends as `tokens_before`. Pi computes it from the context it is about to replace.
  2. The last context size recorded before the compaction: the latest transcript request for Claude Code and Codex (Codex's `last_token_usage.input_tokens`), or Pi's last `context_usage` sample. Claude Code does write `compactMetadata.preTokens` in a `compact_boundary` transcript entry, but only after `PostCompact` has run (observed: hook 01:57:57.360Z, entry 01:57:57.368Z), so the hook cannot read it. In that session the last recorded context was 112,084 against a `preTokens` of 114,047, 2% lower. The record can lag one hook behind, since Claude Code flushes its transcript after `Stop`. Codex's `PostCompact` and its rollout's `compacted` item carry no size.
  3. None known (a compaction right after another, before any request reported a size): the compaction counts as one full context, `L`, when the score is read. A record that predates `summarised_tokens` has `compactions` but no `sized_compactions`, so each of its compactions counts as `L` too. That is conservative: a session with 18 compactions reads as spent, which the new model says is right.
- The hand-off limit (L) and budget (K) are user settings, `context_limit_tokens` and `budget_contexts` in `<state root>/health-settings.json`, set in Settings (Models and Reasoning, Session health) through the daemon's `health.settings` mutation (`{context_limit_tokens?, budget_contexts?}`: either may be sent alone and the other keeps its saved value; it refuses a limit that is not positive, a budget that is not a whole number from 1 to 10, and a request with neither, and replies with both saved values). A missing, malformed or invalid value means 250,000 and 4. When the agent reports a window (Codex `size.context_window`, Pi `context_usage.context_window`), the limit is capped at 0.6 × that window, so a small window hands off before it fills; a larger window never raises it. The tracker snapshot's `health_limit_tokens` and `health_budget_contexts` carry the saved values (additive). A change applies at the next snapshot, because scores are computed at read time.
- With no context figure and no compaction (no request seen yet), the score fields are omitted. With compactions but no context figure, as right after a compaction, only `summarised` counts.
- `score_reason` says what to do. Handing off outranks compacting, since a compaction cannot help once the budget is gone. Contexts are spent ÷ L, rounded down to a tenth:
  - spent ≥ K × L: `hand off: 4.3 of 4 contexts spent`
  - spent ≥ 0.9 × K × L: `hand off soon: 3.7 of 4 contexts spent`
  - context ≥ L: `compact now: context 310K of 300K`
  - context ≥ 0.8 × L: `compact soon: context 245K of 300K`
  - otherwise: `1.5 of 4 contexts spent, context 150K of 300K` (just the first part when no context figure is known)
- `cache_cold` is true when `size.observed_at` is more than an hour old and `size.context_tokens` is at least 100,000: the prompt cache has probably expired, so the next turn re-reads the context uncached. It is separate from the score. Questmaster computes it, and the score, when it builds a status or tracker snapshot, not in hooks, so a flip appears at the next snapshot. The periodic clock refresh covers idle (`done` or `starting`) sessions.

## Backend contract

The optional `health` object is available in `qm session status <session-id>` and in the daemon's tracker rows. Each row carries its own measurements, including stopped sessions. Status and age are independent. Use the timestamps to calculate wall-clock age.

- `created_at` is the Questmaster manifest's creation time.
- `conversation.observed_since` marks when Questmaster began observing the current native conversation. `last_started_at` is the latest start or resume observed for it, when available.
- `compactions` and `automatic_compactions` are counts for that conversation. `last_compaction_at` and `last_automatic_compaction_at` are present once the corresponding event has been observed.
- `context_usage` is an optional Pi sample with `tokens`, `context_window`, and `observed_at`. `start_tokens` is the context size of the first request (see Health score), omitted when unknown. `summarised_tokens` and `sized_compactions` are the size of the context the compactions summarised and how many of the `compactions` that total covers (see Health score); both are omitted at zero.
- `score`, `score_reason`, `budget_tokens` (the whole budget, K × the limit used), `spent_tokens` (what the conversation has spent of it) and `cache_cold` sit beside `conversation`, not inside it. They are optional, computed at read time from the measurements (see Health score), and carry no thresholds or states. `qm session status` carries the same object.
- `size` is the optional transcript-based measurement for Claude Code and Codex: `requests`, `context_tokens`, `context_window`, `totals` (`input_tokens`, `output_tokens`, `cache_read_tokens`, `cache_write_tokens`; input excludes cached tokens) and `observed_at`, the time of the latest request. `context_tokens` and `context_window` are omitted when unknown. Totals count tokens, not money, and carry no thresholds.

A native resume keeps its conversation ID and observations. A fresh conversation has a new native ID, so the next observed start or first turn of a handoff starts new measurements under the same Questmaster ID. Clearing or switching the conversation in the harness can also change that identity. [Claude Code session starts](https://code.claude.com/docs/en/hooks#sessionstart) · [Codex session starts](https://learn.chatgpt.com/docs/hooks#sessionstart) · [Pi session starts](https://github.com/earendil-works/pi/blob/v1.6.1/packages/coding-agent/docs/extensions.md#session_start)

Counts begin as the updated hooks run. Existing sessions may need a resume to load the current hooks or Pi extension. When the conversation is unknown, the object carries the available creation time. Future clients can weigh age, automatic compaction recency, and available context usage when suggesting a handoff.
