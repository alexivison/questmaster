---
name: questmaster-write-quest
description: >-
  Use when creating or refining a project quest with Questmaster's `quest` CLI.
  Choose add versus edit, preserve existing fields, assign optional project and
  tags intentionally, and verify the saved result. Not for general task planning.
---

# Create or refine a Questmaster quest

Use this skill when the user asks to record or change work in Questmaster's project quest list.

- For likely existing work, inspect `questmaster quest ls`; narrow it with `--project`
  or `--search` when useful. Edit the matching quest instead of adding a duplicate.
  Add a quest for distinct work.
- Keep the user's scope and decisions. Write only enough detail to make the requested
  work understandable, including acceptance details the user supplied. A short quest
  needs no fixed template, and missing requirements should not be invented.
- Project, type, and size are optional. `questmaster quest add` tries to infer a
  project from the session cwd or current directory; it leaves the quest
  unassigned if neither resolves. Use `--project <path>` when the work belongs
  elsewhere or inference fails. `questmaster quest start` requires a project.
  On edit, omit `--project` to keep the current project; pass
  `--project ""` only to clear it.
- Supported type tags are `bug`, `improvement`, `feature`, `research`, `decision`,
  and `cleanup`; size is `S`, `M`, or `L`. Choose only tags supported by the request.
  On edit, `--type` replaces the full type set and `--size` replaces the size.
  Omitted flags preserve existing values; `--type ""` and `--size ""` clear them.
- Add supporting files or images with repeatable `--attach <path>` on add or edit (up to 20 files per quest, 25 MiB each).
  Files are copied into quest storage; `quest ls` returns their IDs, names and stored paths.
  Remove a copy with `questmaster quest edit <id> --detach <attachment-id>`; omitted attachment flags preserve files.
- Link pull requests by hand with repeatable `--pr <owner/repo#N or URL>` on add or edit; refs are stored as `pr watch` keys
  and repeats collapse. On edit, `--pr` replaces the whole list and `--pr ""` clears it; omit it to keep the list.
- `questmaster quest edit <id> --content ...` replaces the full quest content.
  Preserve relevant existing details when rewriting it, and change content only when
  requested or needed to reflect the user's stated change. Use `--file` when content
  is more practical to provide from a file or stdin.

After `questmaster quest add` or `questmaster quest edit`, inspect the returned quest
object. Confirm its content, project, tags, size, and ID reflect the request; use
`questmaster quest ls <id>` if a separate read helps confirm the saved result.

## Choosing a size

Respect explicit user estimates and size the remaining requested work. For a
research or design quest, estimate that deliverable rather than its possible
future implementation. Revisit an existing size when the remaining scope changes
or the user asks for re-estimation.

- **S:** one focused behavior or bounded investigation using existing patterns.
  Straightforward changes across models and views can still be small.
- **M:** several coordinated behaviors, a substantial bounded investigation, or a
  new shared mechanism.
- **L:** broad, multi-stage work, a major migration, or substantial architectural
  or lifecycle changes.

Uncertainty and pending decisions do not by themselves justify M. Estimate scope,
not file count or a target distribution. If the scope is too unclear for a useful
estimate, leave size unset and identify what is missing instead of defaulting to M.
