---
name: questmaster-write-memory
description: >-
  Use when the user asks to read, add to or change a project's Questmaster memory
  note, the local Markdown that new agent sessions in that project receive, or says
  yes to adding a fact you suggested for it. Show the note first, keep the user's
  existing text, write the full note with `questmaster memory edit --file -`, and
  confirm the save. Not for task logs, scratch notes, secrets, or repository docs
  such as AGENTS.md.
---

# Read or change the Questmaster memory note

Use this skill when the user asks to read, add to or change the project memory note, or says
yes to a fact you suggested for it. The note lives on this machine, outside the repository.
Agent sessions in the project receive it in their system prompt, so keep it to guidance every
session should follow.

Write to the note only when the user asks, or says yes to a suggestion of yours.

## Ranking

Sources rank in this order, highest first: what the user says in the conversation, the repository's
own rules (such as AGENTS.md or CLAUDE.md), this note, the user's global instruction files, and
memories you saved yourself. Safety rules in the global files hold whatever the note says.
Repository rules usually win over memories. The note wins over your own memory without asking:
correct or delete your memory and say so. On a clash between the note and a repository rule, name both
sources and ask the user which holds. When the user settles a clash, offer to record the answer in
the note, and write it only on their yes.

## What belongs

- The user's preferences for how work is done in this project.
- Project context that the repository does not hold.
- Dated decisions, with the reason.
- Gotchas that cost time, and how to avoid them.

## What does not belong

- Repository content: code structure, past fixes, git history, or anything the repository's own
  instruction files already say.
- Task logs, scratch notes, and progress on the current task.
- Model or reasoning-effort choices. Those live in Settings.
- Secrets, such as tokens, passwords, keys or account details.

## Read

- Run `questmaster memory show --text`. It prints the raw note, and empty output means the note is empty.
- Check `enabled` in `questmaster memory show`, the JSON form without `--text`. When it is false, memory is off for this project: do not use the note as context unless the user asks. Reads and edits on request still work.
- Add `--project <path>` when the work is about another project. Without it, the current
  directory's project is used. The path must lie inside a git repository or an added project folder.

## Change

1. Read the note first, as above.
2. Write the full new note to stdin with `questmaster memory edit --file -`, using the same
   `--project` as the read. The save replaces the whole note, so the input must hold everything
   that should stay. An empty input clears the note, so send one only when the user asks to clear it.
3. Keep the user's existing text. Add to it rather than rewriting it, and change existing wording
   only when the user asks.
4. Right before saving, read the note again. If it changed since your first read, merge that change
   into your text, because the save overwrites what is stored.
5. Run `questmaster memory show --text` again and confirm the new text is there.

```sh
questmaster memory edit --file - <<'MEMORY'
<the whole note: existing text unchanged, new line added under its heading>
MEMORY
```

If a save is rejected, the stored note is unchanged. Report the reason to the user.

## Limits

- Plain Markdown in UTF-8, at most 8 KiB (8192 bytes).
- Tabs and line breaks are the only control characters.
- If an addition would pass the cap, ask the user what to trim. Do not drop text on your own.

## Layout

The layout is a suggestion. Keep the headings the user already uses. For an empty note, start from:

```markdown
## Preferences
- How the user wants work done here.

## Project context
- Facts that are not in the repository.

## Decisions
- YYYY-MM-DD: What was decided, and why.

## Gotchas
- A trap that cost time, and how to avoid it.
```

Write one fact per bullet, and date any fact that can go stale.

## Timing and switches

- A new conversation, such as a fresh launch or a handoff, gets the current note at once, while
  memory is on.
- On Claude and Codex, a Continue or restart resumes the recorded conversation, so an edit reaches
  that conversation only after it is compacted.
- On Pi, a changed note is sent as a labelled update, and the earlier text stays in the prompt
  until compaction.
- `questmaster memory enable` and `questmaster memory disable` set a project's switch. Add
  `--global` to set it for every project. Change the switches only when the user asks.
- The note reaches launches only while both switches are on. Editing and showing work either way,
  so when memory is off, tell the user the note will not reach sessions until it is turned on.
