# Claude plan usage

The 5-hour and weekly quota of the user's Claude plan, as the running sessions report it, or as Claude reads it
when the user asks (`usage.refresh`). There is no polling or timer, and nothing acts on a reading: no status,
alert or resume follows from one.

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

## On demand

The socket request `usage.refresh` (no data; reply `{account}`, or an error that says why in a few words) makes
the daemon run Claude once (`claudeusage.Fetch`), with no session and no model call:

    claude -p --input-format stream-json --output-format stream-json --verbose \
      --no-session-persistence --setting-sources "" --strict-mcp-config
    stdin: {"type":"control_request","request_id":"...","request":{"subtype":"get_usage"}}

- The request is undocumented (measured on 2.1.358). Stdin closes right after it: the reply still comes, in
  about 1 s as one line of about 35 KB, and Claude exits about 1 s later.
- `response.rate_limits.{five_hour,seven_day}` carry `utilization` (0-100, not the 0-1 of `rate_limit_event`)
  and `resets_at` (RFC 3339, not Unix seconds). Signed out, the reply is a success with
  `rate_limits_available: false`; a request Claude does not know gets an `error` reply.
- The binary and PATH are those a new session launches with (`session.AgentLaunch`). The child's cwd is the
  state root. Its environment drops `QUESTMASTER_*`, `TMUX*` and every `CLAUDE*` but the sign-in ones, and
  with no settings sources no hook or status line runs, so it leaves no session, transcript or tracker row.
- One read runs at a time; a request made during it gets its outcome. It is bounded to 15 s, its process
  group is killed at that bound, and 1 MiB of its output is kept.
- The reading is the account's own, so `state.ReplaceUsage` takes it over the held one, a lower percent
  included. A window the reply lacks, or one without a reset time, keeps the held one. A failed read changes
  nothing.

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
session is taken to share one account. A session's report is merged per window by `state.RecordUsage`: a later `resets_at` wins and an
earlier one is ignored; within one window (a minute of jitter) the higher percent wins and a lower one does
not refresh `observed_at`, unless the held reading is over 15 minutes old, when the new one is taken as it
is. An unchanged reading rewrites `observed_at` at most once a minute. The snapshot's top-level `usage_limits`
lists `{account, five_hour?, weekly?}`, omitted while nothing was reported. A passed `resets_at` means the
percent is no longer true: the app shows 0% until the next reading.
