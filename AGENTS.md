# AGENTS.md

Working guide for coding agents in this repo: orientation and guardrails, not a
straitjacket. When this file and the live code disagree, trust the code. Keep this
file, and the skill reference that describes a thing, accurate when you change it.
Detail lives in project skills: read the file the "Skills index" row names first.

## Workflow

- Keep `internal/agent/prompts/` focused on Questmaster role identity, session
  mechanics, and CLI behavior. Behaviour policy (when to delegate, how a worker
  decides) is the user's editable instructions, whose defaults live in
  `prompts/instruction_defaults/`; keep it out of the mechanics prompts. User
  and project instructions set delegation policy, reviewer cadence, models and
  practices.
- Master launches get the shared voice rules and mapped archetype from
  `internal/agent/prompts/` (Claude and Pi append the voice; Codex passes it
  through `developer_instructions`). Reclassing takes effect at the next fresh
  launch. A Continue or restart that resumes a recorded Claude or Codex
  conversation keeps its recorded voice until compaction; Pi applies a new voice
  on Continue as a labelled update, and the superseded text stays in the prompt
  until compaction. Each archetype sets its own degree of older diction,
  formality and theatre.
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

  The tracker row carries an optional `last_exchange` `{"kind": "instructions" | "report", "at": RFC3339}`, set only when a
  master messages a worker or a worker reports to its master. The class avatar diffs it for its cues
  (`TrackerAvatarEventDetector`). Additive.

  The row also carries `active_subagents`, the count of running sub-agents (Claude only: `SubagentStart` adds an id,
  `SubagentStop` removes it, `starting` and `stopped` clear the set). Omitted at zero (additive).
  Quest rows carry optional `attachments` (id, name, stored path, size in bytes). Files are private copies in
  `quest-files`, capped at 20 per quest, 25 MiB each; add/edit take `attach_paths`, edit takes `detach_ids`.
  Removing either removes the copy (additive).
  Tracker rows may carry `mode` (`headless` or `tui`) and, for a headless worker, the `model` and `reasoning_effort` it
  reported at start, plus `requested_model` and `requested_reasoning_effort`, the manifest's launch request (whatever
  the mode; each omitted at its default). The Worker Log's worker tag shows the reported value, else
  the requested one, and its turn time is `elapsed_since`, as on the plates. All are additive; `questmaster status <id>`
  and each `questmaster workers` entry carry the same five keys.
  Tracker rows may carry `pi_progress`, a transient Pi provider-summary heading, only in active work (additive).
  Tracker rows may carry `last_message` `{text, at, final}`, a 1000-rune preview of its latest `say`/`message` (`final`: a turn-end reply);
  request `last_message` `{session_id}` returns it whole (additive; `tmux-lifecycle` `references/last-message.md`).
  Master rows carry `conversation_at`; request `conversation` `{session_id, limit?}` returns the user's words and the
  agent's final replies, with `queued`/`taken_at` receipts (additive; `tmux-lifecycle` `references/conversation.md`).
  Tracker rows, `qm status` and `qm workers` entries may carry `compacting` `{since, trigger: manual|auto}` while an
  agent compacts (`state` is kept); the feed has kind `compact` (additive; `tmux-lifecycle` `references/compaction.md`).
  The `thinking` feed kind (Claude, Pi, Codex) is stored apart in `thinking.jsonl`, never `state.jsonl` (storage
  and caps: `tmux-lifecycle` `references/headless-pi.md`). `qm chat` and `qm read` show it (`--no-thinking` hides it).
  `worker_feed` sends it only if the request sets `include_thinking`, with `thinking_cursors` beside `cursors`; an old
  app never asks (additive).
  A blocked call is its own feed kind, `guard`, not a `status` entry (the app reads `blocked` as Blocked): `text` the
  command, `reason` the rule, `grant` the approval ID. Old apps drop the kind (additive).
  Master rows also carry optional `pull_request_counts` (non-zero `conflicts`, `open`, `draft`, `merged`, `closed`
  totals; a conflicting open or draft PR counts only under `conflicts`), scoped like `pull_requests_rev`. Unknown states are excluded; the object is omitted when all counts are zero. Additive.
  `project.delete` (`{project_id}`, no protocol bump) hides a listed project: it leaves `projects` and `unlisted_folders`,
  its sessions show ungrouped, its name, order and color clear (sessions, quests, artifacts, instructions stay). The
  registry keeps the path `hidden` until `project.add`. It refuses an unknown project and one with a running session
  (or an unreadable tmux inventory). Reply `{project_id, deleted: true}`.
  `session.send` `{session_id, text}`: the user's words, untagged; reply `{session_id, delivery, reason?}`. A Claude TUI
  is pasted into as the user; other sends try the native socket first. Typing reads the screen first; a held
  send says why (`tmux-lifecycle` `references/keystroke-send.md`; additive).
  Managed rows and `qm status` expose optional `health`: a budget of `health_budget_contexts` full contexts of
  `health_limit_tokens` (both set by `health.settings`), spent by compactions and the current context; additive, see
  [session health](docs/session-health-research.md).
