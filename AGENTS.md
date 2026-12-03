# AGENTS.md

Working guide for coding agents in this repo: orientation and guardrails, not a
straitjacket. When this file and the live code disagree, trust the code. Keep this
file, and the skill reference that describes a thing, accurate when you change it.
Detail lives in project skills: read the file the "Skills index" row names first.

## Workflow

- Keep `internal/agent/prompts/` focused on Questmaster role identity, session
  mechanics, and CLI behavior. The shared master prompt may suggest using
  Questmaster workers. User and project instructions set delegation policy,
  reviewer cadence, model preferences, and general practices.
- Master launches alone get the shared voice rules and mapped archetype from
  `internal/agent/prompts/`. Claude and Pi append the voice, and Codex passes it
  through `developer_instructions`. Reclassing takes effect at the next fresh
  launch. A Continue or restart that resumes a recorded Claude or Codex
  conversation keeps the voice it recorded until that conversation is compacted.
  Pi applies a new voice on Continue as a labelled update, and the superseded
  text stays in the prompt until compaction. Each archetype sets its own degree
  of older diction, formality and theatre.
- Branch from a freshly fetched `origin/main` (`git fetch origin`, then
  `git worktree add <path> -b <branch> origin/main`), never from a local `main`:
  it can be stale or still on a history `main` has since rewritten, and a PR
  cut from it drags that old history along. Before opening a PR, check that
  `git log origin/main..HEAD` lists only its own commits. App work and backend
  work both ship as PRs **direct to `main`** (there is no long-lived integration
  branch). Open **draft** PRs by default. Prefer separate PRs for backend vs app
  when the change is separable.
- Do file edits inside a **dedicated git worktree** so concurrent sessions don't
  trample each other.
- **Do not drive the GUI via AppleScript/`osascript`/synthetic keystrokes** — it
  trips endpoint security here. Verify app changes via `swift build` + the logic
  tests; leave interactive GUI verification to the human.

## Hard rules

- **Always pass `-buildvcs=false` to `go build`.** A bare `go build` exits 128 here
  (a broken `~/.git`), in CI and locally.
- **Agents never run `build-app.sh` or `install-app.sh` against the real install.** A
  test run uses a temporary `--install-path`, `HOME` and `QUESTMASTER_STATE_ROOT` with
  `--isolated` (the installer refuses a mix). Merging backend changes to `main` does
  not make them live in the app until the bundle is rebuilt: the app ships its own `qm`.
- **Commands run for or by a dev session use `$QUESTMASTER_BIN`** (or the dev shim
  directory first on `PATH`), never the installed `questmaster`/`qm`. A shell that
  carries the real install's `QUESTMASTER_BIN` passes it to the panes it creates:
  unset it before running a dev `qm` by hand.
- **Every tmux call names its server and its session exactly.** New sessions use
  `tmux.DefaultServer()` (`-L questmaster`, or the validated development label);
  existing sessions use the `tmux_server` in their manifest through `tmuxroute.Router`.
  Session targets are `tmux.SessionTarget` (`=name:`), never a bare name, which tmux
  matches by prefix. A pane is targeted by the ID `NewSession` reports, never by index.
  Commands run without TMUX, TMUX_PANE and TMUX_TMPDIR, which describe the caller's
  own server. The user's default server has no operational route.

## What this is

`questmaster` is a **tmux orchestration backend** (a Go CLI) for AI coding
agents: managed sessions are masters by default, they spawn workers, and the CLI
relays messages and exposes runtime state over a local socket. Plain shell
sessions remain shells. `Questmaster.app` is the **native macOS client** over it
(AppKit shell, SwiftUI surfaces, an embedded libghostty terminal attached to the
selected `qm-*` session); it connects to `qm daemon` and sends mutations over the
same socket. The CLI is **agent-first**: most success output is JSON; use `--text`
(e.g. `read --text`) only when you want terminal text.

## Layout

