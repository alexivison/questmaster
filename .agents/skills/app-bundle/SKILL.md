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
falls back to 26.5; with no working SDK it stops and says to install Xcode or set `SDKROOT`), then builds the Swift executable,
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
matching SDK needed). It needs only `gh`, logged in to github.com. The bundle job of `ci.yml` uploads what it built
and checked as `Questmaster-<git describe>-<commit>` (`Questmaster.app.zip`, a `ditto` zip, and `SHA256SUMS`), signs a
build attestation for the zip, and keeps it 30 days. The script picks the newest of the last 20 finished main runs
that has the artifact, has passed `Native App tests` and has no failed job (a job cancelled for want of a runner does
not count against it). When it passes over newer main commits, a note lists each with why (still in CI, no app
build because its bundle job failed or got no runner, with the rerun command for the latter, a failed job, app tests
not passed). `.github/workflows/retry-dropped-mac-jobs.yml` re-runs a finished main run once when GitHub dropped its
app jobs for want of a runner, only while it is still the head of main and only when every job that did not pass was
dropped (`MAX_RETRIES` there; the decision and its tests are in `.github/scripts/`). `--run <id>` or `--commit <sha>`
takes that build whatever else happened in its run, with a
note. It checks the checksum and the attestation (`ci.yml`, `refs/heads/main`, that commit), removes a quarantine mark
from the downloaded bundle if there is one, and hands the bundle to `install-app.sh` (`--install-path` and `--isolated`
as for `build-app.sh`; `install-app.sh --rollback` undoes it). The last line names the run, commit and the macOS SDK
the app records. `test-install-ci-build.sh` covers it with a fake `gh`. The job name, artifact name and file names are
shared between the script and `ci.yml`.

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

`.github/workflows/ci.yml` bills macOS runners at ten times Linux, so a pull request runs them only
when its change can affect them. A small Linux `changes` job runs
`.github/scripts/ci-changes.sh` on the PR's merge commit (`HEAD^1..HEAD`) and sets four flags;
a push to `main` runs everything.

| Job | Runs on a PR when the change touches |
|---|---|
| Go (ubuntu-latest): tidy check, build, vet, all tests with the tmux integration tests, Python benchmark test | always |
| Go (macos-latest), same steps | `*.go`, `go.mod`, `go.sum`, `cmd/`, `internal/` (embedded prompts, assets and `testdata` included), `scripts/` |
| Core tests (Linux): `swift test` in the pinned `swift` image | `app/`, `internal/serve/testdata/`, `internal/palette/` |
| Native App tests (macos-26): `swift test`, then `app/Scripts/run-self-tests.sh`, on one debug build | the same, except `app/Tests/` |
| Native App bundle (macos-26): install-script and prerequisite tests, `build-app.sh`, installed-bundle checks | `app/Package.swift`, `app/Package.resolved`, `app/Resources/`, `app/Scripts/`, `app/Vendor/`, `app/Sources/App/Resources/AgentLogos/`, `go.mod`, `go.sum`, `main.go`, `cmd/root.go` (version stamp), `cmd/skills.go` and `internal/skills/` (the skills check) |

The workflow and `ci-changes.sh` themselves trigger every job. Keep the path sets in step with the
code: a new input the Swift tests read, or a new thing the bundle embeds or checks, belongs in
`ci-changes.sh`. Check a change with `.github/scripts/ci-changes.sh <base> <head>`.

A plain Swift change therefore gets no release build on its PR. A break that only a release build shows, such as
DEBUG-only code used outside `#if DEBUG`, appears on the push to `main`: for a change near `#if DEBUG`, run
`swift build -c release --package-path app --product Questmaster` first.

Superseded runs of a PR are cancelled; a push to `main` is never cancelled. The tmux integration
tests run inside the Go job (`QUESTMASTER_TMUX_INTEGRATION=1`), not as a separate job. The Swift
logic tests need a DEBUG build, so they cannot share the release build the bundle makes; the two are
separate jobs on separate runners so they run in parallel, and a PR's wall clock is the slower of the
two (the tests job). On Linux `app/Package.swift` holds Core and its tests alone, so the Core job neither
builds the app nor downloads GhosttyKit; pass `--force-resolved-versions` there, or SwiftPM deletes
`Package.resolved`. macOS repeats the Core tests on the Foundation the app ships with. `build-app.sh`
builds only the `Questmaster` product, as CI used to in a separate step.

Caching `app/.build` was tried and dropped: a warm run with nothing changed skips every compile,
but about three in four app commits touch Core, which rebuilds Core, the app and the tests, so the
~30 s restore cost what the skipped dependency compile saved (PR #791 has the measurements).
