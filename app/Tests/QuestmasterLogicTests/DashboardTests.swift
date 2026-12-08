import Foundation
import QuestmasterCore

struct DashboardTests {
    static func run() {
        plainTextDropsMarkdownSyntaxAndKeepsTheWords()
        plainTextRunsBlocksTogetherAndLeavesPlainTextAlone()
        lastMessageDecodesOptionally()
        groupsFollowTheTrackerOrderWithWorkersUnderTheirMaster()
        aPullRequestShowsOnceOnItsNewestWatcher()
        pullRequestsOnlyShowOnSessionsOnThePage()
        pullRequestsSortLikeTheWatcher()
        masterTextIsTheLatestMessageThenTheNarration()
        workerTextSharesThreeLinesAmongItsNewestEntries()
        runtimeComesFromTheWorkerTagsSource()
        ageReadsInDaysHoursAndMinutes()
        recentLinesFoldOneWorkersRunsApartFromTheOthers()
        storeReadsOncePerMasterOnlyWhileShown()
        storeBuildsWorkerLinesFromTheFeedAndLeavesThinkingOut()
        storeAssignsPullRequestsFromItsReads()
        storeDropsAMasterThatLeavesAndItsLateResponses()
        navigationDashboardModeIsLikeZenModeButKeepsTheLayout()
        print("DashboardTests: all tests passed")
    }

    // MARK: - Plain text

    private static func plainTextDropsMarkdownSyntaxAndKeepsTheWords() {
        let cases: [(String, String)] = [
            ("**Done.** The `build` is _green_ and *fast*.", "Done. The build is green and fast."),
            ("# Plan\n\n## Next\ntext", "Plan Next text"),
            ("- one\n- two\n* three\n+ four\n1. five\n2) six", "one two three four five six"),
            ("- [x] shipped\n- [ ] pending", "shipped pending"),
            ("> quoted\n> > nested", "quoted nested"),
            ("See [the docs](https://example.com/a_b) and ![logo](x.png).", "See the docs and logo."),
            ("```swift\nlet a = 1\n```\nafter", "let a = 1 after"),
            ("~~old~~ new", "old new"),
            ("a <b>bold</b> <br/> tag", "a bold tag"),
            ("---\ntext\n***", "text"),
            ("| a | b |\n|---|---|\n| 1 | 2 |", "| a | b | | 1 | 2 |"),
            ("__strong__ and snake_case_name and my_var_x", "strong and snake_case_name and my_var_x"),
            ("2 * 3 * 4 = 24", "2 * 3 * 4 = 24"),
        ]
        for (markdown, expected) in cases {
            let actual = DashboardPlainText.strip(markdown)
            expect(actual == expected, "stripping \(markdown.debugDescription) gave \(actual.debugDescription), wanted \(expected.debugDescription)")
        }
    }

    private static func plainTextRunsBlocksTogetherAndLeavesPlainTextAlone() {
        expect(DashboardPlainText.strip("first\n\n\nsecond\r\nthird") == "first second third", "paragraphs and line breaks run together")
        expect(DashboardPlainText.strip("   \n\n") == "", "blank text strips to nothing")
        expect(DashboardPlainText.strip("") == "", "empty text strips to nothing")
        expect(DashboardPlainText.strip("Just a sentence, plain.") == "Just a sentence, plain.", "plain text passes through")
    }

    // MARK: - Wire

    private static func lastMessageDecodesOptionally() {
        func decode(_ message: Any?) -> TrackerSession {
            var object: [String: Any] = ["id": "m", "status": "active", "worker_count": 0, "elapsed_ms": 0]
            if let message { object["last_message"] = message }
            let data = try! JSONSerialization.data(withJSONObject: object)
            return try! JSONDecoder().decode(TrackerSession.self, from: data)
        }
        let with = decode(["text": "Hello **there**", "at": "2026-12-08T01:02:03Z"])
        expect(with.lastMessage?.text == "Hello **there**", "the message text decodes verbatim")
        expect(with.lastMessage?.at == date("2026-12-08T01:02:03Z"), "the message time decodes")
        expect(decode(nil).lastMessage == nil, "an older daemon sends no message")
        expect(decode(["text": "x", "at": "not a time"]).lastMessage == nil, "a bad time drops the message instead of failing the row")
        expect(decode(["text": 5]).lastMessage == nil, "a malformed message drops instead of failing the row")
    }

    // MARK: - Groups

