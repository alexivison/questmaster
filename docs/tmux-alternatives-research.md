# Should Questmaster replace tmux?

**Verdict: should not replace.** Nothing surveyed covers what Questmaster uses tmux for without a rewrite of its session layer. Zellij comes closest, with a few specific gaps. The hardest remaining problems come from driving a TUI through a terminal, which every alternative shares; tmux's own remaining costs are small. If tmux ever has to go, the candidate is a small Questmaster-owned PTY host on `libghostty-vt`, once a Go terminal emulator with a stable API has proved itself. The triggers are at the end.

Research date: 2026-12-22, against Questmaster `2f31e61`. Alternatives were read from source and official docs. Separate reviewer agents checked the claims, and ran Zellij 0.46.1 and GNU screen 4.9.1 for a few tests; the other alternatives were not run. Sources marked † are secondary and could not be opened directly.

## What tmux does for Questmaster

| Job | Where |
| --- | --- |
| Keeps agents alive when the app or daemon exits. The daemon exits when idle and re-executes itself on upgrade, so it cannot simply own the terminals | `internal/daemon/runtime.go` |
| Restarts an agent in the same pane, and keeps a dead pane with its exit status, signal and time | `RespawnPane`, `remain-on-exit`, `RolePane` |
| Reads the visible screen with styling, so a send never answers a dialog | `CaptureScreen`, `internal/tuiscreen` |
| Types keys and bracketed pastes to an exact pane ID | `internal/tmux/send.go` |
| Holds state on the session or pane: environment, role, titles | `SetEnvironment`, `SetPaneOption` |
| Moves one named attached client to another session, which makes app switching warm | `switch-client`, `TerminalTmuxClient.swift` |
| Reports client counts and activity, and runs a hook when a session closes | `AttachedClients`, `RecentClientActivity`, `session-closed` |
| Gives the user splits, windows, copy mode and 50,000 lines of scrollback; hosts the instructions editor and review windows | `questmaster.conf.tmpl`, `NewWindow` |

Headless workers need little of this: their pane is empty. Masters, jumped workers and shells need all of it.

**Size of a replacement.** The tmux packages (`tmux`, `tmuxroute`, `tmuxconfig`) are about 3,060 lines of production Go and 5,870 of tests. In all, 105 of 247 production Go files and 37 Swift source files mention tmux.

## What tmux costs today

- **Bugs came from its conventions, and are fixed.** Session names matched by prefix (`f50c8f10`), pane indexes that a config can move (`df44d1f4`), tabs rewritten outside UTF-8 (`1e1959dd`), and a deleted server directory (`a21cec94`). Long launch commands are staged in a script because tmux limits one command to about 16 KB in total.
- **Churn is low since the move to a dedicated server on 10 November.** In the ten days up to that move, 9 commits named tmux in the subject. Since 2026-11-11 it is 8 of 396, and 19 commits touch the tmux packages.
- **Calls are cheap.** With 20 sessions on a Linux container (tmux 3.4), 200 `list-panes -a` and 200 `capture-pane -e` runs each took about 0.51 s, or 2.6 ms per call including process start. The server used 4.3 MB with idle panes and empty history. macOS was not measured.
- **Still real:** output is parsed by two terminal emulators (tmux, then Ghostty), scrollback lives in tmux's copy mode instead of the native terminal, and tmux is a separate install.
- **Not tmux's fault:** the pause before Enter, the dialog checks and held sends. Any PTY host has to type into the same TUI.

