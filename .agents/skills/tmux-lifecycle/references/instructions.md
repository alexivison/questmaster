# Instructions

Detail behind the AGENTS.md bullet. When this file and the live code disagree, trust the code.

**Instructions** are the user's local Markdown for the agents Questmaster launches: how they want work
done, and facts about a project that the repository does not hold. Questmaster's mechanics (CLI usage,
message tags, alerts, polling ban, PR watch, quests, artifacts, the worker guard) stay in
`internal/agent/prompts/{master,worker}.md` and the shared guides, and are not editable. Project
memory, the earlier per-project note, is now the shared slot of a project's instructions; there are no
memory switches.

- **Slots and storage** (`state.InstructionsStore`): four slots. The general scope has three,
  `<state root>/instructions/<audience>.md`, the audience `shared` (every role), `master` or `worker`.
  A project has one, for both roles: `<state root>/instructions/<project key>/shared.md` with
  `project.json` beside it naming the project. It is addressed as the `shared` audience with a
  project, and every store method, the CLI and the socket refuse `master` or `worker` with a project
  (`state.ParseInstructionSlot`, `ErrInstructionsProjectSlot`: "a project has one instructions slot,
  for both roles"). Each text is capped at
  8 KiB, UTF-8 with tabs and line breaks as the only control characters; writes are atomic and
  private, under a flock per directory. Only the general `master` and `worker` slots have a default
  (`prompts/instruction_defaults/{master,worker}.md`, `agent.DefaultInstructions`,
  `state.DefaultedInstructionSlot`): a missing file means the default, a saved file replaces it
  entirely, and a saved blank file means nothing. Every other slot is empty when its file is missing,
  and blank text removes its file. Reset removes the file. An empty slot is the off switch.
- **Prompt order** (`systemPromptForRole`): the role's mechanics, the instructions block
  (`instructions.md` framing, then the non-empty slots, each in its own tag: `<general-shared-instructions>`,
  `<general-master-instructions>` or `<general-worker-instructions>`, then `<project-instructions>`),
  the master's class voice, the
  worker's parent brief. The framing is present even when every slot is empty: it carries the guide
  (`questmaster instructions show`, the `questmaster-write-instructions` skill), the cross-source order
  (the user's messages, repository rules, instructions, the user's global instruction files, the
  agent's own memory, with the global safety rules over instructions), and the clash rules. It gives no
  ranking between slots: a clash is settled by what the text says, else by asking the user. Agents
  change instructions only on the user's ask or yes. Shells get nothing. `CmdOpts.Instructions` is
  filled by `Service.instructionsFor` in Start and Continue (restart, handoff and the TUI jump build it
  the same way); an unreadable file is logged and skipped (a general role slot falls back to its
  default), never a failed launch. Every harness, headless or not, goes through `systemPromptForRole`.
- **Continue and compaction.** A fresh launch picks up changed instructions. Continue and restart
  resume the recorded conversation instead: Claude and Codex keep the instructions they recorded until
  compaction. Questmaster has no Pi-side code for a change: instructions ride in the same
  `--append-system-prompt` value, so a resumed Pi session follows whatever Pi does with a changed one
  (a labelled update). Compaction keeps them on Codex and Pi by source, and on Claude by its binary;
  Claude is not yet live-tested.
- **CLI** `questmaster instructions show|edit|reset`, with `--global [--audience shared|master|worker]`
  for the general scope, otherwise `--project <path>` or the current directory's project, whose one
  slot is the shared one (`--audience master|worker` with a project is an error). `show` prints
  JSON (`audience`, `scope`, `project_*`, `text`, `exists`, `default`, `bytes`, `limit_bytes`) or
  `--text`; a general `master` or `worker` slot with no file shows the default with `default: true`.
  `edit` opens `$VISUAL`, then `$EDITOR`, then `vi` on a private copy (a general master or worker slot
  with no file starts from the default) and saves when the editor exits; `--file <path|->` replaces
  without an editor, for scripts and agents.
- **Socket** (`ServeProtocolVersion` 4): `instructions.edit {audience, project_id?, session_id}`
  opens a window named `instructions` in the attached session (a master, a worker or a plain shell, in
  any project) running the same edit in an interactive shell (`$SHELL -i`, or `/bin/sh` when `SHELL` is
  unset, so `EDITOR` and `VISUAL` exported in `.zshrc` or `.bashrc` are seen), and replies
  `{audience, project_id?, session_id, window_id}`; no `project_id` edits the general slot.
  `instructions.reset {audience, project_id?}` removes the file and replies `{audience, project_id?}`.
  Both refuse an unknown audience or project (and `edit` an unknown session).
  `instructions.read {audience, project_id?}` replies `{audience, project_id?, text, exists, default,
  rev, bytes, limit_bytes}`: `default` is true when `text` is the built-in default (a general master or
  worker slot with no file), `bytes` is the text's length. An oversized or non-text file is an error.
  `instructions.write {audience, project_id?, text, base_rev}` replies `{audience, project_id?, rev}`;
  `text` and `base_rev` are both required. It runs the CLI's checks (8 KiB, UTF-8, tabs and line breaks
  only; blank text clears a slot without a default) and refuses with error code `instructions_conflict`
  when the file's rev is not `base_rev` (`""` means the file did not exist), the check and write both
  under the directory lock (`InstructionsStore.WriteIfRev`). The other codes are
  `instructions_too_large` and `instructions_invalid`; the response envelope carries the code in an
  optional `error_code` beside `error` (additive). A rev is the first 8 bytes of the SHA-256 of the
  file's bytes in hex (16 digits), `""` with no file; `read`, `write` and the snapshot share
  `state.InstructionsRevOf`. The snapshot's top-level `instructions` (general) and each project row's
  `instructions` are `{shared?, master?, worker?: true}`: the slots with a file (customized, for a
  general master or worker slot; a project row only ever carries `shared`), omitted when none. Beside them, `instructions_revs` is
  `{shared?, master?, worker?: "<rev>"}` for the same slots, so a client sees a content edit, not just
  a new file. The rebuild keeps a rev cache keyed on size, mtime and inode (`InstructionsStore.Rev`),
  so only a changed file is read again. The file watcher covers `instructions/` and its project folders.
- **Migration** (`state.MigrateMemory`, called when the CLI opens the live state root): the old
  `memory/<project key>/note.md` moves to `instructions/<key>/shared.md` with its `project.json`, unless
  that file already exists (the old note then stays, and the log says so). `memory/settings.json` is
  dropped, and the old directories are removed once empty. It is idempotent, logs each move to stderr,
  and a failure is a warning, never a failed command.
- **App editors** (Settings > Instructions, and a project's page for its one "Shared" slot, under an Instructions group): each slot shows
  its text in a multi-line field. Decisions are `InstructionsEditorState` in Core (loaded text and rev, unsaved text, conflict,
  limit, which buttons show); `InstructionsEditorStore` in the App target sends `instructions.read` and `instructions.write`
  and is held by the Settings presenter, so unsaved text survives closing Settings while the app runs. A changed snapshot rev
  refreshes a clean field and raises a conflict over unsaved text; a write refused with `instructions_conflict` does the same.
  The mutation client carries the envelope's `error_code` as `ServeClientError.coded`, and a write's `text` and `base_rev` go
  as `ServeMutationRequest.verbatim`, which is never trimmed.
- **Unsaved drafts** (`InstructionsDrafts` in Core, over the store's states): a slot is dirty when its text differs from its file,
  a conflicted one included. A gold dot shows on the Instructions tab while a general slot is dirty, on the Projects tab while
  any project's is, and on that project's row. Quitting with a dirty slot raises "Unsaved instructions" (Cancel, Discard, Save
  all; `AppDelegate.applicationShouldTerminate` answers `.terminateLater` and replies when it is decided). A signal (SIGINT,
  SIGTERM) quits without asking, and so does a quit with no window on screen (`QuitGate`); a hidden or minimised window is brought
  forward first. Closing the shell window quits too, so `windowShouldClose` runs the same prompt and returns false: Cancel keeps
  the window, Discard or a good Save all closes it.
  Save all sends a write for each slot that `canSave`, waits for every reply, then quits if nothing is dirty. Otherwise the quit
  is cancelled and Settings opens on the first slot still dirty (general Shared, Master, Worker, then projects in tracker order);
  a conflicted, over-limit or invalid slot is never sent.
