# Events a headless Claude launcher reads

Claude's `result` line does not lead with `type`: the
usage blocks come first and `type` sits past byte 1000, so the launcher holds any
line that is not type-first (up to 1 MiB) and decodes its `type`. The events that
do lead with `type` (`system/init`, `control_request` with `can_use_tool`,
`control_response`, `session_state_changed`) are told
apart by the first 256 bytes. `internal/claudeheadless/testdata` holds real lines;
fixtures for these events must keep Claude's real key order. The launcher starts
Claude with `CLAUDE_CODE_EMIT_SESSION_STATE_EVENTS=1` for `session_state_changed`
(`running`, `idle`, `requires_action`; `idle` only once the queue has drained). A
result ends the turn: a stop waiting on it goes on.
