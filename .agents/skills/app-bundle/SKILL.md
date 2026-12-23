---
name: app-bundle
description: For working on the Questmaster codebase itself (not for users of the questmaster CLI). Building, installing, rolling back or test-running Questmaster.app and its installer scripts (app/Scripts/build-app.sh, install-ci-build.sh, install-app.sh, test-install.sh), and running a branch build with a dev tmux label (QUESTMASTER_TMUX_LABEL, --state-root, QUESTMASTER_BIN). Read before touching app/Scripts or running a dev app.
---

# Questmaster app bundle, install and dev runs

Hard rules (also in the root `AGENTS.md`):

- Agents never run `build-app.sh`, `install-app.sh` or `install-ci-build.sh` against the real install. A test run uses a temporary `--install-path`, `HOME` and `QUESTMASTER_STATE_ROOT` with `--isolated`.
- Merging backend changes to `main` does not make them live in the app until the bundle is rebuilt.
- Commands run for or by a dev session use `$QUESTMASTER_BIN`, never the installed `questmaster`/`qm`; unset the real install's `QUESTMASTER_BIN` before running a dev `qm` by hand.

## Build and install

`build-app.sh` first runs `check-build-requirements.sh` (Apple Silicon, macOS 14+,
Command Line Tools with Swift, Git, Go and tmux), picks the macOS SDK (`select-sdk.sh`: a set `SDKROOT` is
kept; else the default SDK if SwiftUI's `@State` type-checks against it; else the newest installed SDK that does,
with a note. The Command Line Tools' 27.3 SDK needs Xcode's `SwiftUIMacros` plugin, so without Xcode the build
falls back to 26.5; with no working SDK it stops and says to install Xcode or set `SDKROOT`), then builds the Swift executable
(telling the linker that SDK's version, and stopping if the executable records another: Swift 6.4 with Command Line Tools alone records 14.0,
and macOS then runs the app in an old compatibility mode where hidden SwiftUI views take clicks; a bare `swift build` still does),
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

## Install a CI build

`install-ci-build.sh` installs the bundle CI built for a push to `main`, so nothing compiles locally (no Xcode or
matching SDK needed). It needs only `gh`, logged in to github.com. `app-bundle.yml` uploads what it built
and checked as `Questmaster-<git describe>-<commit>` (`Questmaster.app.zip`, a `ditto` zip, and `SHA256SUMS`), signs a
build attestation for the zip, and keeps it 30 days. The script picks the newest of the last 20 finished bundle runs of
`main` that has the artifact and whose commit passed `ci.yml`. When it passes over newer main commits, a note lists each
with why (still building, no app build because the bundle job failed or got no runner, with the rerun command for the
latter, CI tests failed, unfinished or never run). `--run <id>` (a bundle run) or `--commit <sha>` takes that build
whatever its CI tests did, with a note. It checks the checksum and the attestation (`app-bundle.yml`, `refs/heads/main`,
that commit), removes a quarantine mark from the downloaded bundle if there is one, and hands the bundle to
`install-app.sh` (`--install-path` and `--isolated` as for `build-app.sh`; `install-app.sh --rollback` undoes it). The
last line names the run, commit and the macOS SDK the app records. `test-install-ci-build.sh` covers it with a fake `gh`.
The workflow, job, artifact and file names are shared between the script and the workflows.

Build locally (`build-app.sh`) for a branch or uncommitted change, for a commit whose build has expired or whose bundle
job never ran, or without access to GitHub.

State lives at `~/.questmaster-state` (override with `QUESTMASTER_STATE_ROOT`).

## Running a branch build

For branch testing, run `QUESTMASTER_TMUX_LABEL=dev_example swift run --package-path app Questmaster`
from a worktree branched from `origin/main`. `--state-root` or `QUESTMASTER_STATE_ROOT`
can isolate its state. The non-bundle app starts a worktree-built daemon with its
own identity, socket and shims; it does not replace the installed build. The
label override is validated at daemon start, carried into the daemon's
environment and identity, and passed to managed dev panes so CLI spawns stay
on the same label. A build that
predates two-server routing must not run `session prune` while named sessions exist.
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

Hosted macOS runners are often short, and GitHub cancels a job no runner takes, so tests run on Linux alone.

| Workflow | Runs on | Jobs |
|---|---|---|
| `ci.yml` | every pull request and push to `main` | Go: tidy check, build, vet (for Linux, and for macOS to type-check the `_darwin` files), all tests with the tmux integration tests (`QUESTMASTER_TMUX_INTEGRATION=1`), Python benchmark test. Core tests: `swift test` in the pinned `swift` image |
| `app-bundle.yml` | a push to `main`, or by hand (`gh workflow run app-bundle.yml`) | Native App bundle (macos-26): install-script and prerequisite tests, `build-app.sh`, installed-bundle checks, publishing |

No pull request job compiles the app target or tests `app/Scripts/`. Do it on a Mac before opening
the PR:

- app or wire-fixture change: `swift build --package-path app`, then `swift test --package-path app`;
- change near `#if DEBUG`: also `swift build -c release --package-path app --product Questmaster`;
- `app/Scripts/` change: `test-install.sh`, `test-install-ci-build.sh` and `test-build-requirements.sh` there.

A break that gets past this first shows as a failed App bundle run on `main`. A bundle run cancelled for want of a runner
only leaves that commit without a build: `gh run rerun <run id> --failed`, or let the next push build.

Superseded CI runs of a PR are cancelled; a push to `main` is never cancelled. On Linux `app/Package.swift` holds Core and
its tests alone, so the Core job neither builds the app nor downloads GhosttyKit; pass `--force-resolved-versions` there,
or SwiftPM deletes `Package.resolved`.

Caching `app/.build` was tried and dropped: a warm run with nothing changed skips every compile,
but about three in four app commits touch Core, which rebuilds Core, the app and the tests, so the
~30 s restore cost what the skipped dependency compile saved (PR #791 has the measurements).
