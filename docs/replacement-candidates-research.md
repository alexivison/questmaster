# What should Questmaster replace?

**Verdict: two things now.** Replace Go 1.25 with Go 1.27, because 1.25 no longer gets security fixes. Add link checks to our own Swift wrapper around the bundled terminal (GhosttyKit). Next, replace the GhosttyKit binary itself, and move the socket notes out of `AGENTS.md`. The home-made Swift test runner is worth a trial of Swift Testing, not a commitment. Leave the JSON state files, the Go↔Swift contract and tmux alone. MarkdownUI has to go eventually, but its successor is not ready.

Research date: 2026-12-22, against Questmaster `2f31e61`. "Since October" means the 575 commits since 2026-10-01. A separate reviewer agent checked every candidate and its evidence, and found the Go one. This was done on Linux, so nothing in Swift was built or run. Sources marked † are secondary. tmux has [its own report](tmux-alternatives-research.md).

## Ranking

| # | Part today | Replace with | Verdict |
| --- | --- | --- | --- |
| 1 | Go 1.25 in CI and as the minimum in `go.mod` | Go 1.27 | **Should, now** |
| 2 | GhosttyKit built from Ghostty `0071971b` (2026-05-14) | Checked links in the wrapper, then a scripted build of v1.4.0 or later | **Should: links now, binary next** |
| 3 | Socket notes in `AGENTS.md` | The same notes in a skill reference | **Should, small** |
| 4 | Home-made Swift test runner | Swift Testing | **Try it first** |
| 5 | MarkdownUI 2.4.1 | Textual | **Not yet** |
| 6 | JSON state files with file locks | SQLite | **Should not** |
| 7 | Hand-written Go↔Swift contract | Generated types | **Should not** |
| 8 | Installing by building from source | Signed, prebuilt app | **Should not, until others use it** |

## 1. Go 1.25: should replace now

**Evidence**

