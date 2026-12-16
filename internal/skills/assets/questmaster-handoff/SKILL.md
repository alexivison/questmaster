---
name: questmaster-handoff
description: >-
  Use when the user asks to hand off a Questmaster master and its workers, or
  only some of its workers, to fresh agent conversations under their existing
  Questmaster session IDs. Not for resuming an existing agent conversation.
---

# Hand off a Questmaster session

Run this workflow from the outgoing master when the user requests the handoff.
To refresh only some workers (a long-running one with a heavy context, say) and
keep the master and the other workers running, use the worker-only form in
step 3.

1. Run `questmaster worker ls` to get the registered workers and their states.
   Ask each live worker for its task, working directory, branch or changes,
   checks, and next step. Ask them to finish their current turn and pause
   after reporting. Use the Worker Log and worktrees to verify gaps in the
   reports. Resolve missing context and open questions before queuing.
2. Write a JSON object mapping Questmaster session IDs to plain-text startup
   notes. Include the master and every live worker (for a worker-only handoff,
   only the workers to hand off, never the master). A note carries only the
   state of the session it hands off, in these fields:

   Master note:
   - `Goal:` the user's goal in one or two lines.
   - `Decisions:` choices settled with the user this session, not rules from
     instructions.
   - `Workers:` per worker: id, one-line assignment, state, PR, anything the
     master owes it.
   - `Waiting on user:` open questions, or "none".
   - `Next action:` the first thing to do.

   Worker note:
   - `Assignment:` one line.
   - `Status`, `Head`, `Checks`, `Not verified`: as in the worker report
     shape, at handoff time.
   - `Next action:` the next safe step.
   - `Gotchas:` non-obvious facts learned this session (a flaky test, a
     misleading command).

   Leave out voice, instructions, repository rules and Questmaster mechanics:
   the fresh session loads them itself. Include a stopped worker when you have
   enough context to seed its next Continue. Keep the bundle in a private
   temporary file outside the worktree or pass it on stdin.
3. Run `questmaster session handoff --notes-file <file>` as your last action. Use
   `--notes-file -` for stdin. On `queued`, tell the user the handoff has been
   queued and finish your turn so the daemon can start. Use
   `questmaster session handoff --status` to inspect a pending or completed handoff.
   For a failed request, check the per-session errors before preparing a new
   bundle.

   To hand off only some workers, run
   `questmaster session handoff --workers --notes-file <file>` with notes for those
   workers alone. A note for the master is refused, and workers left out are
   untouched. Each named worker keeps its session ID, working directory and PR
   watches. Only the named workers are held while the handoff is pending: you
   and the other workers keep messaging and working, so you need not end your
   turn. A master has one pending handoff at a time. `--status` shows
   `"workers_only": true` for this kind.
