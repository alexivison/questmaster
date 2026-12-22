# Compaction overlay

A compaction is an **overlay on the agent pane**, not a `State` value: `PaneState.CompactingSince` and
`CompactingTrigger` (`state.CompactTrigger`: `manual`, or `auto` for Claude/Codex `auto` and Pi `threshold` and
`overflow`). `State`, activity, `LastEvent` and `Seq` are never touched by a compaction, so the plate falls back to what
it was. Code: `cmd/hook_compact.go`. The end of a compaction is counted for session health apart from this
(`handlePostCompact`, [session health](../../../../docs/session-health-research.md)).

## Start events

| Harness | Hook | Action | Trigger |
| --- | --- | --- | --- |
| Claude Code | `PreCompact` | `compacting` | `trigger` |
| Codex 0.172 | `PreCompact` (hook key `pre_compact`, same trust hash shape as the other events) | `compacting` | `trigger` |
| Pi | extension `session_before_compact` | `compacting` | `compaction_reason` |

Codex's payload (`pre-compact.command.input`, rust-v0.172.0) is `session_id`, `turn_id`, `transcript_path`, `cwd`, `model`,
`trigger` `manual|auto`, and `agent_id` for a sub-agent. A sub-agent's compaction is ignored. A start for a pane that
does not exist, belongs to another harness or has stopped is dropped. A start while one is open closes the first as `ended`.

## What clears it

`trackCompaction` wraps every state write that goes through `HookRunner.updateAndLog`, the Pi batch and the
launcher's `recordWorkerFailure`, so the rule is in one place (`compactionOutcome`):

- `compacted` (Claude/Codex `PostCompact`, Pi `session_compact`) and a `SessionStart` with `source: "compact"` (sent only
  after a compaction; the hook marks its event `fields.source`): closes it as `compacted`.
- `compact_failed` (Pi `session_compact_failed`, which covers cancels): closes it as `failed`.
- Any other event of the agent itself closes it as `ended`: tool start/end, `UserPromptSubmit`, `Stop`, an interrupt, a
  failed turn, a notification or permission request, `SessionEnd`, a session start that is not a compaction's, the launcher's failure write, Pi's turn and
  run events. Claude and Codex have no hook for a failed compaction, so a failed or Esc-cancelled compaction can only end this way.
- These do **not** clear it: `say`, `thinking`, `progress` (the agent's last words or an async display hook can land
  during a compaction), sub-agent start/stop and any event carrying `agent_id` (background agents run through it), and
  Codex's internal `rollout` bookkeeping event.
- An event stamped before `CompactingSince` (a hook that reached the lock late) leaves it open.
- A fresh launch (`SeedAgentStartingAt`) or `ResetBlockedAgent` clears the fields without a feed entry.

## Wire

Tracker row, `qm session status` and `qm worker ls` entry: `"compacting": {"since": RFC3339, "trigger": "manual"|"auto"}`, omitted when
not compacting and for a stopped session (`sessionactivity.Result.Compacting`). Additive, no `ServeProtocolVersion` bump.

Feed kind `compact` (`workerfeed.KindCompact`), two entries per compaction, `reason` the trigger:

- `text` `compacting` at the start;
- `text` `compacted` (the harness said it finished), `failed` (Pi said it failed or was cancelled) or `ended` (a later event
  showed it was over and nothing said how it went: no success claimed) at the end. `duration_ms` is set on `compacted` and
  `failed` only: on `ended` the later event may come long after the compaction.

`qm session read` and `qm worker log` render `[Compact] Compacted (auto, 12.3s)`.

## Installs

The Claude and Codex hook installers are driven by `claudeEvents` and `codexEvents`, so an install made before
`PreCompact` reads `Outdated` in `hooks status`. Nothing runs `hooks install` for them at launch: the user runs
`questmaster hooks install` once (idempotent). Pi's extension is rewritten at every Pi launch.