- CI pins `1.25.x` in two places, and `go.mod` allows 1.25.7 or later.
- Go 1.25 [lost support when 1.27 came out](https://devblogs.microsoft.com/go/go-1-27-0-1-microsoft-build-now-available/).† Its last release, 1.25.14, is from 2026-08-18, the same day as 1.27.0. Go 1.27 has had five patch releases since, and 1.25 none ([versions](https://proxy.golang.org/golang.org/toolchain/@v/list); dates from the same proxy).
- `govulncheck`, Go's official scanner, finds 14 known standard-library flaws that Questmaster's code can reach on 1.25.14, and none on 1.27.5. Most are in `net/http`. The scanner follows possible calls; it does not show that anyone could exploit them here.
- `go vet` and the full Go test suite pass on 1.27.5 on Linux, also with the `go.mod` minimum raised to 1.27.5. The tmux integration tests were not turned on.

**Pros:** closes those flaws and tests the version people are likely to build with, since the README installs Go through Homebrew. **Cons:** someone with an older Go needs a one-time toolchain download, which Go 1.21 and later do by themselves unless `GOTOOLCHAIN=local` is set. macOS was not tested.

**First step:** set the `go.mod` minimum to 1.27.5 and have both CI jobs read it with `go-version-file: go.mod`, so the two cannot drift apart. Update the version named in the README (twice) and in `check-build-requirements.sh`. The `go.mod` change matters because users build the app themselves.

## 2. GhosttyKit: should replace, links first

The app embeds a prebuilt `GhosttyKit.xcframework`, published in June and unchanged since. The candidate is a newer build of the same engine, not another terminal.

**Evidence**

- The release names its source as Ghostty `0071971b`, dated 2026-05-14. Ghostty v1.4.0 is dated 2026-10-27 and is 2,326 commits ahead.
- [Ghostty's advisory](https://github.com/ghostty-org/ghostty/security/advisories/GHSA-cw69-wm67-5pv8) (moderate, CVSS 6.3) covers opening links printed by a program on macOS. The user has to Command-click the link. In our app tmux sits in between: from its source, it passes such links to our terminal by default only from version 3.8, and the click needs Shift as well. None of this was tested live.
- [The fix](https://github.com/ghostty-org/ghostty/commit/54fe8e1) puts its checks in Ghostty's own macOS app, which Questmaster does not use. A new binary therefore does not fix this by itself. Our wrapper needs equivalent checks, and can get them with either binary.
- Our build also contains the code behind two memory errors fixed in v1.4.0: [a use-after-free when setting a selection](https://github.com/ghostty-org/ghostty/commit/ab82b8ab7) and [a crash after narrowing the terminal](https://github.com/ghostty-org/ghostty/commit/e6db5b633). We did not try to trigger either one.
- The release notes say the rebuild recipe is in `app/Vendor/GhosttyKit-0.8.0`. That folder has only a licence and five Swift files, now and in its git history.

**Pros:** more than five months of fixes; the new engine marks program-made links, so the wrapper can treat them differently from plain ones; later updates become routine.

**Cons**

- The C API changed. Clipboard reading and confirmation have new signatures, so the 2,028-line wrapper needs edits.
- Ghostty calls this API internal and not designed for external use, so each update can break it. The documented `libghostty-vt` library is terminal logic without the macOS view, so it is not a drop-in replacement.
- v1.4.0 needs Zig 0.17.0 (ours used 0.15.2), and whoever builds it needs full Xcode.

**Alternative source:** [libghostty-spm](https://github.com/Lakr233/libghostty-spm) publishes prebuilt packages of recent Ghostty snapshots. It saves the build work, but adds its own patches, needs Swift tools 6.2 (this package is on 5.9), and is a third party to trust. A scripted build of our own is the better default.

**First step:** add the link checks to the wrapper, for every link, since the current engine does not say which ones a program made. Then script the v1.4.0 build.

## 3. Socket notes in `AGENTS.md`: should move

`AGENTS.md` is 20,477 bytes and its test allows 20,480, so the next addition must cut something. About 4,000 bytes of it describe individual socket payloads and requests, which matter only to someone changing them. 114 commits since October touch the file, and it is loaded into agent sessions in this repo.

**Pros:** frees about a fifth of the file and shortens every agent's starting context. **Cons:** an agent must open the reference when it needs it.

**First step:** move the notes to a `tmux-lifecycle` reference, leaving the versioning rule and a pointer.

## 4. Swift test runner: try Swift Testing first

App tests are a hand-kept list of 384 functions in `LogicSelfTests.swift`, compiled into debug builds of the app. A second runner starts the app to run them.

**Evidence**

- The file has 16,060 lines, the most in the repo. Of the 575 commits since October, about 218 touch it, more than any other file.
- The runner exits at the first failure, so one CI run reports one broken app test.
- "Native App tests" was the slowest job in 29 of the last 30 successful pushes to `main`.
- App tests failed in 25 of the 93 failed CI runs whose logs were read. That is 12 distinct tests; one layout test accounts for 8 runs, and some runs were deliberate experiments. Go tests failed in more of them.
- [Swift Testing ships with Apple's Command Line Tools](https://github.com/swiftlang/swift-testing/blob/main/Documentation/Distributions.md) from version 16, so contributors would not need full Xcode. Swift packages can test executable targets [since tools version 5.5](https://github.com/swiftlang/swift-package-manager/blob/main/CHANGELOG.md).

**Pros:** every failure in one run, tests found without a list, parameterised tests, and test code out of the app target.

**Cons**

- The main gains are cheap without it: the current runner could collect failures instead of exiting, and the file can be split with extensions. It can already run chosen tests by name.
- It will not fix slow or flaky tests. In one sampled run the app tests took 204 seconds; 20 of the 384 took 138 of them, and two sprite tests took 60.
- A third to a half of the cases use windows, run loops or bitmaps. They need the main thread and must run one at a time. Whether they work under `swift test` with only the Command Line Tools is untested.
- The current runner names a test that hangs for 120 seconds, even if it blocks the main thread. Check in the trial that Swift Testing can do the same.
- The 118 Core suites are about 28,000 lines, and most have their own check function that exits the process, so moving them is real work.

**First step:** make the current runner report every failure, split the file, and speed up the two sprite tests. Then try Swift Testing on a Mac with one Core suite and five window tests. Move the rest only if those pass on CI.

## 5. MarkdownUI: not yet

It draws Markdown artifacts and the master chat.

**Evidence:** its [README](https://github.com/gonzalezreal/swift-markdown-ui) says it is in maintenance mode and points to [Textual](https://github.com/gonzalezreal/textual). Textual is at 0.5.0, needs macOS 15, and its last commit is from 2026-06-15. Questmaster supports macOS 14.

**Pros of moving:** a successor by the same author, with native text selection. **Cons:** drops macOS 14 and swaps a finished library for a pre-1.0 one that has been quiet for six months. Textual also uses a different parser from our page splitting, so the two could disagree about where blocks end.

**Replace when** the app drops macOS 14 and Textual reaches 1.0, or when a macOS release breaks MarkdownUI. The last macOS 14 update we found is from 6 August,† so the first condition may come soon.

## 6. JSON state files: should not replace

**For SQLite:** transactions across files and simple queries. Lock files have needed fixes, such as #784 and #699.

**Against:** the current design is fast enough. `scripts/bench-hook.sh` measured a 95th percentile of about 4 to 6 ms per hook, and 4.2 ms in one run with a competing writer, against a 20 ms budget (60 samples per run, on Linux). The files can be read by hand, and file watching depends on them. A move would touch `internal/state` (9,317 lines), need a data migration, and add either cgo or a large dependency.

**Reconsider if** a hook goes over budget on a Mac, or a feature needs updates across many sessions at once.

## 7. Go↔Swift contract: should not replace

**For generated types:** `ServeContract.swift`, `TrackerModels.swift` and the fixture tests would need less hand work; 53 commits since October touched the golden files.

**Against:** the 54 shared golden files already catch drift, and the contract test caught a real one in the CI logs (a `worker_feed` field that did not decode). Many fields are optional by design so that old apps keep working, and generators would still leave that judgement to people. It would also add a build tool. Generators were not tried.

**Reconsider if** a mismatch reaches a release, or a second client appears.

## 8. Building from source: should not replace yet

**For a signed app:** no Go or Swift tools needed to install. **Against:** it needs a paid Apple developer account, notarisation and a release process. The bundle is ad-hoc signed today, and the repository shows no stars or forks, so there is little sign of outside users. **Reconsider when** someone who does not build software wants to use it.
