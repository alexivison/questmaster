---
name: app-bundle
description: For working on the Questmaster codebase itself (not for users of the questmaster CLI). Building, installing, rolling back or test-running Questmaster.app and its installer scripts (app/Scripts/build-app.sh, install-app.sh, test-install.sh), and running a branch build with a dev tmux label (QUESTMASTER_TMUX_LABEL, --state-root, QUESTMASTER_BIN). Read before touching app/Scripts or running a dev app.
---

# Questmaster app bundle, install and dev runs

Hard rules (also in the root `AGENTS.md`):

- Agents never run `build-app.sh` or `install-app.sh` against the real install. A test run uses a temporary `--install-path`, `HOME` and `QUESTMASTER_STATE_ROOT` with `--isolated`.
- Merging backend changes to `main` does not make them live in the app until the bundle is rebuilt.
- Commands run for or by a dev session use `$QUESTMASTER_BIN`, never the installed `questmaster`/`qm`; unset the real install's `QUESTMASTER_BIN` before running a dev `qm` by hand.

## Build and install

`build-app.sh` first runs `check-build-requirements.sh` (Apple Silicon, macOS 14+,
Command Line Tools with Swift, Git, Go and tmux), then builds the Swift executable,
fetches/embeds GhosttyKit, **builds the Go `qm` binary into the bundle**, stamps both with one `git describe`
version, ad-hoc codesigns, and hands the bundle to `install-app.sh`. That stages
and verifies it beside the installed app, copies its `qm` to
`<state root>/bin/versions/<version>-<hash>/qm`, retargets the stable link
`<state root>/bin/current/qm` (what hooks and the installed app run) by rename,
swaps the bundle by renames and keeps the old one as `Questmaster.app.previous`
(`install-app.sh --rollback`). Because the app ships its own `qm`, **merging
backend changes to `main` does not make them live in the app until the bundle is
rebuilt.** Agents never run either script against the real install: a test run
uses a temporary `--install-path`, `HOME` and `QUESTMASTER_STATE_ROOT` with
`--isolated` (the installer refuses a mix), and `app/Scripts/test-install.sh`
covers the installer. `test-build-requirements.sh` checks prerequisite failures
with fake tools. A normal install registers the app with LaunchServices and
ends by directing users to open it from Applications or Spotlight.

State lives at `~/.questmaster-state` (override with `QUESTMASTER_STATE_ROOT`).

## Running a branch build

For branch testing, run `QUESTMASTER_TMUX_LABEL=dev_example swift run --package-path app Questmaster`
from a worktree branched from `origin/main`. `--state-root` or `QUESTMASTER_STATE_ROOT`
can isolate its state. The non-bundle app starts a worktree-built daemon with its
own identity, socket and shims; it does not replace the installed build. The
label override is validated at daemon start, carried into the daemon's
environment and identity, and passed to managed dev panes so CLI spawns stay
on the same label. A build that
predates two-server routing must not run `prune` while named sessions exist.
Commands run for or by a dev session must use `$QUESTMASTER_BIN` (or the dev shim directory first on
`PATH`), never the installed `questmaster`/`qm`: an installed build that predates routing looks only on the
default server and reports a dev session's master as not running. A shell that carries the real
install's `QUESTMASTER_BIN` passes it to the panes it creates, so unset it before running a dev `qm` by hand.
A dev `qm` run by hand builds its agents' `PATH` from `QUESTMASTER_PATH_PREFIX`: with it unset, a session it starts
puts `~/.local/bin` first, so its agent's `questmaster` is the installed one (an installed build without a branch's
backend change, such as `last_exchange`, also drops that state from the sessions it writes). When starting sessions by
hand, set `QUESTMASTER_PATH_PREFIX` to the dev daemon's `shim_directory` (`<state root>/daemon/bin/<dev identity>`) and
`QUESTMASTER_BIN` to its `qm`, or start them from the dev app.

## CI

`.github/workflows/ci.yml` bills macOS runners at ten times Linux, so a pull request runs them only
when its change can affect them. A small Linux `changes` job runs
`.github/scripts/ci-changes.sh` on the PR's merge commit (`HEAD^1..HEAD`) and sets three flags;
a push to `main` runs everything.

| Job | Runs on a PR when the change touches |
|---|---|
| Go (ubuntu-latest): tidy check, build, vet, all tests with the tmux integration tests, Python benchmark test | always |
| Go (macos-latest), same steps | `*.go`, `go.mod`, `go.sum`, `cmd/`, `internal/` (embedded prompts, assets and `testdata` included), `scripts/` |
| Native App (macos-26), logic tests step | `app/`, `internal/serve/testdata/`, `internal/palette/` |
| Native App, bundle steps (install-script and prerequisite tests, `build-app.sh`, installed-bundle checks) | `app/`, `go.mod`, `go.sum`, `main.go`, `cmd/root.go` (version stamp), `cmd/skills.go` and `internal/skills/` (the skills check) |

The workflow and `ci-changes.sh` themselves trigger every job. Keep the path sets in step with the
code: a new input the Swift tests read, or a new thing the bundle embeds or checks, belongs in
`ci-changes.sh`. Check a change with `.github/scripts/ci-changes.sh <base> <head>`.

Superseded runs of a PR are cancelled; a push to `main` is never cancelled. The tmux integration
tests run inside the Go job (`QUESTMASTER_TMUX_INTEGRATION=1`), not as a separate job. The Swift
logic tests need a DEBUG build, so they cannot share the release build the bundle makes;
`build-app.sh` builds only the `Questmaster` product, as CI used to in a separate step.

### Swift build cache

The Native App job caches `app/.build` (the debug and release builds of our modules and of the
dependencies, about 500 MB packed; the staged `app/.build/app` bundle is deleted before the save). The exact key is the
Package files plus `git rev-parse HEAD:app`; `restore-keys` fall back to the newest cache for the
same Package files, then to any, and SwiftPM rebuilds whatever differs from it. Only a push to
`main` saves, and only on an exact-key miss; it then deletes the other main entries, so there is
one. Pull requests restore main's and never save.

`actions/checkout` gives every file a fresh mtime, which SwiftPM reads as a change, so without help
a restored cache would rebuild all our own modules. `.github/scripts/swift-source-mtimes.py` fixes
that without trusting times: `record` stores each tracked file's git blob hash and mtime under
`app/.build` before the save, and `restore` gives a file its recorded mtime only if its content
hash still matches. A changed or new file keeps its fresh mtime, newer than anything the cached
build compiled, so a stale cache can cost time and never gives a wrong result. Bump the `v1` in the
key to drop every cache at once.

What it saves, measured on CI (`Build of product` lines: debug build, then release build; runner
speed varies by about a minute between runs): cold 120-135 s and 125-185 s; nothing changed 8 s and
7 s; one app file edited 15 s and 86 s; Core and app files edited 70-100 s and 150-170 s. The
dependencies are skipped in every warm run, but a Core change rebuilds Core, the app and the tests
(a release build compiles a changed module whole, so the app's ~80 s compile is a floor for any
app change). About three in four app commits touch Core, so for those the gain is about the dependency
compile, the same as the ~30 s the restore costs. The self-tests (~150 s) are not cacheable.