```
main.go              # entry point → cmd.Execute()
cmd/                 # cobra command surface (one factory per *.go)
internal/            # all backend logic (see below)
app/                 # the macOS Swift package (Questmaster.app)
  Sources/Core/      # QuestmasterCore: pure logic (Foundation + Observation only)
  Sources/App/       # Questmaster: SwiftUI views, sockets, subprocesses
  Tests/             # QuestmasterLogicTests (Core-only, custom runner)
scripts/, app/Scripts/   # bench-hook.sh, build-app.sh, install-app.sh (+ test-install.sh)
.agents/skills/      # project skills (real files); .claude/skills/ symlinks to them
```

## Build, test, run

**Go backend** (matches CI in `.github/workflows/ci.yml`):

```sh
go mod tidy          # CI then verifies: git diff --exit-code -- go.mod go.sum
go build -buildvcs=false ./...
go vet ./...
go test ./...
```

**macOS app** (macOS only; needs AppKit and a fetched GhosttyKit `xcframework`):

```sh
swift build --package-path app                          # compile
swift run --package-path app QuestmasterLogicTests      # Core + app self-tests
```

State lives at `~/.questmaster-state` (override with `QUESTMASTER_STATE_ROOT`).
Building, installing and branch-running the app bundle: `app-bundle` skill.

## Go backend

- Each `cmd/*.go` is a cobra command factory with its deps (state store, tmux
  client) injected. A **hook fast-path** skips cobra parsing for valid `hook` events,
  which fire often; their handler errors are logged, not propagated.
- Logic lives in `internal/`, one small package per concern: read the package doc
  comment. Load-bearing boundaries: `session` (lifecycle), `state` (flock-guarded
  manifests, hook-written session state), `serve` (socket snapshots, mutations),
  `tmux` (CLI wrapper behind a mockable `Runner`), `tmuxroute`, `daemon`, `agent`/`hooks`.
  Lifecycle and inventory detail: `tmux-lifecycle`. Closing is not deleting.
- A session cwd, artifact, quest or color seed takes its project ID from
  `state.ProjectResolver` (`state.ProjectIDAt` for one-shot callers), never from a raw `repo.Resolve`.
