# Watcher

- `o` opens the cursor row's PR page, as a click does. `d` opens its diff in the terminal. Return and keypad Enter
  are unbound in Watcher. `y` copies the PR ID (`host/owner/repo#number`), and `Y` copies its URL. A right-click on a row
  offers the same, and `r`'s refresh (`RowMenu.pullRequest`); an item picks the row first. A row with no page offers only its ID and the refresh.
- Settings → Display, in its Watcher section, saves the reviewer command as it is edited. The default is `tuicr pr`. The PR URL is passed as
  the final argument. A review pane is tagged by PR and command in the attached tmux session. Reopening it selects the
  same pane while it is live, including after a window rename. A successful quit closes the review pane and its window
  if it was the only pane. A failed reviewer keeps its output in the pane and restarts there on the next `d`.
- The Battle Report opens the same reviewer, tagged the same way, as a window of its own terminal's session (`dashboard.md`, *Diffs*).

- Watcher's rows list the pull requests the followed session watches: the switch in flight, else the attached session (`RuntimeStore.followedSessionID`), so a click shows the clicked session's pull requests at once, and a failed or cancelled attach returns to the attached session's. Core decides what a row shows
  (`PullRequestDisplayRow`); `WatcherRow` only draws it. The first line is the git state, `#number` and the title. The
  second line is the review glyph, `CI`, the diff counter, then the author and the watchers at the right edge. The review
  glyph is a check ring (approved), an empty amber ring (waiting, or no review yet), a red X ring (changes requested) or
  the grey speech bubble (a commented review, `PullRequestArt.swift`). The marks (git icon, review glyph, `CI` colour, the dimmed grey of a stale row) are Core's (`PullRequestDisplayRow.gitMark`, `reviewMark`, `ciTone`, `PullRequestFace.swift`; `dimsTitle` dims the title with them); the Battle Report's pull request lines and its pane's rows draw the same ones. The author is the login the backend sends, which
  it omits for the viewer's own pull requests, and an inaccessible row shows none. A hairline divider sits between the
  author and the watchers only when both show. One watcher shows its logo and title. Two or more
  show their logos, up to four, overlapping (`WatcherMetrics.stackSpacing`), with `+n` for the rest; the tooltip names every watcher. Under a
  squeeze the watcher title truncates first, then the author, and the counters never truncate. A stale or inaccessible
  row draws its semantic colours in the look's icon colour.

- An open or draft PR with merge conflicts shows the changes-requested ring (the red X ring, `ringChanges` in `gitRed`) in
  its git glyph's place on the first line, as GitHub marks merge conflicts, with the tooltip “Has merge conflicts”. It
  replaces the open or draft glyph and adds no element; a red-tinted git glyph read as the closed one. Core's
  `PullRequestDisplayRow.gitLook` decides whether the icon is normal or conflicting; `WatcherRow` only draws it.
  Closed and merged PRs never show conflicts. Stale and inaccessible rows retain the dimming rule above.
  A watched PR gaining conflicts sends one ordinary `conflicts` event alert, including when first observed on the
  first poll; resolution sends nothing. GitHub's temporary `UNKNOWN` retains the last known conflict value.
- A just-watched PR the daemon hasn't polled yet has no status (`PullRequestDisplayRow.isLoading`, decided in Core). Its row
  is a skeleton until the first poll: ghost bars for the git glyph, the number and the title, then for the review glyph and
  the counters. Nothing real shows, not even the number or the watchers, so the row doesn't fill in piece by piece. The bars breathe
  in `SkeletonPulse` (`WatcherMetrics.skeleton*`). An inaccessible PR has a status and is never loading.
- **Margins.** A row sits `WatcherMetrics.inset` (`PanelMetrics.contentInset`, 20) in from the panel's edges on both sides, and
  the first row sits `PanelHeaderMetrics.contentGap` (20) under the title's text frame, `bodyTopInset` (10) under the bar. The
  list passes `SectionedList(indicators: .never)`, not the default `.hidden`, so its rows keep that width while it scrolls, as they do when it doesn't overflow.