tmux itself is active: its latest tag is 3.8a, and its development changelog for 3.9 adds Kitty graphics and sends less data during fast output. ([CHANGES](https://github.com/tmux/tmux/blob/master/CHANGES))

## Alternatives

| Option | Fit | Main reason |
| --- | --- | --- |
| Keep tmux | **Best** | Meets every need today |
| Own PTY host | Best long-term candidate | Right shape, but the most work, on young Go libraries |
| zmx | Closest session-only tool | No panes or dead-session state; upgrades can kill sessions |
| Zellij | Closest full multiplexer | Scriptable, with a few gaps in the calls Questmaster needs |
| Herdr | Capable, wrong layer | Competes with Questmaster's own orchestration |
| phux | Watch | Broad feature set, but seven months old and pre-1.0 |
| boo | Not ready | One client and one window per session |
| shpool | No | Cannot send input or read the screen |
| abduco, dtach | No | No screen state at all |
| WezTerm mux | No | No stable release since February 2024 |
| Rex | No | Closed source today† |
| GNU screen | No | No styled screen read or scriptable client list |

### Zellij

- **Pros:** MIT, very active (0.46.1, 2026-11-24). The CLI covers background sessions, `send-keys` and `paste` by pane ID, `dump-screen --ansi`, `list-panes --json`, `list-clients`, and `subscribe` for live pane output. It has splits, tabs and scrollback.
- **Cons:** `switch-session` works from outside, but moves the client that typed last; there is no way to name one. A held pane can rerun its own command under the same pane ID, but starting a different command there gives a new ID, and Questmaster does that when it restarts, hands off or switches an agent. There are no user options on a pane, and no command to set a session's environment; editing the `env` block of its config file changes it for new panes. The scripting surface is recent: most of it arrived in 0.44.0 (2026-03-23), and there have been two minor versions since.
- **Verdict:** each gap probably has a workaround, but the result is a rewrite that reaches roughly the same place, still with two emulators.
- Evidence: [CLI definition](https://github.com/zellij-org/zellij/blob/main/zellij-utils/src/cli.rs), [changelog](https://github.com/zellij-org/zellij/blob/main/CHANGELOG.md).

### zmx

- **Pros:** MIT, macOS and Linux, 1.0 since 2026-11-06. One daemon per session, so one crash does not take all sessions down. While attached, output reaches the real terminal unmodified, which gives native scrollback. It has `send`, `history --screen --vt`, session labels and several clients per session.
- **Cons:** no windows, tabs or splits by design. No documented respawn or kept dead session. Switching from outside means setting `ZMX_SESSION` to the current session, and it moves only the leader client (normally the last to type); a client cannot be named. Its docs say that an upgrade that changes the IPC "will kill all your sessions", though the 1.0 notes, which broke the IPC once more, say the author wants the contract "more reliably frozen" from here.
- **Verdict:** the best ready-made option if Questmaster gave up splits, but it would swap a mature dependency for one that is 14 months old.
- Evidence: [README](https://github.com/neurosnap/zmx), [architecture](https://github.com/neurosnap/zmx/blob/main/docs/posts/architecture.md), [configuration](https://github.com/neurosnap/zmx/blob/main/docs/posts/configuration.md), [changelog](https://github.com/neurosnap/zmx/blob/main/CHANGELOG.md).

### A Questmaster-owned PTY host

One small process per session owns the PTY, feeds `libghostty-vt` and serves attach, input and screen reads over a socket. zmx and boo both prove the design.

- **Pros:** exactly the needed API, with typed calls instead of parsed text. One emulator family from end to end, native scrollback, no separate install. The app already runs a command in its terminal surface, so `qm attach` could take the place of `tmux attach-session`.
- **Cons:** Questmaster would own resize, reattach, terminal queries, crash and upgrade safety. Splits and windows would have to be rebuilt in the app or dropped. The official Go bindings call the underlying functionality "very stable" but say "I'm not promising any API stability yet", have no tagged release, and need cgo plus a library built with Zig. The pure-Go `charm.land/cvt` (successor to `charmbracelet/x/vt`) avoids cgo and reached v1.0 this month, but it is new, needs Go 1.26 (Questmaster is on 1.25.7), and is not the emulator the app renders with.
- **Verdict:** the only option that removes all the remaining costs and gives an API we control, and too expensive for what they are today.
- Evidence: [go-libghostty](https://pkg.go.dev/go.mitchellh.com/libghostty), [cvt](https://pkg.go.dev/charm.land/cvt), [hauntty](https://pkg.go.dev/code.selman.me/hauntty) (a Go example that runs `libghostty-vt` as WASM without cgo; its author recommends tmux, zellij, shpool or zmx instead).

### Herdr

- **Pros:** Apache-2.0, 0.9.5, and built for coding agents. It has a socket API with pane splits, input, reads, per-pane environment and events, and a live handoff that can keep processes running across an update.
- **Cons:** it brings its own agent detection, prompting, waits, worktrees and sidebar, which is Questmaster's job. Handoff is experimental, opt-in, best effort and off for Homebrew, mise and Nix installs. It is pre-1.0.
- Evidence: [README](https://github.com/ogulcancelik/herdr), its `socket-api` and `session-state` docs.

### Using tmux less

Two changes would cut tmux's cost without replacing it. Neither is urgent.

- **Control mode** (`tmux -C`): one lasting connection with event notifications could replace a process per call and some polling. It still speaks a text protocol, its subscriptions cover only the attached session, and the control client would probably have to be left out of client counts. ([manual](https://github.com/tmux/tmux/blob/master/tmux.1))
- **Headless workers outside tmux:** their launchers could run as detached processes, with a tmux session created only on a jump to the TUI. The cost is new code for liveness, close, inventory and finding the process, and a reworked jump and return, which today reuse the worker's pane.

### The rest

- **phux:** Apache-2.0, built on libghostty, with splits, scripting by pane ID, `phux relaunch` to start a stopped pane again (its saved command only), and `phux upgrade`, which its docs say keeps programs running. It is at 0.187.0, with a first commit in May 2026, and brings its own agent layer, as Herdr does. Read from its docs only. ([concepts](https://github.com/no-phux/phux/blob/main/docs/concepts.md))
- **boo:** MIT, 0.6.4, libghostty-based, with good `send`, `peek` and `wait` commands. Its README lists one attached client and one window per session as limits and calls it "a young project". The last commit is from 2026-07-05. ([README](https://github.com/coder/boo))
- **shpool:** active, Apache-2.0. The CLI has attach, detach, kill, list, events and variables, but no way to send input or read a screen. Templated session names do allow switching from outside. It allows one client per session, and macOS is secondary. ([README](https://github.com/shell-pool/shpool))
- **abduco and dtach:** they pass bytes through and restore no terminal state, so there is no screen to check before typing. Both can push input. abduco's last release was in 2016. ([zmx comparison](https://github.com/neurosnap/zmx/blob/main/docs/posts/architecture.md), [abduco](https://github.com/martanne/abduco), [dtach](https://github.com/crigler/dtach))
- **WezTerm mux:** `wezterm cli` can send text and read a pane, but there has been no stable release since February 2024†. Development is still active. Its server belongs with WezTerm's own GUI. ([issue 7825](https://github.com/wezterm/wezterm/issues/7825))
- **Rex:** Hashimoto's libghostty multiplexer, opened to the public in December 2026†. It has a scriptable CLI†, is free†, and is reported as closed source†, so Questmaster could not bundle or patch it. ([Terminal Trove](https://terminaltrove.com/terminals/rex-terminal/))
- **GNU screen:** it has detach, splits, `stuff` for input, `setenv`, and `zombie` to keep and rerun a dead window. In a test of 4.9.1, `hardcopy` dropped the text styling that the dialog check needs, and the attached clients could not be queried from a script. ([manual](https://www.gnu.org/software/screen/manual/screen.html))

## Verdict

**Should not replace tmux.** The gain would be native scrollback, one emulator and one less install. The price would be rewriting the session layer, retesting every lifecycle rule, and losing or rebuilding splits.

Look again if one of these happens:

1. A Go terminal emulator with a stable API proves itself: `go-libghostty` gets a tagged release, or `cvt` is shown to match Ghostty on the agents' screens.
2. tmux blocks something users want, such as a terminal feature that agents rely on and tmux does not pass through.
3. Measured tmux time or rendering becomes a visible part of switching or typing delay on macOS.
4. Splits and windows move into the app, which removes the main reason to need a full multiplexer.

Until then, keep new tmux calls inside `internal/tmux`, `internal/tmuxconfig` and the app's `Terminal` folder, so a later change has fewer places to touch. If tmux's cost becomes a problem first, try control mode or tmux-free headless workers. If a trigger fires, start with a trial PTY host for one plain shell session, behind a flag, before moving any agent.
