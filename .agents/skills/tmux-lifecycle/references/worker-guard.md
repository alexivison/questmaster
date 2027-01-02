# Worker guard

Read this before changing `internal/guard`, `cmd/guard.go`, the guard hooks in
`internal/hooks`, or the guard's prompt rules. The guard is a **guardrail against
mistakes, not a security boundary**: a worker runs as the same user, can read its own
grant file, and can set `QUESTMASTER_SESSION` to another session. Keep that wording.

## Scope

- One checker, `questmaster guard check --agent claude|codex|pi|antigravity`, reads the harness's
  tool call (`{tool_name, tool_input, cwd}`) on stdin and prints the verdict. It has a
  fast path in `cmd/root.go` (no command tree) and never fails the hook: any error
  allows the call and goes to stderr, which the hook script logs to `hook-errors.log`.
- It checks **workers only**: `QUESTMASTER_SESSION` names a manifest whose
  `AgentSessionType()` is `worker` (it has `parent_session`). Masters, shells, unknown
  sessions and plain harness sessions are allowed untouched. Headless or TUI makes no
  difference: the same hooks run in both.
- It reads only the manifest, `guard.json` and the grants file (each size-bounded), runs
  no process and makes no network call. The shell lexer is `lex.go`; `eval.go` walks
  commands. Cost (`go test -run '^$' -bench BenchmarkCheck -benchmem -benchtime=1s -count=5
  ./internal/guard`, median of five, under `nice -n 19`, Apple M4 Pro, 12 cores): an allowed call
  1.3 ms, a nested `bash -c` 2.0 ms, a blocked one 32 ms (its grant, event and Worker Log writes);
  298, 364 and 431 allocations per call, in the same order. That run had a load average of about 31 from Microsoft
  Defender, Jamf and other agents, so these are upper bounds, not a quiet-machine figure. Across
  two runs the unchanged tree measured 27 and 65 ms for a blocked call and the branch 19 and 32 ms,
  so the spread between runs is wider than any difference between the trees. The process start
  dominates the rest: `guard check` was 14-16 ms wall against 9 ms for an empty Go binary,
  and 23-27 ms through the hook script, on a machine busy with other agents.

## Hooks per harness

| Harness | Hook | Verdict format |
|---|---|---|
| Claude | A separate `PreToolUse` block with matcher `Bash\|Read\|Grep` running `~/.claude/hooks/questmaster-guard.sh`, beside the no-matcher state block. | `{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":…}}` |
| Codex | A second handler in the existing no-matcher `PreToolUse` group, running `~/.codex/hooks/questmaster-guard.sh`. | The same JSON. |
| Pi | A `tool_call` handler in `assets/questmaster-pi-messaging.ts` that spawns `guard check --agent pi` for `bash`, `read` and `grep` of a non-master `qm-*` session. It fails open after 2 s. | `{"block":true,"reason":…}` |
| Antigravity | One `PreToolUse` entry, matcher `*`, in the session's private `config/hooks.json`, under a name chosen at random at each launch (`internal/antigravity`). Its script sets the session, state root and binary itself. | `{"decision":"deny","reason":…}`, exit 0 (an allowed call prints `{}`) |