- **The Go↔Swift wire contract** is `internal/serve/testdata/*.json`, decoded by both
  the Go golden test and the Swift contract-fixture test. Bump `ServeProtocolVersion`
  for any payload change an old decoder cannot read; regenerate the goldens and update
  both sides in the same change:

  ```sh
  go test -buildvcs=false ./internal/serve -update
  ```

  The tracker session row carries an optional `last_exchange` object, `{"kind": "instructions" | "report", "at": RFC3339}`.
  It is set only when a master messages a worker or a worker reports to its master, and spawn prompts leave it empty. The
  class avatar diffs it between payloads to play its message and report cues (`TrackerAvatarEventDetector`), so status and
  action chat entries don't change it. Old decoders ignore the key, so it needed no `ServeProtocolVersion` bump.

  The row also carries `active_subagents`, the count of sub-agents the session has running. Only Claude reports them: the
  hooks add an id on `SubagentStart` and remove it on `SubagentStop` (a stop with no matching start is ignored, and so is a
  start with no agent type or an `internal` one), and both `starting` and `stopped` clear the set. A finished turn keeps its
  sub-agents until they stop. The key is omitted at zero, and it needed no `ServeProtocolVersion` bump either.
  Quest rows carry optional `attachments` (id, name, stored path and size in bytes). Files are private copies in
  `quest-files`, capped at 20 per quest and 25 MiB each; add/edit mutations accept `attach_paths` and edit accepts
  `detach_ids`. Removing an attachment or its quest removes the copy. These fields are additive.
  Tracker rows may carry `mode` (`headless` or `tui`) and, for a headless worker, the
  `model` and `reasoning_effort` it reported at start. They are additive. Rows may also carry
  `requested_model` and `requested_reasoning_effort`, the manifest's launch request (whatever the
  mode), each omitted when the launch took its default; the Worker Log's worker tag shows the
  reported value, else the requested one. They are additive, and `questmaster status <id>`
  (top level) and each `questmaster workers` entry carry the same five keys. The tag's turn
  time is `elapsed_since`, as on the plates.
  Tracker rows may carry `pi_progress`, a transient heading from a verified Pi provider summary. It is omitted
  outside active work and is separate from narration and the Worker Log. It is additive.
  The worker feed has a hidden `thinking` entry kind: one per completed thinking or reasoning block, capped with
  `workerfeed.CapText`, credentials redacted, and recording one never advances `last_chat_at`. It is stored apart,
  in the session's `thinking.jsonl` (own 256 KiB cap, one rolled file), never in `state.jsonl`, so it takes no
  bytes from the app's first-load tail or the history of visible entries. `worker_feed` (`ReadSince`) and
  `ReadHistory` do not read that file; `qm chat --thinking` (`ReadHistoryWithThinking`) merges it by time. The wire
  shape is unchanged.
  Master rows also carry optional `pull_request_counts` (non-zero `conflicts`, `open`, `draft`, `merged`, `closed`
  totals; a conflicting open or draft PR counts only under `conflicts`), scoped to the master and its workers, like
  `pull_requests_rev`. Unknown states are excluded; the object is omitted
  when all counts are zero. It is additive and needs no protocol version bump.
  Memory switches are additive and need no protocol bump. The tracker snapshot carries
  `memory_disabled` while the global switch is off, and each project row carries
  `memory_disabled` while that project's own switch is off; both are omitted when on.
  `memory.enable` (`{enabled: bool}`) sets the global switch. `project.memory.enable`
  (`{project_id, enabled: bool}`) sets one listed project's switch and refuses an unknown
  project. Both reply with `{enabled, project_id}`, where `project_id` is set only for a
  project's switch.
  `project.delete` (`{project_id}`) hides a listed project and needs no protocol bump: the
  project leaves the snapshot's `projects` and `unlisted_folders`, and its sessions show ungrouped.
  It clears the name, the order entry, the color and the memory switch, and keeps sessions,
  quests, artifacts and the memory note. The registry keeps the folder path with a `hidden`
  flag, so a discovered repo or added folder stays hidden until `project.add` adds the folder
  again, which shows it. It refuses an unknown project, and a project with a running session
  (or an unreadable tmux inventory). It replies `{project_id, deleted: true}`.
  Managed rows and `qm status` expose optional `health` with creation time
  and the current native conversation's observed metrics. See
  [session health](docs/session-health-research.md) for event sources and field semantics.
- **No model or reasoning-effort list is hardcoded.** Each harness declares its
  native model listing, optional catalog sources and effort source in `agent.Spec`;
  model ids are passed through verbatim. Pi uses its authorized native inventory,
  without a catalog fallback. When adding a harness, declare its sources; never add values to a list.
- **Delivery labels are what happened:** `accepted` (a native socket took the frame),
  `submitted` (tmux `send-keys` typed it), or empty (alert held). Never label a tmux
  send as received.
- Codex sessions use a session-owned app-server for messaging. Ownership, shutdown,
  legacy-session delivery and restart rules live in `tmux-lifecycle`.
- Claude, Codex and Pi workers run headless with an empty pane; masters stay TUIs.
  Claude runs `claude -p` (stream-json) under the hidden `qm agent claude` launcher,
  Pi `pi --mode rpc` under `qm agent pi`. Codex runs under `qm agent codex --headless`,
  which supervises the session-owned app-server and drives the thread as its client
  (`internal/codexnative`), with a TUI only after a jump. `qm tui <id>` (and the `tui`
  serve mutation) jump a worker to its TUI; a Claude worker cut off mid-turn
  carries on there (the TUI gets a first prompt saying so), an idle one waits.
  A TUI worker returns to headless: `qm headless <id>` (and the `headless` mutation) by
  hand, and the daemon's `tui-idle-return` job once no client has been attached and the
  worker idle or done for 3 minutes (`session.IdleReturnGrace`), never with a dialog or
  typed text on its screen. Every switch, either way, is a `mode` feed entry (text `tui` or
  `headless`, reason `jump`, `manual` or `idle`). `internal/launcher` is the
  harness-neutral half; mode, control socket and restart rules live in
  `tmux-lifecycle`. `qm read` reads the worker feed, not the pane, for agents. A
  headless Claude worker is not offered `AskUserQuestion` (`--disallowedTools`), and a
  headless Codex worker's app-server hides `request_user_input`, since workers ask
  through `send master`. A question that still reaches a launcher (Codex's user-input
  and MCP elicitation requests; Pi's extension select, confirm, input or editor
  dialog) is reported to its master, who answers with a plain `questmaster send
  <worker> "<answer>"` (only that master or the user can), not tmux keys. A launcher
  marks a question it holds and has reported (`launcher.Held`); `worker-attention`
  withholds the blocked alert only while that marker exists. A harness that holds
  questions routes them through `launcher.Held`.