    private static func groupsFollowTheTrackerOrderWithWorkersUnderTheirMaster() {
        let repos = [
            TrackerRepo(id: "a", name: "A", sessions: [
                master("m1"), worker("w1a", of: "m1"), master("m2"), worker("w2a", of: "m2"), worker("w1b", of: "m1"),
                TrackerSession(id: "sh", title: "shell", repoName: "A", agent: "shell", role: "shell"),
            ]),
            TrackerRepo(id: "b", name: "B", sessions: [master("m3"), worker("orphan", of: "gone")]),
        ]
        let page = DashboardModel.build(repos: repos, pullRequests: [], workerLines: [:], calendar: tokyo)
        expect(page.masterIDs == ["m1", "m2", "m3"], "one group per master, in the tracker's order, got \(page.masterIDs)")
        expect(page.groups[0].workers.map(\.id) == ["w1a", "w1b"], "a master's workers keep the tracker's order")
        expect(page.groups[1].workers.map(\.id) == ["w2a"], "workers go to their own master")
        expect(page.groups.flatMap(\.rows).map(\.id).contains("sh") == false, "a shell has no row")
        expect(page.groups.flatMap(\.rows).map(\.id).contains("orphan") == false, "a worker whose master isn't listed has no group")
        expect(page.groups[0].master.kind == .master && page.groups[0].workers[0].kind == .worker, "row kinds")
        expect(DashboardModel.build(repos: [], pullRequests: [], workerLines: [:], calendar: tokyo).isEmpty, "no masters is an empty page")
    }

    // MARK: - Pull requests

    private static func aPullRequestShowsOnceOnItsNewestWatcher() {
        let repos = [TrackerRepo(id: "a", name: "A", sessions: [master("m"), worker("w1", of: "m"), worker("w2", of: "m")])]
        let rows = [
            pr(1, watchers: [("m", "2026-12-01T10:00:00Z"), ("w1", "2026-12-01T12:00:00Z"), ("w2", "2026-12-01T11:00:00Z")]),
            pr(2, watchers: [("w2", "2026-12-01T09:00:00Z")]),
            pr(3, watchers: [("m", "2026-12-01T09:00:00.500Z"), ("w1", "2026-12-01T09:00:00Z")]),
        ]
        let page = DashboardModel.build(repos: repos, pullRequests: rows, workerLines: [:], calendar: tokyo)
        func numbers(_ id: String) -> [Int] { page.groups[0].rows.first { $0.id == id }!.pullRequests.map(\.pullRequest.number) }
        expect(numbers("w1") == [1], "PR 1 goes to its newest watcher, w1, got \(numbers("w1"))")
        expect(numbers("w2") == [2], "PR 2 goes to its only watcher")
        expect(numbers("m") == [3], "a fractional-second added_at counts, so m is newer than w1 for PR 3")
        let all = page.groups.flatMap(\.rows).flatMap(\.pullRequests).map(\.pullRequest.number).sorted()
        expect(all == [1, 2, 3], "each PR shows exactly once, got \(all)")

        let tied = DashboardModel.build(repos: repos, pullRequests: [pr(4, watchers: [("w2", "2026-12-01T09:00:00Z"), ("m", "2026-12-01T09:00:00Z")])], workerLines: [:], calendar: tokyo)
        expect(tied.groups[0].rows.first { $0.id == "w2" }!.pullRequests.count == 1, "a tie goes to the watcher listed first")
    }

    private static func pullRequestsOnlyShowOnSessionsOnThePage() {
        let repos = [
            TrackerRepo(id: "a", name: "A", sessions: [master("m1"), worker("w1", of: "m1")]),
            TrackerRepo(id: "b", name: "B", sessions: [master("m2")]),
        ]
        let rows = [
            pr(1, watchers: [("ghost", "2026-12-01T12:00:00Z"), ("m1", "2026-12-01T10:00:00Z")]),
            pr(2, watchers: [("ghost", "2026-12-01T12:00:00Z")]),
            // The same PR read through two masters: m1's read lists m1 only, m2's lists m2, newer.
            pr(3, watchers: [("m1", "2026-12-01T10:00:00Z")]),
            pr(3, watchers: [("m2", "2026-12-01T11:00:00Z")]),
        ]
        let page = DashboardModel.build(repos: repos, pullRequests: rows, workerLines: [:], calendar: tokyo)
        let m1 = page.groups[0].master.pullRequests.map(\.pullRequest.number)
        let m2 = page.groups[1].master.pullRequests.map(\.pullRequest.number)
        expect(m1 == [1], "a watcher off the page doesn't take the PR; PR 2 shows nowhere, got \(m1)")
        expect(m2 == [3], "two reads of one PR count once, on the newest watcher across both, got \(m2)")
    }