- Codex (cited from `rust-v0.172.0`): `codex-rs/hooks/src/events/pre_tool_use.rs` honours a
  deny from `permissionDecision: "deny"` (unit test `permission_decision_deny_blocks_processing`;
  exit code 2 with the reason on stderr also blocks), and
  `hooks/schema/generated/pre-tool-use.command.output.schema.json` defines the output.
  Input names the tool `Bash` (`tool_input.command`; `exec_command` uses `cmd`) or
  `apply_patch` (`tool_input.command` is the patch text). Codex trusts each handler by
  `<hooks.json>:pre_tool_use:<group>:<handler>` and the hash of a one-handler copy of the
  group (`engine/discovery.rs`: `hook_key`, `hook_hash`). `CodexInstaller.trustEntries` takes
  the group index from `hooks.json` (a user's own group before ours moves it) and gives the
  guard handler index 1. Codex cannot be run live here until about 2027-01-01, so tests are
  fixtures; recheck the key and hash against the Codex source when it changes.
- Pi 1.6: `pi.on("tool_call", …)` may return `{block, reason}`; tools are `bash {command}`,
  `read {path}`, `grep {pattern, path, glob}`.
- agy's input is `{toolCall:{name,args},cwd}`: the guard reads `run_command` (`CommandLine`),
  `manage_task` `send_input` (`Input`, typed into a running shell) and `read_file` (`Path`). A
  workspace `.agents/hooks.json` can disable a hook by name; the random name stops only a
  generic or accidental disable.
- `hooks install` runs at every launch and `hooks status` reports the guard script and
  entry with the rest; Claude's guard hook is matched by the token `questmaster-guard.sh`,
  separate from the state hook's `questmaster-state.sh`, and uninstall removes both.
- What each harness checks: shell commands (Claude `Bash`, Codex `Bash`, Pi `bash`), file
  reads (Claude `Read` and `Grep`, Pi `read` and `grep`) and Codex `apply_patch` deletes
  (`*** Delete File:`). Edit, write, find and ls calls are not checked.

## Rules

"Block these, and only these." Each is a rule ID that a block names and `guard.json` can
turn off.

| ID | Blocks |
|---|---|
| `git-force-push` | `git push` with `--force`, `-f`, `--force-with-lease` or a `+refspec` to the default branch or any branch but the one checked out in the repository it acts on: the worker's worktree, or the one a literal `GIT_DIR` or `--git-dir` names (`GIT_WORK_TREE` does not change it); a forced `--all` or `--mirror`. A forced push whose repository the guard cannot place (a `GIT_DIR` or `-C` from a variable, an exported `GIT_DIR`, or any `GIT_COMMON_DIR`) is blocked with "use a simple literal command", and so is any `git push` that `xargs` feeds, since xargs can add a `+refspec` or `--force` the guard cannot see. |
| `git-hard-reset` | `git reset --hard` and `git clean -f` (not `-n`) in a repository's main worktree. Linked worktrees are fine. |
| `git-branch-delete` | `git branch -D`, or `-d --force`. |
| `git-rewrite-default` | `git rebase` of or onto the default branch, `git commit --amend` while it is checked out, `git filter-branch` of it or with `--all`, any `git filter-repo`. |
| `git-main-worktree-branch` | `git checkout` or `switch` to another branch, or creating one, in the main worktree. Switching to the default branch and restoring paths are fine. |
| `delete-outside-worktree` | A recursive `rm`, `rmdir`, `find -delete` and `-exec rm`, and `apply_patch` deletes, outside the worker's worktree and the temp directories. Any `rm`, recursive or not, and `unlink`, of the home directory or of anything in the always-protected agent paths below; `mv` of the home directory, or of anything in those paths, to a place outside the protected directory it came from. A single-file `rm` elsewhere is fine, and so is a move within a protected directory. |
| `process-kill` | `pkill`, `killall`, and `kill $(pgrep …)` or `pgrep … \| xargs kill`: a kill by name. Killing a PID is fine. |
| `secret-read` | Reading `.env`, `.env.*` or anything under a `secrets/` directory, by a shell command, a redirect, `git show REV:path`, or the Read and Grep tools. Committed templates are exempt, by name ending in `.example`, `.sample`, `.template` or `.dist` in any directory (`.env.example`, `.env.local.example`); `cp .env.example .env` reads no secret, since `cp` writes its last operand. |

- The default branches are `main`, `master` and whatever `refs/remotes/origin/HEAD` names. The
  git rules read `.git`, `HEAD` and refs directly; no git process runs. The repository is the
  cwd's (a `.git` directory or gitfile, or a bare repository at the cwd or above), or the one a
  literal `GIT_DIR` or `--git-dir` names, read the same way (a gitfile or a linked worktree's gitdir
  counts too).
- **The zone** a delete may reach is the git worktree root found by walking up from the
  manifest's `cwd` (the call's `cwd` if the manifest has none); a stray `~/.git` or `/.git`
  does not count, and then the zone is the cwd. Temp directories (`/tmp`, `/var/tmp`,
  `$TMPDIR`, `os.TempDir()` and their `/private` forms; `guard.DefaultTempDirs`) are also
  allowed, inside but not the directory itself. Always protected, checked first, even inside the zone: the home directory and its
  parents, `~/.claude`, `~/.codex`, `~/.pi` (and `CLAUDE_CONFIG_DIR`, `CODEX_HOME`,
  `PI_HOME`, `PI_CODING_AGENT_DIR`), the state root, and system trees. Paths are resolved
  through symlinks. The home directory itself, the agent paths and the state root are also
  protected from a non-recursive `rm`, from `unlink` and from a `mv` out; the parents and
  system trees are not (`rm ~/x` and `rm /etc/y` are allowed). Such a delete with an
  unresolved path, or paths from stdin (`xargs`), is not blocked. A write into a protected
  path (`cp`, a redirect, `mv` into it) is not a delete and not covered.
