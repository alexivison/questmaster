# A master's conversation

The Battle Report's chat shows what the user said to a master and the agent's final reply of each turn. Nothing in the
feed carries it: it is kept apart, so no Worker Log filter, plate, narration, `last_message`, attention or
activity code (Go or Swift) can see it, and an old app is unaffected.

## Storage

- `<session state dir>/conversation.jsonl`, one `state.ConversationEntry` `{role: user|agent, text, at, queued?, taken_at?}` per line, with its
  own rotation (`state.ConversationLogMaxSize`, 1 MiB, one rolled `.1` file): a live and a rolled file always hold a
  maximal read.
- `state.RecordConversationAt` appends the line, then moves `PaneState.ConversationAt` forward (to the entry's time, or
  just past the last one for an older entry), under the state lock. It changes nothing else in the state, so a prompt never
  alters a plate, narration, `last_message` or attention time. `ResetHandoffActivity` keeps `ConversationAt`.
- `RecordConversationAt` unwraps a user entry's paste (an empty result is refused), and `ReadConversationAt` unwraps and
  drops by the same rules when it serves, so a line recorded with a wrapper or as a cross-session message before that
  shows clean or not at all. Agent entries are never touched.
- Text is redacted (`redactCredentials`), then cut by `state.CapConversationText` to `ConversationEntryRunes` (32,000: the
  `last_message` and `session.send` caps) with `...`. Line breaks are kept.

## Receipts (`state/conversation_receipt.go`, `cmd/hook_conversation_receipts.go`)

A user entry says whether the agent took the message. The file is append-only, so a late fact is its own line.

- A prompt that starts a turn on an idle agent is recorded with `taken_at` = `at`. A prompt that reaches an agent in the middle of a turn
  waits in the harness's queue and is recorded `queued: true` with no `taken_at`. "Mid-turn" is the pane state before the hook's own
  write (`agentWorking`: `working`); Pi's extension says it itself (below). The hook runs before Claude Code writes its queue line, so
  the state, not the transcript, tells queued apart at record time. Caveat: a prompt sent in the second between a turn's `Stop` and the
  dequeued turn's first hook sees `done` and is recorded taken a little early.
- `state.RecordConversationAt` keeps the queued, untaken entries in `PaneState.ConversationQueued` (`{at, sum}` where `sum` is
  `state.ConversationSum`, a hash of the words with spacing ignored; at most `ConversationQueuedMax` = 8, the oldest forgotten and left
  queued; not on the wire; `ResetHandoffActivity` clears it). An entry older than `ConversationQueuedTTL` (30 minutes) is dropped from
  the list (`LiveQueuedMessages`, on append and whenever a hook reads it) and stays queued in the file, never taken: a stuck entry
  stops costing reads. `state.ClearConversationQueued` empties the list when the conversation ends: a Claude or Codex `SessionStart`
  that is not a compaction's (`startup`, `resume`, `clear`) or `SessionEnd`, and a Pi `session_start` (not a reload) or
  `session_shutdown`. Every resolver reads this list first, so a hook with nothing live queued reads no file.
- `state.ResolveConversationQueued` writes `{role: user, receipt: taken|withdrawn, for: <entry's at>, at}` for each entry still in the list,
  removes it from the list, and moves `ConversationAt` (so a client reads again). `ReadConversationAt` folds the lines: `taken` sets
  `taken_at`; `withdrawn` drops the entry (the user pulled it back, so the agent will never see it; nothing is shown for it). A pause
  that hands a stopped message back to the user writes `withdrawn` for its entry too, taken or not (`state.WithdrawConversationAt`,
  `interrupt.md`). A receipt
  whose entry rolled away is ignored. An older reader skips a receipt line (it has no text).