    private static func pullRequestsSortLikeTheWatcher() {
        let repos = [TrackerRepo(id: "a", name: "A", sessions: [master("m")])]
        let rows = [
            pr(1, watchers: [("m", "2026-12-01T10:00:00Z")], state: "merged"),
            pr(2, watchers: [("m", "2026-12-01T10:00:00Z")], state: "open"),
            pr(3, watchers: [("m", "2026-12-01T10:00:00Z")], state: "closed"),
        ]
        let page = DashboardModel.build(repos: repos, pullRequests: rows, workerLines: [:], calendar: tokyo)
        expect(page.groups[0].master.pullRequests.map(\.pullRequest.number) == [2, 3, 1], "open, closed, then merged, as the Watcher orders them")
        expect(page.groups[0].master.pullRequests.allSatisfy { $0.watcherTags.isEmpty }, "the row owns its PRs, so no watcher tag shows")
    }

    // MARK: - Text

    private static func masterTextIsTheLatestMessageThenTheNarration() {
        let at = date("2026-12-08T01:02:03Z") // 10:02 in Tokyo
        let chat = date("2026-12-08T00:02:03Z")
        var message = master("m", narration: "narration text", lastChatAt: chat)
        message.lastMessage = TrackerMessage(text: "**Merged** the PR.\n\n- tests pass", at: at)
        let lines = DashboardModel.masterLines(of: message, calendar: tokyo)
        expect(lines.count == 1, "a master has one text block")
        expect(lines[0].line.segments.map(\.text) == ["Merged the PR. tests pass"], "the message shows as plain text, got \(lines[0].line.segments.map(\.text))")
        expect(lines[0].line.time == "10:02", "the message's own time, in the calendar's zone, got \(lines[0].line.time)")
        expect(lines[0].lineLimit == 3 && !lines[0].line.showsName, "three lines, with no name")

        let narrating = DashboardModel.masterLines(of: master("m", narration: "Working on `foo`", lastChatAt: chat), calendar: tokyo)
        expect(narrating[0].line.segments.map(\.text) == ["Working on foo"], "with no message the narration shows, stripped")
        expect(narrating[0].line.time == "09:02", "the narration's time is the row's last chat time, got \(narrating[0].line.time)")
        expect(DashboardModel.masterLines(of: master("m", narration: "x"), calendar: tokyo)[0].line.time == "", "no time known shows none")
        expect(DashboardModel.masterLines(of: master("m"), calendar: tokyo).isEmpty, "no message and no narration shows no text")
        var blank = master("m")
        blank.lastMessage = TrackerMessage(text: " \n ", at: at)
        expect(DashboardModel.masterLines(of: blank, calendar: tokyo).isEmpty, "a message that strips to nothing shows no text")
    }

    private static func workerTextSharesThreeLinesAmongItsNewestEntries() {
        func line(_ id: String, _ kind: WorkerChatLineKind) -> WorkerChatLine {
            WorkerChatLine(id: id, time: "09:00", agent: "codex", segments: [WorkerChatSegment(id, .normal)], kind: kind, showsName: false)
        }
        func limits(_ kinds: [WorkerChatLineKind]) -> [Int] {
            DashboardModel.workerTextLines(from: kinds.enumerated().map { line("l\($0.offset)", $0.element) }).map(\.lineLimit)
        }
        expect(DashboardModel.workerTextLines(from: []).isEmpty, "no feed lines show no text")
        expect(limits([.speech]) == [3], "a lone message takes all three lines")
        expect(limits([.uncut]) == [1], "a lone status line is one line")
        expect(limits([.uncut, .speech]) == [1, 2], "status then message: one and two")
        expect(limits([.report, .uncut]) == [2, 1], "a report followed by status: two and one")
        expect(limits([.speech, .speech]) == [1, 2], "two messages: the newer takes the spare line")
        expect(limits([.uncut, .uncut]) == [1, 1], "two uncut lines take one each")
        expect(limits([.uncut, .uncut, .uncut]) == [1, 1, 1], "three uncut lines fill the budget")
        expect(limits([.speech, .uncut, .speech]) == [1, 1, 1], "three entries leave no spare line")
        let many = DashboardModel.workerTextLines(from: (0..<6).map { line("l\($0)", .uncut) })
        expect(many.map(\.id) == ["l3", "l4", "l5"], "only the newest three entries show, oldest first, got \(many.map(\.id))")
    }