- The lexer handles quoting, env prefixes (also after `env --`, `env -S`, `sudo`, `time`, `!`,
  `if` and `{`), `sudo`, `command`, `env`, `nice`, `timeout`,
  absolute paths, `bash -c` and `eval` (to a depth limit), `function NAME { ... }` bodies (checked
  like a brace group), `git -C`, `xargs`, chains and
  heredocs. It **fails closed narrowly**: a command it cannot resolve (a variable path, a
  command past the size or nesting limit) is blocked only when it mentions something a rule
  covers, with "use a simple literal command". An unrelated command is never blocked for
  being complex.
- `<state root>/guard.json` turns rules off: `{"rules": {"process-kill": {"enabled": false}}}`.
  A missing, unreadable, oversize or invalid file leaves every rule on. There are no custom
  patterns.

## Grants

- A block makes a **pending grant** for that worker, tool, cwd and normalised command
  (blanks outside quotes collapsed) and names a six-character ID in its message. The
  worker asks its master with `send master`; the master looks with
  `questmaster guard list <worker>` and runs `questmaster guard approve <worker> <grant>`
  (or `guard deny`). The worker then retries the exact same call, which runs **once**.
  The block message and the worker prompt both say that the grant covers the whole call, so a
  worker that needs only one step of a compound command runs that step alone first.
- Stored in `<state root>/<worker>/guard-grants.json` (0600; flock on `guard-grants.lock`;
  atomic write; at most 32 grants and 256 KiB). A pending grant lasts 1 hour; an approved
  one 10 minutes from approval. A grant belongs to one worker and one call.
- **Who may decide:** the worker's `parent_session`, or a caller outside any Questmaster
  session (the user in an ordinary terminal). A worker cannot approve itself, a sibling or
  another master cannot, and neither can a shell tab inside Questmaster, which counts as a
  session. The caller is `QUESTMASTER_SESSION`, else tmux discovery as `send` does; a set
  but unresolvable session is refused rather than read as the user.
- The worker's `state.jsonl` records `guard_block`, `guard_use`, `guard_approve` and
  `guard_deny` events (`rule`, `grant`, `tool`, `cwd`, `command` cut at 300 bytes, `by`).
- **Every block is in the Worker Log.** `workerfeed.RecordGuardBlockAt` writes the
  `guard_block` event and its feed entry (kind `guard`) in one state write, which also
  advances `last_chat_at` so the app pulls it at once. The entry's text is the command:
  credentials redacted (`workerfeed.RedactCredentials`), its first line, cut at 200
  characters with an ellipsis (a patch shows its delete line). Its `reason` is the rule
  and its `grant` the approval ID, omitted when the grant file could not be written; the
  block still shows. A repeat of the same call adds its own entry under the same grant.
  Approvals, denials and uses are not shown; they stay in the event log and `guard list`.
  The app draws the entry as a Status line (`app-surfaces` `references/worker-log.md`),
  and `qm session read` and `qm worker log` show it as `Blocked by [Guard]: <command> (<rule>) — grant <id>`.
  A Pi worker's `qm session read` returns Pi's own recent lines, which show the call only as failed,
  so it appends the worker's newest five guard entries after them, as it does mode switches.

## Changing it

- A new rule needs an ID in `rules.go`, a doc row here, the prompt rules in
  `internal/agent/prompts/{worker,master}.md` and table tests in `internal/guard`. Its
  blocks reach the Worker Log through `decide` with no further change;
  `TestEveryBlockReachesTheWorkerLog` pins each harness's call shape.
- Keep the harnesses in step: a hook-format change touches `check.go` `Output`, the
  installers, the Pi handler and `testdata/pi_guard.mjs`, which runs the real binary.
- Run `go test -p 2` on `internal/guard`, `cmd`, `internal/hooks` and `internal/agent`.
  Tests use a temporary `HOME` and state root, never the real `~/.claude`, `~/.codex` or
  `~/.pi`. The temp directories are an injected field (`Env.TempDirs`, `Options.TempDirs`),
  so a fixture under `t.TempDir()` is not inside them on Linux, where it sits in `/tmp`.