- Workers ask the master for clarification through `send master`, rather than an
  ask-user tool. The daemon's `worker-attention` job alerts masters between
  turns when a live, registered worker blocks or stays working without activity.
  See `tmux-lifecycle` for alert timing and acknowledgements.
- **Project memory** is the user's local Markdown note for one project:
  `<state root>/memory/<project key>/note.md`, with `project.json` beside it naming
  the project. The cap is 8 KiB (8192 bytes), and the note must be UTF-8 with tabs
  and line breaks as the only control characters. `questmaster memory show` prints
  it (`--text` for raw). `questmaster memory edit` opens `$VISUAL`, then `$EDITOR`,
  then `vi` on a private copy and saves it when the editor exits; `--file <path|->`
  replaces it without an editor, for scripts. The socket has `project.memory.edit`
  (`project_id`, `session_id`), which opens a window named `memory` in the attached
  session (a master, a worker or a plain shell, in any project) running the same edit
  for the project's folder. It refuses a project the tracker does not list and a
  session it does not know, and it has no read or write method for the note. That
  window runs the edit through the session's shell as an interactive shell (`$SHELL -i`,
  or `/bin/sh` when `SHELL` is unset), so `EDITOR` and `VISUAL` exported in an
  interactive startup file (`.zshrc`, `.bashrc`) are seen; login-only files are not
  read. Memory is on by default. `<state root>/memory/settings.json` holds the switches,
  `{"enabled": bool, "projects": {"<project ID>": {"enabled": bool}}}`: `enabled` is the
  global switch and each project entry is that project's switch. A missing file, key or
  entry means on. A file that cannot be read counts as on at launch and in the tracker,
  and a write refuses to replace it. A fresh launch of a master or worker (a headless
  one included) gets the note framed in its system prompt
  (`internal/agent/prompts/project_memory.md`) only while both switches are on; shells do
  not. While both switches are on, that block also opens with a guide to the note, even
  when the note is blank (`internal/agent/prompts/memory_guide.md`).
  The framing ranks sources: the user's messages, repository rules, the note, the global
  instruction files, then the agent's own memory, with the global safety rules holding over the note.
  `questmaster memory enable|disable` sets a project's switch (`--project`, else the
  current directory's project), or the global one with `--global`. Show and edit work
  whatever the switches say. A fresh launch picks up a changed note. Continue and restart
  resume the recorded conversation instead: on Claude and Codex the conversation keeps the
  note it recorded until compaction, and on Pi a changed note comes as a labelled update and
  a cleared note as a removed-section addendum, both until compaction. Compaction keeps the
  note on Codex and Pi by source, and on Claude by its binary; Claude is not yet live-tested.

## Swift app

- **`QuestmasterCore` is pure:** it imports only `Foundation` and `Observation`. All
  decisions, parsing, state machines, mutation builders and `@Observable` stores live
  there, each with a matching `XxxTests`. The App target holds I/O, the AppKit shell
  and SwiftUI views. A view renders shared state and dispatches commands; **a domain
  decision belongs in Core, not in a view callback.** The app targets macOS 14.