    private static func runtimeComesFromTheWorkerTagsSource() {
        let reported = TrackerSession(id: "w", title: "w", repoName: "A", role: "worker", parentID: "m", model: "opus", reasoningEffort: "high", requestedModel: "ignored")
        let requested = TrackerSession(id: "w2", title: "w2", repoName: "A", role: "worker", parentID: "m", requestedModel: "sonnet", requestedReasoningEffort: "low")
        let bare = TrackerSession(id: "w3", title: "w3", repoName: "A", role: "worker", parentID: "m")
        let repos = [TrackerRepo(id: "a", name: "A", sessions: [master("m"), reported, requested, bare])]
        let page = DashboardModel.build(repos: repos, pullRequests: [], workerLines: [:], calendar: tokyo)
        let workers = page.groups[0].workers
        expect(workers[0].runtime == ["opus", "high"] && workers[0].runtimeLabel == "opus \u{00B7} high", "the reported model and effort, got \(workers[0].runtime)")
        expect(workers[1].runtime == ["sonnet", "low"], "the requested ones when none were reported")
        expect(workers[2].runtime.isEmpty && workers[2].runtimeLabel.isEmpty, "nothing known shows no pill")
    }

    private static func ageReadsInDaysHoursAndMinutes() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func label(_ seconds: Double) -> String { DashboardAge.label(since: now.addingTimeInterval(-seconds), now: now) }
        expect(label(30) == "0m", "under a minute is 0m")
        expect(label(40 * 60) == "40m", "minutes")
        expect(label(3 * 3600 + 40 * 60 + 59) == "3h 40m", "hours and minutes")
        expect(label((2 * 24 + 3) * 3600 + 40 * 60) == "2d 3h 40m", "days, hours and minutes")
        expect(label(24 * 3600) == "1d 0h 0m", "a whole day keeps its zeros")
        expect(label(-500) == "0m", "a time in the future reads 0m")
    }

    // MARK: - Recent lines

    private static func recentLinesFoldOneWorkersRunsApartFromTheOthers() {
        let store = WorkerChatStore(calendar: tokyo)
        let sessions = [master("m"), worker("w1", of: "m"), worker("w2", of: "m")]
        let request = store.sync(selectedSessionID: "m", sessions: sessions, isVisible: true)!
        // w1's casts are split by w2's lines in the All view; its own lines fold across them.
        _ = store.receive(WorkerFeedPayload(entries: [
            entry(0, "w1", "action", "Bash"),
            entry(1, "w2", "say", "hello"),
            entry(2, "w1", "action", "Edit"),
            entry(3, "w1", "say", "thinking about it"),
            entry(4, "w1", "thinking", "hmm"),
        ]), for: request)
        let mine = store.recentLines(forWorker: "w1", limit: 5)
        expect(mine.map { $0.segments.map(\.text).joined() } == ["Cast [Bash] [Edit]", "thinking about it", "hmm"], "w1's own run folds and no line names it, got \(mine.map { $0.segments.map(\.text).joined() })")
        let withoutThinking = store.recentLines(forWorker: "w1", limit: 5, excluding: [.thinking])
        expect(withoutThinking.count == 2, "an excluded action leaves the fold, got \(withoutThinking.count)")
        expect(store.recentLines(forWorker: "w1", limit: 1).count == 1 && store.recentLines(forWorker: "w1", limit: 0).isEmpty, "the limit takes the newest lines")
        expect(store.recentLines(forWorker: "nobody", limit: 3).isEmpty, "an unknown worker has none")
    }

    // MARK: - Store

    private static func storeReadsOncePerMasterOnlyWhileShown() {
        let store = DashboardStore(calendar: tokyo)
        let repos = group(masters: ["m1", "m2"], rev: "1")
        expect(store.sync(repos: repos, isVisible: false).isEmpty, "a hidden page reads nothing")
        let first = store.sync(repos: repos, isVisible: true)
        expect(first.feeds.map(\.masterID).sorted() == ["m1", "m2"], "each master's feed is read once")
        expect(first.pullRequests.map(\.sessionID).sorted() == ["m1", "m2"], "each master's pull requests are read once")
        expect(store.sync(repos: repos, isVisible: true).isEmpty, "nothing new, nothing to read while the reads are out")
        for request in first.feeds { _ = store.receive(WorkerFeedPayload(), for: request) }
        for request in first.pullRequests { _ = store.apply([], for: request) }
        expect(store.sync(repos: repos, isVisible: true).isEmpty, "answered reads are not asked again")
        _ = store.sync(repos: repos, isVisible: false)
        let shownAgain = store.sync(repos: repos, isVisible: true)
        expect(shownAgain.feeds.count == 2 && shownAgain.pullRequests.count == 2, "showing the page again reads what moved")
        expect(shownAgain.feeds.allSatisfy { $0.jsonObject(id: "x")["method"] as? String == "worker_feed" }, "feed requests are the Worker Log's")
    }

    private static func storeBuildsWorkerLinesFromTheFeedAndLeavesThinkingOut() {
        let store = DashboardStore(calendar: tokyo)
        let repos = group(masters: ["m"], workers: ["w1", "w2"])
        let requests = store.sync(repos: repos, isVisible: true)
        _ = store.receive(WorkerFeedPayload(entries: [
            entry(0, "w1", "status", "working"),
            entry(1, "w1", "say", "on it"),
            entry(2, "w1", "thinking", "hidden"),
            entry(3, "w2", "action", "Bash"),
        ]), for: requests.feeds[0])
        let workers = store.page.groups[0].workers
        expect(workers[0].lines.map(\.line.time) == ["09:00", "09:00"], "w1 shows its status and its message, got \(workers[0].lines.map(\.line.time))")
        expect(workers[0].lines.map { $0.line.segments.map(\.text).joined() } == ["Started [Working]", "on it"], "thinking stays out, and no line names the worker, got \(workers[0].lines.map { $0.line.segments.map(\.text).joined() })")
        expect(workers[0].lines.map(\.lineLimit) == [1, 2], "status then message share the three lines")
        expect(workers[1].lines.count == 1, "w2 shows its cast")
        expect(store.page.groups[0].master.lines.isEmpty, "the feed never gives a master text")
    }

    private static func storeAssignsPullRequestsFromItsReads() {
        let store = DashboardStore(calendar: tokyo)
        let repos = group(masters: ["m"], workers: ["w1"], rev: "r1")
        let requests = store.sync(repos: repos, isVisible: true)
        expect(requests.pullRequests.count == 1, "one read for the master")
        _ = store.apply([pr(7, watchers: [("m", "2026-12-01T10:00:00Z"), ("w1", "2026-12-02T10:00:00Z")])], for: requests.pullRequests[0])
        expect(store.page.groups[0].workers[0].pullRequests.map(\.pullRequest.number) == [7], "the newest watcher has the PR")
        expect(store.page.groups[0].master.pullRequests.isEmpty, "and the other has not")
    }

    private static func storeDropsAMasterThatLeavesAndItsLateResponses() {
        let store = DashboardStore(calendar: tokyo)
        let both = group(masters: ["m1", "m2"], rev: "1")
        let requests = store.sync(repos: both, isVisible: true)
        _ = store.sync(repos: group(masters: ["m2"], rev: "1"), isVisible: true)
        expect(store.page.masterIDs == ["m2"], "the page follows the tracker")
        let gone = requests.feeds.first { $0.masterID == "m1" }!
        expect(store.receive(WorkerFeedPayload(), for: gone) == nil, "a late feed response for a gone master is dropped")
        let gonePulls = requests.pullRequests.first { $0.sessionID == "m1" }!
        expect(store.apply([], for: gonePulls) == nil, "so is a late pull-request response")
        expect(store.sync(repos: both, isVisible: true).feeds.contains { $0.masterID == "m1" }, "a master that comes back reads afresh")
    }

    // MARK: - Navigation

    private static func navigationDashboardModeIsLikeZenModeButKeepsTheLayout() {
        let navigation = NavigationStore(state: AppNavigationState(focusedRegion: .tracker, trackerVisible: true, dockVisible: true))
        let before = navigation.state
        expect(navigation.toggleDashboard() && navigation.isDashboardMode, "the Dashboard shows")
        expect(navigation.state == before, "showing it leaves the layout state alone")
        expect(navigation.focusedRegion == .terminal, "no region has the keys")
        expect(navigation.commandChordRoute(.left, panels: DockPanels()) == .passThrough, "the region chords step aside")
        expect(navigation.directionalRegionFocus(.right) == .unchanged && navigation.nativeControl(.right) == .unchanged, "the regions' own moves do nothing")
        expect(navigation.appCommandRoute(.shellChrome) == .allowed, "shell chrome commands still run, and leave the page themselves")
        expect(navigation.toggleDashboard() && !navigation.isDashboardMode && navigation.state == before, "toggling again restores the layout exactly")
        expect(navigation.focusedRegion == .tracker, "and the focused region with it")

        _ = navigation.toggleDashboard()
        let held = navigation.state
        expect(navigation.focus(.terminal) == .focused(.terminal) && navigation.isDashboardMode, "the terminal asking for focus on its own does not close the page")
        expect(navigation.focus(.tracker) == .unchanged && navigation.state == held, "and no region takes the keys from it")
        expect(navigation.hideDashboard() && !navigation.isDashboardMode, "the user's leave closes it")
        _ = navigation.toggleDashboard()
        expect(navigation.toggleTracker() == .focused(.tracker), "the tracker's toggle leaves the page")
        expect(!navigation.isDashboardMode && navigation.trackerVisible, "and leaves the tracker as it was")
        _ = navigation.toggleTracker()
        expect(!navigation.trackerVisible, "the next toggle hides it")
        _ = navigation.toggleTracker()
        _ = navigation.toggleDashboard()
        _ = navigation.focusDockPanel(.top)
        expect(!navigation.isDashboardMode, "focusing a dock panel leaves the page")

        _ = navigation.toggleDashboard()
        expect(navigation.toggleZenMode() && navigation.isZenMode && !navigation.isDashboardMode, "Zen Mode takes the window from the page")
        expect(navigation.toggleDashboard() && navigation.isDashboardMode && !navigation.isZenMode, "and the page from Zen Mode")
        expect(navigation.hideDashboard() && !navigation.hideDashboard(), "hiding reports whether it was showing")
        expect(!navigation.toggleDashboard(topModal: .questLog) && !navigation.isDashboardMode, "a modal blocks the toggle")
    }

    // MARK: - Fixtures

    private static let tokyo: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()

    private static func master(_ id: String, narration: String = "", lastChatAt: Date? = nil) -> TrackerSession {
        TrackerSession(id: id, title: id, repoName: "A", agent: "claude", role: "master", lastChatAt: lastChatAt, narration: narration)
    }

    private static func worker(_ id: String, of parent: String) -> TrackerSession {
        TrackerSession(id: id, title: id, repoName: "A", agent: "codex", role: "worker", parentID: parent)
    }

    /// One repo holding `masters` in order; the first one has every one of `workers`.
    private static func group(masters: [String], workers: [String] = [], rev: String = "") -> [TrackerRepo] {
        var sessions: [TrackerSession] = []
        for (index, id) in masters.enumerated() {
            var session = master(id)
            session.pullRequestsRev = rev
            sessions.append(session)
            if index == 0 {
                sessions += workers.map { worker($0, of: id) }
            }
        }
        return [TrackerRepo(id: "a", name: "A", sessions: sessions)]
    }

    private static func date(_ iso: String) -> Date {
        ISO8601DateFormatter().date(from: iso)!
    }

    /// 2026-12-08 09:00:00 Tokyo plus `seconds`.
    private static func entry(_ seconds: TimeInterval, _ worker: String, _ kind: String, _ text: String) -> WorkerFeedEntry {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let base = DateComponents(calendar: tokyo, timeZone: tokyo.timeZone, year: 2026, month: 12, day: 8, hour: 9).date!
        return WorkerFeedEntry(timestamp: formatter.string(from: base.addingTimeInterval(seconds)), workerID: worker, workerTitle: worker, kind: kind, text: text)
    }

    private static func pr(_ number: Int, watchers: [(String, String)], state: String = "open") -> PullRequestRow {
        let object: [String: Any] = [
            "key": "github.com/owner/repo#\(number)", "host": "github.com", "owner": "owner", "repo": "repo", "number": number,
            "watchers": watchers.map { ["session_id": $0.0, "added_at": $0.1] },
            "status": [
                "state": state, "draft": false, "additions": 1, "deletions": 2, "stale": false, "title": "PR \(number)",
                "updated_at": "2026-12-01T00:00:00Z", "review": "none", "ci": "none",
            ] as [String: Any],
        ]
        return try! JSONDecoder().decode(PullRequestRow.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("DashboardTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
