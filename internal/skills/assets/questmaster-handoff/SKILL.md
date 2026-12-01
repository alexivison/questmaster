---
name: questmaster-handoff
description: >-
  Use when the user asks to hand off a Questmaster master and its workers to
  fresh agent conversations under their existing Questmaster session IDs.
  Not for resuming an existing agent conversation.
---

# Hand off a Questmaster session

Run this workflow from the outgoing master when the user requests the handoff.

1. Run `questmaster workers` to get the registered workers and their states.
   Ask each live worker for its task, working directory, branch or changes,
   checks, and next step. Ask them to finish their current turn and pause
   after reporting. Use the Worker Log and worktrees to verify gaps in the
   reports. Resolve missing context and open questions before queuing.
2. Write a JSON object mapping Questmaster session IDs to plain-text startup
   notes. Include the master and every live worker. The master note should
   capture the user goal, decisions, assignments, and pending PR or review
   work. Each worker note should carry its own assignment, checkpoint, and
   next safe action. Include a stopped worker when you have enough context
   to seed its next Continue. Keep the bundle in a private temporary file
   outside the worktree or pass it on stdin.
3. Run `questmaster handoff --notes-file <file>` as your last action. Use
   `--notes-file -` for stdin. On `queued`, tell the user the handoff has been
   queued and finish your turn so the daemon can start. Use
   `questmaster handoff --status` to inspect a pending or completed handoff.
   For a failed request, check the per-session errors before preparing a new
   bundle.