- **No model or reasoning-effort list is hardcoded.** Each harness declares its
  native model listing, optional catalog sources and effort source in `agent.Spec`;
  model ids are passed through verbatim. Pi uses its authorized native inventory,
  without a catalog fallback. When adding a harness, declare its sources; never add values to a list.
- **Delivery labels are what happened:** `accepted` (a native socket took the frame),
  `submitted` (tmux `send-keys` typed it), or empty (held). Never label a tmux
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
  typed text on its screen, and skips a worker with no recorded mode (an older build)
  until a Continue records one. Every switch, either way, is a `mode` feed entry (text `tui` or
  `headless`, reason `jump`, `manual` or `idle`). `internal/launcher` is the
  harness-neutral half; mode, control socket and restart rules live in
  `tmux-lifecycle`. `qm read` reads the worker feed, not the pane, for agents. A
  headless Claude worker is not offered `AskUserQuestion` (`--disallowedTools`), and a
  headless Codex worker's app-server hides `request_user_input`, since workers ask
  through `send master`. A question that still reaches a launcher (Codex user input or
  MCP elicitation, a Pi extension dialog) is held, reported to the master and answered
  by a plain send (`launcher.Held`; rules in `tmux-lifecycle`).
- Workers ask the master through `send master`, not an ask-user tool. The daemon's
  `worker-attention` job alerts masters between turns when a live, registered worker
  blocks or stays working without activity (timing and acknowledgements: `tmux-lifecycle`).
- **Worker guard** (`tmux-lifecycle` `references/worker-guard.md`): before a worker's tool
  calls on Claude, Codex and Pi, `questmaster guard check` blocks a few destructive or
  secret-reading actions unless its master approved that exact call once. A guardrail, not a
  security boundary; keep the three harnesses in step.
- **Instructions** are the user's local Markdown for the agents Questmaster launches: how they want
  work done and project facts the repository lacks. Four slots: general (`<state root>/instructions/<audience>.md`),
  audience `shared`, `master` or `worker`, and one per project (`instructions/<project key>/shared.md`,
  with `project.json`) for both roles, so a project takes the `shared` audience only (the CLI, socket
  and store refuse another). A fresh master or worker launch (headless too) gets general shared,
  general for its role, then the project's, in one system-prompt block after the mechanics
  (`internal/agent/prompts/instructions.md`); shells get none. General
  `master` and `worker` start from the embedded `prompts/instruction_defaults/` text, which a saved
  file replaces; every other slot starts empty, and an empty slot is the off switch (there are no
  switches). No slot outranks another: a clash is settled by what the text says, else by asking the
  user. The framing ranks the cross-source order: the user's messages, repository rules, instructions,
  global instruction files, the agent's own memory, with the global safety rules over instructions.
  Agents change instructions only on the user's ask or yes, via the `questmaster-write-instructions`
  skill. `questmaster instructions show|edit|reset [--global [--audience shared|master|worker] |
  --project <path>]`. The old project memory note moves to a project's `shared.md` once
  (`state.MigrateMemory`, run at CLI start). Socket (protocol 4): `instructions.edit {audience,
  project_id?, session_id}` opens an `instructions` editor window and replies `{audience,
  project_id?, session_id, window_id}`; `instructions.reset {audience, project_id?}` removes the file;
  `instructions.read {audience, project_id?}` returns the text, `rev` and `default`;
  `instructions.write {audience, project_id?, text, base_rev}` saves only while the file still has
  `base_rev`, else error code `instructions_conflict`. All refuse an unknown audience or project.
  The snapshot's top-level `instructions` and each project row's `instructions` are
  `{shared?, master?, worker?: true}` for the slots with a file (a project's only `shared`), and
  `instructions_revs` holds each file's `rev` (omitted when none). Detail: `tmux-lifecycle` `references/instructions.md`.

## Swift app

- **`QuestmasterCore` is pure:** it imports only `Foundation` and `Observation`. All
  decisions, parsing, state machines, mutation builders and `@Observable` stores live
  there, each with a matching `XxxTests`. The App target holds I/O, the AppKit shell
  and SwiftUI views. A view renders shared state and dispatches commands; **a domain
  decision belongs in Core, not in a view callback.** The app targets macOS 14.
- Views mutate state only through store methods; mutations go over the daemon's Unix
  socket (`App/Runtime/ServeMutationClient.swift`), not by CLI invocation.
- The terminal's child env **strips `TMUX`/`TMUX_PANE`/`TMUX_TMPDIR`**.
- **Settings** pages are built from `SettingsPieces` (page, header, group, row), never per-page variants. Unsaved
  instructions show gold dots, and Quit asks first (`QuitPromptModel`, `app-ui` `modal-keys.md`).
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
| Changing the class avatar, a worker's familiar (slot or Worker Log), their sprites, `animation.json`, cues or the session banner | `.agents/skills/class-avatar/SKILL.md` |