- The signal, per harness. Only a real one sets `taken_at`:
  - **Claude**: the session transcript (`transcript_path`), read by every hook of a master while something live is queued
    (`resolveClaudeQueued`): one read of its last 1 MiB (`transcriptTailRead`), no growth. The `queue-operation` lines are replayed
    as Claude Code's FIFO queue (`claudeReceipts`): `enqueue` pushes (content = the text), `remove` deletes the first message with the
    same words, `dequeue` (no content) pops the head, `popAll` (the user pulled the queue back with Up) empties it. An entry is matched to
    its enqueue line by text sum and time, from 0.5 s before to 10 s after the moment the hook recorded it, each line once, and is
    resolved only by the event that takes that message: a `dequeue` of an earlier message (a worker's) leaves it queued. The replay sees only the tail, so a `dequeue` or `popAll` counts only if the tail is the whole file or its first queue line is older than the entry by 0.5 s, and no `dequeue` found the replayed queue empty (it popped a message the tail never saw); else the entry stays pending (a `remove` names its words, so it is safe). Taken: a
    `remove` with `reason` `absorbed_mid_turn` or `delivered_to_agent`, or a `dequeue`; withdrawn: `popAll`; a `remove` with any other
    reason is no take, so the entry waits and expires. Only an entry with no enqueue line in the tail is looked up among the `user`
    lines (decoded only then, since every tool result is one): a line with its words, no earlier than 0.5 s before the entry, ran
    directly (the state was stale): taken at that line. No hook fires on any queue line, and `UserPromptSubmit` fires once, at queue
    time, never again at dequeue (verified live on 2026-12-09).
  - **Codex**: the rollout's user message (`resolveCodexQueued`, the same 1 MiB tail): an `item_completed` event whose item is a
    `UserMessage`, or a `user_message` event, with the words of a queued entry and a time no earlier than 0.5 s before the entry (an
    earlier message with the same words is not it). Not verified live (the Codex login was revoked on the development machine);
    covered by fixtures. A harness that records no entry for steered input has nothing to resolve.
  - **Pi**: the extension reports a card that reaches Pi while it is running or compacting as `message_queued` (`prompt_text` = the card's
    text; the entry is recorded queued, which also records a steered message that `before_agent_start` never sees), and `message_taken` when
    Pi starts the card's message (`message_start`). A card that starts a run on an idle agent sends neither: `before_agent_start` records it
    taken. A card already reported queued that then starts a run (held through a compaction, the agent idle after) sends
    `before_agent_start` with `card_waiting: true`, which records no second entry; its `message_taken` follows. A waiting card Pi
    refuses, or one still waiting when the session ends or reloads, is reported `message_dropped`: resolved withdrawn, so the bubble
    does not say queued for ever. All three are no-state events: they end no compaction.

## Recording (`cmd/hook_conversation.go`)

One path for Claude, Codex and Pi, run after the hook's own state write (like the title), through `HookRunner.RecordConversation`
(nil records nothing). Only a managed agent session that is not a worker records; sub-agents never do.

- User: Claude and Codex `UserPromptSubmit` (`working`), Pi `before_agent_start`. The Pi extension sends the prompt as typed
  in `prompt_text` (`prompt` stays its flattened 180-character line; an extension without `prompt_text` falls back to it).
- Agent: Claude and Codex `Stop` (`done`) `last_assistant_message` (or the transcript tail), Pi `agent_settled`
  text, unless the run aborted or errored. Pi's text is the extension's `capChatText` cut (3 paragraphs, 1,500 characters),
  as for its `last_message`.
- A prompt counts as the user's only if `conversation.Classify` says so (`internal/conversation`, the one classifier). It
  drops `[FROM:]`, `[MASTER:]`, `[WORKER…]`, `[PR …]` text, the relay-file pointers (`Message available at`, `Worker report
  available at`, `Read and follow the instructions in`) and `<task-notification>`. Each generator's package tests assert its
  output classifies as automated (`message`, `workeralert`, `prstatus`): add one for any new text Questmaster types into an agent.
- Claude Code wraps what it hands the `UserPromptSubmit` hook in tags, and `internal/conversation` looks through both. A
  bracketed paste (the app's send field pastes into a Claude TUI) arrives as `<pasted_content id="X">`, a newline, the
  text, a newline, `</pasted_content id="X">` (the closing tag repeats the id), whole or beside the user's own typed text.
  `conversation.UnwrapPaste` replaces each matching pair with its trimmed inner text and leaves an unmatched or malformed
  tag alone; `Classify` classifies the unwrapped text, so a Questmaster tag inside a paste is still automated. A message
  from another session (a worker report, a peer message, an alert) arrives as `<cross-session-message from-name="…">`
  … `</cross-session-message>`: `conversation.IsCrossSessionMessage` makes `Classify` call it automated whatever it
  holds, tagged or not, since it is never what the user typed.
- The user's own long or multi-line send reaches a Codex or Pi TUI as `My message is in <file>` (`conversation.UserPointer`).
  The hook reads that file (`conversation.ReadPointerFile`: absolute, a regular file named `qm-relay-*.md`, at most
  256 KiB) and records its text, so there is one source and no send-time copy. A missing file records nothing.
- A handoff note typed as a new master's first prompt is skipped: the manifest's `handoff_note_submitted` equals the launch
  ID and the state's `HandoffTurn` is not yet that ID (read before the state write that sets it).
- Not told apart, so recorded as the user's: text a harness injects with no Questmaster tag (a scheduled `/loop` prompt).

## Wire (additive, no protocol bump)

- Tracker rows (and stopped rows) carry `conversation_at` (RFC3339), omitted when none. It moves with every entry: a client
  reads again when it changes, and when the dock switches session.
- `conversation` request (`internal/serve/conversation.go`): data `{session_id, limit?}`, reply `{session_id, entries:
  [{role, text, at, queued?, taken_at?}], truncated?}`, oldest first. A user row's `queued` (true when omitted false) and `taken_at` are the
  receipts above; neither is an entry no harness showed taken (a daemon before receipts, or a steered input nothing observed): no claim. `limit` defaults to 20 and is capped at 50 (`state.Conversation…Entries`);
  the text totals at most 64,000 runes (`state.ConversationMaxRunes`), older entries dropping first and the newest always
  whole. `truncated` says entries were left out. No entries yet is `entries: []`. An unknown session fails with `error_code`
  `session_not_found`; a bad or negative `limit` fails without a code. The read goes backward from the end of the live file, then the
  rolled one, in 64 KiB blocks, and stops once the window is full and the earliest line read falls outside it (a long log costs what
  the window does). A receipt is appended after its entry, so the backward read has met it before the entry: it keeps the receipts
  and folds each into its entry. A receipt written before its entry, or an entry stamped older than a line more than one window
  later, is not looked for. A line over 196,096 bytes is skipped. An old daemon answers `unknown method`. Fixtures:
  `conversation_*` in `internal/serve/testdata`. Swift: `ConversationPayload`, `ConversationRequest`,
  `DashboardConversationCache` (`app/Sources/Core/Dashboard/DashboardConversation.swift`).
