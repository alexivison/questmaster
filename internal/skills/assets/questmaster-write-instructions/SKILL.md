---
name: questmaster-write-instructions
description: >-
  Use when the user asks to read, add to or change their Questmaster instructions
  (the local guidance new master and worker sessions receive: how they want work
  done and facts about a project the repository does not hold), or says yes to an
  instruction you suggested. Show the current text first, keep the user's existing
  text, write the full text with `questmaster instructions edit --file -`, and
  confirm the save. Not for Questmaster CLI mechanics, task logs, secrets, or
  repository docs such as AGENTS.md.
---

# Read or change the Questmaster instructions

Instructions are the user's local text for the agents Questmaster launches: how they want work done,
and facts about a project that the repository does not hold. They live on this machine, outside the
repository. A fresh master or worker session receives them in its system prompt; shells do not.

Write instructions only when the user asks, or says yes to a suggestion of yours. When you learn a
durable preference or project fact that the repository does not hold, suggest adding it, and write
nothing until the user says yes.

## Slots

There are four slots: three general ones and one per project.

- General (`--global`) applies in every project, and has three audiences (`--audience`): `shared`
  (the default) is read by every role; `master` and `worker` are read by that role only.
- A project (`--project <path>`, or the current directory's project when both flags are left out)
  has one slot, for both roles. It is the shared slot: `--audience master` or `worker` with a
  project is an error.
- A launch carries them in this order: general shared, general for the role, then the project's.
  Nothing outranks anything else. If two slots clash, the text itself must say which holds ("In this
  project, this replaces the general rule about worktrees"); when it does not, the agent asks the
  user.
- The general master and worker slots start from a built-in default, and a saved text replaces the
  default entirely, so keep the parts the user still wants. Every other slot starts empty. An empty
  slot is how instructions are switched off; there is no other switch.
- Pick the slot from what the user says. A fact or preference about "this repo", for every role, is
  the project's slot. How masters coordinate goes in general master, how workers do their task in
  general worker. "Always" is general shared. When it is unclear, ask.

## What belongs

- Preferences and policy: how the user wants work done, when to delegate and when to work directly,
  review and integration expectations, worktree habits, how much a worker decides alone.
- Project facts the repository does not hold: where something lives, a convention not written down,
  a decision with its date and reason.

## What does not belong

- Questmaster mechanics, which are fixed in code: CLI usage, message tags such as `[WORKER:<id>]`,
  alerts, the no-polling rule, PR watching, the worker guard, quests and artifacts.
- Rule numbers, role identity, or anything that restates the system prompt.
- Model or reasoning-effort choices. Those live in Settings.
- Anything the repository already records (code structure, past fixes, git history, AGENTS.md).
- Task logs, scratch notes, and secrets such as tokens, passwords or keys.
- Employer or internal names, ticket IDs or contacts in a personal repository.

## Read

- `questmaster instructions show [--global [--audience <a>] | --project <path>] --text` prints the
  slot's text. The JSON form, without `--text`, also says whether it is the built-in default
  (`default: true`) or a saved file (`exists: true`).
- Empty output means the slot has no text.

## Change

1. Read the current text first, as above, with the same flags.
2. Write the full new text to stdin with `questmaster instructions edit ... --file -`. The save
   replaces the whole slot, so the input must hold everything that should stay.
3. Keep the user's existing text. Add to it rather than rewriting it, and change existing wording
   only when the user asks. For a general master or worker slot that still reads as the default,
   start from the default text the read printed.
4. Right before saving, read again. If the text changed since your first read, merge that change
   into yours, because the save overwrites what is stored.
5. Read once more and confirm the new text is there.

```sh
questmaster instructions edit --project /path/to/project --file - <<'INSTRUCTIONS'
<the whole text: existing text unchanged, new line added>
INSTRUCTIONS
```

If a save is rejected, the stored text is unchanged. Report the reason to the user.

## Reset

`questmaster instructions reset [--global [--audience <a>] | --project <path>]` removes the saved
file. A general master or worker slot returns to its built-in default; any other slot becomes empty.
Reset only when the user asks. Blank text sent to `edit` clears a project or general shared slot the
same way; for a general master or worker slot it is saved as an empty text that replaces the default, so
send one only when the user asks for no instructions there.

## Limits

- Plain text or Markdown in UTF-8, at most 8 KiB (8192 bytes) per slot.
- Tabs and line breaks are the only control characters.
- If an addition would pass the cap, ask the user what to trim. Do not drop text on your own.

## Timing

- A new conversation, such as a fresh launch, gets the current instructions at once.
- A Continue or restart resumes the recorded conversation: on Claude and Codex it keeps the
  instructions it recorded until it is compacted, and Pi shows a changed text as a labelled update.
  Tell the user a running session may not see the change until then.