- Views mutate state only through store methods; mutations go over the daemon's Unix
  socket (`App/Runtime/ServeMutationClient.swift`), not by CLI invocation.
- The terminal's child env **strips `TMUX`/`TMUX_PANE`/`TMUX_TMPDIR`**.
- **Style every view from the shared token layer** (`Token`, `AppPalette`, `AppFonts`,
  `Space`, `ControlHeight`, `MotionStep`): no raw hex, radii, spacing or durations.
  Shared app/tmux colours live in `internal/palette/palette.json`; run
  `go generate ./internal/palette` to update Core's generated Swift palette.

### UI scan tests

`swift run --package-path app QuestmasterLogicTests` runs three source scans of
`app/Sources/App`, and a break fails it:

- `StateRulesScanTests`: a raw colour or hand-picked state colour outside `Theme.swift`, a hand-rolled dropdown or field.
- `SpacingRulesScanTests`: a raw layout number or non-multiple-of-5 length outside `*Metrics`/`*Layout`/`*Design`.
- `MotionRulesScanTests`: a literal animation duration or curve outside the token layer.

Not scanned: hover moves no cursor and a click acts; rows, tabs, fields, dropdowns and
buttons are the shared components; an empty list is one icon; every modal follows one key rule.
**Before editing a view under `app/Sources/App`, read `.agents/skills/app-ui/SKILL.md`.**

## Testing conventions

- **Go:** stdlib `testing` only (no testify), table-driven, `t.Parallel()`,
  `t.Helper()` on helpers. State uses a `t.TempDir()` store; tmux is mocked via a
  `Runner` func. Goldens live in `testdata/` dirs. Tests that resolve the state root
  set `QUESTMASTER_STATE_ROOT` to a temporary directory (the resolver rejects the
  live root). Tests that need real tmux use `internal/tmux/tmuxtest` (a private `-S`
  socket, TMUX vars stripped), are named `TestIntegration…` and call
  `tmuxtest.RequireIntegration` (they run only with `QUESTMASTER_TMUX_INTEGRATION=1`,
  as in the `tmux-integration` CI job); production code must not import `tmuxtest`.
  `tmux.Server` rejects named `-L` selections in test binaries. Tests never reach the
  network, real harnesses or the real Codex cache: disable the models.dev catalog (or
  inject a fetcher) and inject effort-source fixtures.
- **Swift:** Core-only, via a custom runner in
  `app/Tests/QuestmasterLogicTests/main.swift` (no XCTest). Add a pure-Core suite
  by appending `XxxTests.run()` there. The runner also spawns
  `Questmaster --run-logic-tests` and asserts a non-zero
  `Questmaster self-tests: ... passed` line. **UI is not unit-tested**; verify it
  by building and by manual/bench checks.
- `internal/agentdocs` keeps this file under its size cap and checks that every
  skill, symlink and pointer below resolves. Keep the root short; put detail in a skill.

## Skills index

Skills are real files in `.agents/skills/<name>/` (Codex and Pi read that path;
`.claude/skills/<name>` symlinks to it for Claude Code). Skill triggering is by
description and not guaranteed, so **read the file named here with your ordinary file
tool whenever its row applies**.

| When you are… | Read |
|---|---|
| Editing any SwiftUI/AppKit view, token, colour, spacing, animation, key handling, empty or loading state, or modal | `.agents/skills/app-ui/SKILL.md` (then the reference it names) |
| Editing the tracker, Worker Log, Watcher, dock column, action bar header or Quest Log | `.agents/skills/app-surfaces/SKILL.md` |
| Changing tmux routing, hook notifications, server inventory, manifests, runtime dirs, or close/delete/prune/audit | `.agents/skills/tmux-lifecycle/SKILL.md` |
| Building, installing, rolling back or running `Questmaster.app`, or touching `app/Scripts/` | `.agents/skills/app-bundle/SKILL.md` |
| Changing the class avatar, a worker's familiar or a master's company, their sprites, `animation.json`, cues or the session banner | `.agents/skills/class-avatar/SKILL.md` |
