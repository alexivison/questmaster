# Headless Codex thinking

Read this before changing `thinking.go`, the Codex summary setting or the thinking recorder.
A headless Codex worker's reasoning summaries become `thinking` feed entries
(`workerfeed.KindThinking`). Their storage, caps and path to the app are the same as Pi's and
Claude's (`references/headless-pi.md`); this file covers the Codex side.

- **Setting.** A headless launch sets `model_reasoning_summary="auto"`
  (`internal/agent/codex.go`), so the launch asks for summaries instead of leaving Codex's
  default in place. A master and a TUI worker keep their own Codex configuration. A model
  that returns no summary records nothing.
- **Opt-in.** `item/reasoning/summaryTextDelta` is read, not opted out: a completed item may
  carry its summary only in its deltas. `item/reasoning/summaryPartAdded` and
  `item/reasoning/textDelta` (raw reasoning text) stay opted out, so raw reasoning content is
  never read (`optOutNotifications` in `internal/codexnative/headless.go`).
- **Source.** A completed `reasoning` item's summary parts are trimmed, empties dropped and
  joined by a blank line. When none remain, the deltas it streamed are assembled the same way,
  by part index. Either text is capped at 8 KiB (`maxThinkingBytes`; the streamed deltas stop
  at that total). A turn's completion drops deltas that item never completed.
- **Writer.** The read loop only queues each summary (`thinkingLog`: FIFO, 64 deep). It waits
  only while the queue is full, so none is dropped. A writer goroutine records each one through
  `cmd`'s recorder (`thinkingRecorder`: credentials redacted, then `workerfeed.RecordChatEntryAt`),
  one state write per entry. At exit it records what is still queued, for at most 5 s. A turn's
  end does not wait for the writer, and a summary queued after the writer has stopped is dropped.
- **Tests.** Fixture tests only: `internal/codexnative/fakecodex` scripts the app-server.
  Codex cannot be run live here until about 2027-01-01, so these shapes are unchecked against a
  live Codex.
