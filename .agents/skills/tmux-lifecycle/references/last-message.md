# Latest assistant message

`PaneState.LastMessage` and `LastMessageAt` hold an agent's latest `say` or final `message` text, set in
`addChatEntryAt` (`cmd/hook.go`) for Claude, Codex and Pi alike. Thinking, tools and errors never set it (a Pi
`agent_end` error restores the previous value). The text is redacted, keeps its line breaks as `\n`, and is cut to
`state.LastMessageRunes` (32,000) runes with a `...` ending (`state.CapLastMessage`).

## Wire

- **Tracker rows** (and stopped rows) carry `last_message` `{text, at}` with the text cut to
  `state.LastMessagePreviewRunes` (1000) by `state.LastMessagePreview` when the row is built, so row payloads and snapshot
  churn do not grow with the stored text.
- **`last_message` request** (`internal/serve/last_message.go`): data `{session_id}`, reply data
  `{session_id, text?, at?}` with the stored full text. A session with a manifest and no text yet gets only `session_id`
  (`text` and `at` omitted). An unknown session (no manifest) fails with `error_code` `session_not_found`; a missing or
  malformed `session_id` fails without a code. An old daemon answers a client's `last_message` with its usual
  `unknown method` error. Fixtures: `last_message_*` in `internal/serve/testdata`. Additive: no `ServeProtocolVersion` bump.
