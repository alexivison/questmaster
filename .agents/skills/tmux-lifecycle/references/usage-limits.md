# Claude plan usage

The 5-hour and weekly quota of the user's Claude plan, as the running sessions report it. Nothing asks a
provider for it, and nothing acts on it: no status, alert or resume follows from a reading.

## Sources

- **Claude TUI** (every master, and a worker after a jump). Claude passes `rate_limits` only to the
  `statusLine` command, so each Claude launch's `--settings` sets one (`claudestatusline.LaunchSetting`):
  `<launcher binary> agent statusline`, hidden, with a fast path that builds no command tree. `used_percentage`
  is 0-100 and `resets_at` Unix seconds; `rate_limits` is null until the first reply and either window can be
  absent.
- **Headless Claude.** `-p` runs no status line. The launcher reads the undocumented `rate_limit_event`
  (`rate_limit_info.unifiedWindows.<window>.utilization`, 0-1, and `resetsAt`). Claude 2.1.358 sends it
  once it first knows the quota and again when the figure changes, not every turn (measured: 2 events over
  4 turns and 6 API requests). So a successful `result` renews `observed_at` of the reading that session
  last reported (`state.RenewUsage`), only while the stored windows still hold those figures. If Claude ever
  sends the event less often than the figure changes, a renewed reading would look fresher than it is.
- Codex and Pi report nothing.

## The user's own status line

`--settings` outranks the user's and the project's `statusLine` without changing any file, so Questmaster's
command runs theirs: `/bin/sh -c`, the same stdin, output and exit status passed through. It is found at each
run, in Claude's order: `.claude/settings.local.json` at the main checkout's root (linked worktrees
included; not when that root is the home directory), then the project directory's `settings.local.json` and
`settings.json` (`CLAUDE_PROJECT_DIR`), then `$CLAUDE_CONFIG_DIR/settings.json` or `~/.claude`. The first
file that sets the key wins. A managed `statusLine` outranks `--settings`, so then Questmaster's never runs.
The launch copies the other fields of the user's object (`padding`, `refreshInterval`, ...), so a change to
those waits for the next launch; a changed command takes effect at the next run.

- Recording is silent and bounded: it never changes what the user's line prints or returns.
- `QUESTMASTER_STATUSLINE` is set for the user's command, and a run that finds it exits at once, so the
  command cannot run itself.
- A user with no status line gets a command that prints nothing. It adds no row (checked on 2.1.358 in
  bypass mode); in the default permission mode Claude drops the "? for shortcuts" hint.
- Claude runs no status line before the workspace is trusted, so a project's command cannot run earlier
  through Questmaster's.

## Store and wire

`usage-limits.json` under the state root: `{"accounts": {"claude": {"five_hour": {...}, "weekly": {...}}}}`,
each window `{used_percent, resets_at, observed_at}`, written under a flock and atomically. Every Claude
session is taken to share one account. `state.RecordUsage` merges per window: a later `resets_at` wins and an
earlier one is ignored; within one window (a minute of jitter) the higher percent wins and a lower one does
not refresh `observed_at`, unless the held reading is over 15 minutes old, when the new one is taken as it
is. An unchanged reading rewrites `observed_at` at most once a minute. The snapshot's top-level `usage_limits`
lists `{account, five_hour?, weekly?}`, omitted while nothing was reported. A passed `resets_at` means the
percent is no longer true: the reader shows no number rather than 0.
