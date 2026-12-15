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
        workerTextSharesFourLinesAmongItsNewestEntries()
        runtimeComesFromTheWorkerTagsSource()
        ageReadsInDaysHoursAndMinutes()
        recentLinesFoldOneWorkersRunsApartFromTheOthers()
        storeReadsOncePerMasterOnlyWhileShown()
        storeBuildsWorkerLinesFromTheFeedThinkingIncluded()
        storeAssignsPullRequestsFromItsReads()
        storeDropsAMasterThatLeavesAndItsLateResponses()
        navigationDashboardModeIsLikeZenModeButKeepsTheLayout()
        actionTicksNarrowWorkerLinesAndStayOneSetWithTheWorkerLog()
        entriesListEveryRowWithItsPlaceInTheGroup()
        cursorLandsOnTheAttachedRowElseTheFirstAndStaysThroughRebuilds()
        sessionKeysMoveTheCursorOverMastersAndReturnJumps()
        sessionActionKeysAskForTheTrackersActionsOnTheCursorRow()
        aRowThatLeavesHandsTheCursorToItsNeighbour()
        aSessionDeletedFromTheStoreMovesTheCursorToItsNeighbour()
        lStepsIntoAGroupJAndKWalkItsWorkersAndHStepsOut()
        lFromAWorkerOrAMasterWithNoWorkersDoesNothing()
        afterAClickOnAWorkerJAndKMoveWithinItsGroup()
        areaChordsJumpBetweenListAndPaneAndMasterChordsStepOverMasters()
        sidewaysBetweenAreasIsOnlyTheAreaChords()
        movingIntoAnotherGroupRevealsItAndWithinAGroupRevealsNothing()
        aJumpBringsTheWholeGroupIntoView()
        theRowColumnsShareTheListWidthDownToTheirFloors()
        theRightColumnStandsUnderTheMastersSectionAndTheWorkersBarStaysPut()
        theGridTakesItsWidthsFromTheMeasuredFont()
        theListScrollsTheLeastToShowASpan()
        theListScrollsTheLeastToShowASpan()
        aGroupThatGrowsPastTheListsBottomIsShownAgain()
        scrollActivityCoversAGestureAndAMomentAfterIt()
        theMastersPaneListsEveryPullRequestOfItsGroupTagged()
        paneKeysScrollAndHDoesNothing()
        pullRequestCursorLook()
        fullMessageIsReadOnSelectionAndWhenTheRowMovesOn()
        rowsShowEveryPullRequestTheyOwn()
        summaryCountsEverySessionByStatus()
        fOpensTheFilterMenuAndEscClosesItBeforeLeaving()
        clicksSelectAtOnceAndDoubleClicksJump()
        paneFollowsTheCursorAndShowsWhatEachKindShows()
        plainTextKeepsParagraphsWithoutLeadingSpace()
        cursorAndHoverLooks()
        iEntersTheMessageFieldAndEscReturnsTheKeysWhereTheyWere()
        theFieldTakesReturnToSendAndShiftReturnForALine()
        aSendClearsTheFieldOnlyWhenTheMessageWent()
        draftsBelongToTheirSessionAndTheLineToItsSend()
        theSendReplyReadsAsWhatHappened()
        sessionSendRequestCarriesTheSessionAndTheText()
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
        func message(of session: TrackerSession) -> String {
            let repos = [TrackerRepo(id: "a", name: "A", sessions: [session])]
            return DashboardModel.build(repos: repos, pullRequests: [], workerLines: [:], calendar: tokyo).groups[0].master.message
        }
        var said = master("m", narration: "narration text", lastChatAt: chat)
        said.lastMessage = TrackerMessage(text: "**Merged** the PR.\n\n- tests pass", at: at)
        expect(message(of: said) == "Merged the PR. tests pass", "the message shows as plain text, got \(message(of: said))")
        expect(DashboardModel.masterLineLimit == 4, "a master's message takes four lines in its row")
        expect(DashboardModel.masterMessage(of: said, calendar: tokyo)?.time == "10:02", "the pane's time is the message's own, in the calendar's zone")
        expect(message(of: master("m", narration: "Working on `foo`", lastChatAt: chat)) == "Working on foo", "with no message the narration shows, stripped")
        expect(DashboardModel.masterMessage(of: master("m", narration: "x", lastChatAt: chat), calendar: tokyo)?.time == "09:02", "the narration's time is the row's last chat time")
        expect(DashboardModel.masterMessage(of: master("m", narration: "x"), calendar: tokyo)?.time == "", "no time known shows none")
        expect(message(of: master("m")).isEmpty && DashboardModel.masterMessage(of: master("m"), calendar: tokyo) == nil, "no message and no narration shows no text")
        var blank = master("m")
        blank.lastMessage = TrackerMessage(text: " \n ", at: at)
        expect(message(of: blank).isEmpty, "a message that strips to nothing shows no text")
        let full = TrackerMessage(text: "The whole message.\n\nSecond paragraph.", at: at)
        expect(DashboardModel.masterMessage(of: said, full: full, calendar: tokyo)?.paragraphs == ["The whole message.", "Second paragraph."], "the pane takes the whole message when it has it")
    }

    private static func workerTextSharesFourLinesAmongItsNewestEntries() {
        func line(_ id: String) -> WorkerChatLine {
            WorkerChatLine(id: id, time: "09:00", agent: "codex", segments: [WorkerChatSegment(id, .normal)], showsName: false)
        }
        /// Entries l0, l1, ... whose natural line counts are `natural`, in the order given (oldest first).
        func fit(_ natural: [Int]) -> [DashboardTextLine] {
            let lines = natural.indices.map { line("l\($0)") }
            return DashboardModel.workerTextLines(from: lines) { natural[lines.firstIndex(of: $0)!] }
        }
        func limits(_ natural: [Int]) -> [Int] { fit(natural).map(\.lineLimit) }
        expect(DashboardModel.workerTextLines(from: [], naturalLines: { _ in 1 }).isEmpty, "no feed lines show no text")
        expect(limits([1]) == [1], "a short entry is one line")
        expect(limits([2]) == [2], "an entry of two lines takes both")
        expect(limits([5]) == [2], "a longer entry wraps onto two lines and then ends in an ellipsis")
        expect(limits([0]) == [1], "an entry measured at nothing still takes a line")
        expect(limits([1, 1, 1]) == [1, 1, 1], "three short entries take a line each")
        expect(limits([2, 2]) == [2, 2], "two wrapping entries fill the four lines")
        expect(limits([3, 4]) == [2, 2], "each of two long entries is cut at two lines")
        expect(limits([2, 2, 2]) == [2, 2], "a third entry the four lines have no room for is dropped, the oldest first")
        expect(fit([2, 2, 2]).map(\.id) == ["l1", "l2"], "the newest two stay, oldest first, got \(fit([2, 2, 2]).map(\.id))")
        expect(limits([2, 2, 1]) == [1, 2, 1], "a one-line newest entry leaves the oldest the one line that is left")
        expect(limits([2, 1, 2]) == [1, 1, 2], "a middle entry of one line leaves one line for the oldest, which is cut to it")
        expect(limits([3, 1, 2]) == [1, 1, 2], "an oldest entry that would pass the cap is cut to the line that is left")
        expect(limits([1, 1, 2]) == [1, 1, 2], "two short entries and a wrapping one make four lines")
        expect(limits([2, 1, 1]) == [2, 1, 1], "a wrapping entry and two short ones make four lines")
        expect(limits([2, 2, 1, 1]) == [2, 1, 1], "only the newest three entries are considered")
        let many = DashboardModel.workerTextLines(from: (0..<6).map { line("l\($0)") }, naturalLines: { _ in 1 })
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

    private static func storeBuildsWorkerLinesFromTheFeedThinkingIncluded() {
        let store = DashboardStore(calendar: tokyo)
        let repos = group(masters: ["m"], workers: ["w1", "w2"])
        let requests = store.sync(repos: repos, isVisible: true)
        _ = store.receive(WorkerFeedPayload(entries: [
            entry(0, "w1", "status", "working"),
            entry(1, "w1", "say", "on it"),
            entry(2, "w1", "thinking", "hidden"),
            entry(3, "w2", "action", "Bash"),
        ]), for: requests.feeds[0])
        store.flushPendingRebuild()
        let workers = store.page.groups[0].workers
        expect(workers[0].lines.map(\.time) == ["09:00", "09:00", "09:00"], "w1 shows its status, its message and its thinking, got \(workers[0].lines.map(\.time))")
        expect(workers[0].lines.map { $0.segments.map(\.text).joined() } == ["Started [Working]", "on it", "hidden"], "with nothing ticked thinking shows as in the Worker Log, and no line names the worker, got \(workers[0].lines.map { $0.segments.map(\.text).joined() })")
        expect(workers[1].lines.count == 1, "w2 shows its cast")
        expect(store.page.groups[0].master.lines.isEmpty, "the feed never gives a master text")
    }

    private static func storeAssignsPullRequestsFromItsReads() {
        let store = DashboardStore(calendar: tokyo)
        let repos = group(masters: ["m"], workers: ["w1"], rev: "r1")
        let requests = store.sync(repos: repos, isVisible: true)
        expect(requests.pullRequests.count == 1, "one read for the master")
        _ = store.apply([pr(7, watchers: [("m", "2026-12-01T10:00:00Z"), ("w1", "2026-12-02T10:00:00Z")])], for: requests.pullRequests[0])
        store.flushPendingRebuild()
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
        expect(navigation.commandChordRoute(.left, panels: DockPanels()) == .dashboard, "the region chords move the page's areas")
        expect(navigation.commandChordRoute(.up, panels: DockPanels()) == .dashboard && navigation.commandChordRoute(.down, panels: DockPanels()) == .dashboard, "and so do the dock panel chords")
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
        expect(navigation.toggleTracker() == .unchanged, "the tracker's toggle does nothing on the page (the header has no tracker button there)")
        expect(navigation.isDashboardMode && navigation.trackerVisible && navigation.state == held, "the page stays and the tracker is as it was")
        expect(navigation.hideDashboard(), "the user's leave closes it")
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


    // MARK: - Filter

    private static func actionTicksNarrowWorkerLinesAndStayOneSetWithTheWorkerLog() {
        expect(DashboardModel.excludedActions(ticked: []).isEmpty, "with nothing ticked nothing stays out, thinking included, as in the Worker Log")
        expect(DashboardModel.excludedActions(ticked: [.thinking]) == Set(WorkerLogAction.allCases).subtracting([.thinking]), "Thinking ticked shows thinking alone")
        expect(DashboardModel.excludedActions(ticked: [.cast, .thinking]) == Set(WorkerLogAction.allCases).subtracting([.cast, .thinking]), "ticks name what shows")

        let log = WorkerChatStore()
        let store = DashboardStore(calendar: tokyo, appLog: log)
        let repos = group(masters: ["m"], workers: ["w"])
        let requests = store.sync(repos: repos, isVisible: true)
        _ = store.receive(WorkerFeedPayload(entries: [
            entry(0, "w", "say", "hello"),
            entry(1, "w", "thinking", "pondering"),
            entry(2, "w", "action", "Bash"),
        ]), for: requests.feeds[0])
        store.flushPendingRebuild()
        func texts() -> [String] { store.page.groups[0].workers[0].lines.map { $0.segments.map(\.text).joined() } }
        expect(texts().count == 3 && texts()[0] == "hello" && texts()[1] == "pondering", "nothing ticked: the message, the thinking and the cast, got \(texts())")
        store.toggleAction(at: WorkerLogAction.allCases.firstIndex(of: .thinking)!)
        expect(log.filter.actions == [.thinking] && store.actions == [.thinking], "ticking on the page sets the Worker Log's own ticks")
        expect(texts() == ["pondering"], "Thinking ticked shows the thinking lines alone, got \(texts())")
        store.toggleAction(at: WorkerLogAction.allCases.firstIndex(of: .message)!)
        expect(texts() == ["hello", "pondering"], "Message too, in order, got \(texts())")
        expect(store.filterMenu.cursor == WorkerLogAction.allCases.firstIndex(of: .message), "the cursor is on the last row ticked")
        log.toggleAction(.message)
        store.toggleAction(at: WorkerLogAction.allCases.firstIndex(of: .thinking)!)
        expect(store.actions.isEmpty, "the Worker Log's ticks change the page's too")
        store.toggleFilterMenu()
        expect(store.filterMenu.isOpen, "the funnel opens the dropdown")
        _ = store.sync(repos: repos, isVisible: false)
        expect(!store.filterMenu.isOpen, "leaving the page closes it")
    }

    // MARK: - Keys

    private static func entriesListEveryRowWithItsPlaceInTheGroup() {
        let page = DashboardModel.build(repos: group(masters: ["m1", "m2"], workers: ["w1", "w2"]), pullRequests: [], workerLines: [:])
        expect(page.rowIDs == ["m1", "w1", "w2", "m2"], "masters and workers in page order, got \(page.rowIDs)")
        let places = page.entries.map { "\($0.isFirstInGroup ? "F" : "-")\($0.isLastInGroup ? "L" : "-")" }
        expect(places == ["F-", "--", "-L", "FL"], "each row knows its place in its group, got \(places)")
        expect(page.entries.map(\.groupID) == ["m1", "m1", "m1", "m2"], "and its group")
    }

    /// Rows named `m…` are masters'; the rows named `w…` after one are its workers, in its group.
    private static func navRows(_ ids: [String]) -> [DashboardNavRow] {
        var group = ""
        return ids.map { id in
            if id.hasPrefix("m") {
                group = id
            }
            return DashboardNavRow(id: id, isMaster: id.hasPrefix("m"), groupID: group)
        }
    }

    private static func navigator(_ ids: [String], attached: String? = nil) -> DashboardNavigator {
        let navigator = DashboardNavigator()
        navigator.update(rows: navRows(ids), attachedSessionID: attached)
        navigator.open(attachedSessionID: attached)
        return navigator
    }

    private static func key(_ character: String?, _ modifiers: Set<Keymap.Modifier> = [], keyCode: UInt16 = 0) -> Keymap.KeyPress {
        Keymap.KeyPress(keyCode: keyCode, character: character, modifiers: modifiers)
    }

    private static func cursorLandsOnTheAttachedRowElseTheFirstAndStaysThroughRebuilds() {
        let ids = ["m1", "w1", "m2"]
        expect(navigator(ids).cursorID == "m1" && navigator(ids).area == .sessions, "the page opens on the first row, with the keys on the list")
        expect(navigator(ids, attached: "w1").cursorID == "w1", "or on the attached session's row, a worker's too")
        expect(navigator(ids, attached: "elsewhere").cursorID == "m1", "an attached session off the page lands on the first")
        let live = navigator(ids)
        live.select("m2")
        live.update(rows: navRows(["m1", "m2", "m3"]), attachedSessionID: nil)
        expect(live.cursorID == "m2", "a rebuild keeps the cursor on its row")
        live.update(rows: navRows(["m1", "m3"]), attachedSessionID: "m3")
        expect(live.cursorID == "m3", "and lands again when the row is gone")
        live.update(rows: [], attachedSessionID: nil)
        expect(live.cursorID == nil, "an empty page has no cursor")
        let again = live.openCount
        live.open(attachedSessionID: nil)
        expect(live.openCount == again + 1, "each opening is counted, so the list scrolls to the cursor")
    }

    private static func sessionKeysMoveTheCursorOverMastersAndReturnJumps() {
        let nav = navigator(["m1", "w1", "w2", "m2", "m3", "w3"])
        expect(nav.handle(key("j")) == .none && nav.cursorID == "m2", "j on a master goes to the next master, past its workers")
        _ = nav.handle(key("j", keyCode: 125))
        expect(nav.cursorID == "m3", "the arrows move as in the other lists")
        _ = nav.handle(key("j"))
        expect(nav.cursorID == "m1", "past the last master it wraps, as the tracker does")
        _ = nav.handle(key("k"))
        expect(nav.cursorID == "m3", "k on the first master wraps to the last")
        _ = nav.handle(key("k"))
        expect(nav.cursorID == "m2", "k goes to the previous master, skipping the workers above it")
        _ = nav.handle(key("G"))
        expect(nav.cursorID == "m3", "G goes to the last master, not the last row")
        expect(nav.handle(key("g")) == .none && nav.cursorID == "m3", "the first g waits")
        _ = nav.handle(key("g"))
        expect(nav.cursorID == "m1", "gg goes to the first master")
        nav.select("w2")
        _ = nav.handle(key("G"))
        expect(nav.cursorID == "m3", "G from a worker goes to the last master too")
        nav.select("w1")
        _ = nav.handle(key("g"))
        _ = nav.handle(key("g"))
        expect(nav.cursorID == "m1", "and gg to the first")
        nav.select("w1")
        expect(nav.handle(key(nil, keyCode: 36)) == .jump("w1"), "Return jumps to the cursor row")
        expect(nav.handle(key(nil, keyCode: 76)) == .jump("w1"), "and so does the keypad's Enter")
        expect(nav.handle(key("x")) == .none && nav.cursorID == "w1", "any other key is taken and does nothing")
        expect(nav.handle(key(nil, keyCode: 53)) == .leave, "Esc leaves the page")
        expect(nav.handle(key("/")) == .none && nav.area == .sessions, "/ is no key of the page: there is no filter to go to")
        let empty = navigator([])
        expect(empty.handle(key(nil, keyCode: 36)) == .none && empty.handle(key("j")) == .none, "an empty page has nothing to move or jump to")
    }

    /// `e`, `E`, `d` and `y` are the tracker's keys, asked of the App for the row the cursor is on, a worker's as much as a master's.
    private static func sessionActionKeysAskForTheTrackersActionsOnTheCursorRow() {
        let nav = navigator(["m1", "w1", "m2"])
        expect(nav.handle(key("e", keyCode: 14)) == .sessionAction(.edit, "m1"), "e edits the cursor's master")
        expect(nav.handle(key("E", [.shift], keyCode: 14)) == .sessionAction(.editRepo, "m1"), "E edits its repo")
        expect(nav.handle(key("d", keyCode: 2)) == .sessionAction(.delete, "m1"), "d deletes it (the App confirms)")
        expect(nav.handle(key("y", keyCode: 16)) == .sessionAction(.copyID, "m1"), "y copies its ID")
        nav.select("w1")
        expect(nav.handle(key("e", keyCode: 14)) == .sessionAction(.edit, "w1"), "the same keys act on a worker's row")
        expect(nav.handle(key("d", keyCode: 2)) == .sessionAction(.delete, "w1"), "d on a worker deletes the worker")
        expect(nav.cursorID == "w1", "a session key moves no cursor")
        expect(nav.handle(key("e", [.command], keyCode: 14)) == .none, "⌘e is not the key")
        expect(nav.handle(key("D", [.shift], keyCode: 2)) == .none, "nor is a shifted d")
        expect(navigator([]).handle(key("d", keyCode: 2)) == .none, "an empty page has nothing to act on")
        nav.focus(.detail)
        expect(nav.handle(key("d", keyCode: 2)) == .none, "the pane takes none of them")
        nav.focus(.sessions)
        expect(nav.handle(key("g")) == .none && nav.handle(key("e", keyCode: 14)) == .sessionAction(.edit, "w1"), "a pending g does not hold the key back")
    }

    /// A worker goes to the next worker of its group, else its master; a master (its workers go too) to the next master, else the one before.
    private static func aRowThatLeavesHandsTheCursorToItsNeighbour() {
        func landing(_ before: [String], lost: String, after: [String]) -> String? {
            DashboardCursorRecovery.neighbour(of: lost, before: navRows(before), listed: Set(after))
        }
        let all = ["m1", "w1", "w2", "m2", "w3", "m3"]
        expect(landing(all, lost: "w1", after: ["m1", "w2", "m2", "w3", "m3"]) == "w2", "a worker hands over to the next worker of its group")
        expect(landing(all, lost: "w2", after: ["m1", "w1", "m2", "w3", "m3"]) == "m1", "the last worker hands over to its master")
        expect(landing(all, lost: "w3", after: ["m1", "w1", "w2", "m2", "m3"]) == "m2", "and the only worker to its master, not into the next group")
        expect(landing(all, lost: "m1", after: ["m2", "w3", "m3"]) == "m2", "a master whose workers go with it hands over to the next master")
        expect(landing(all, lost: "m2", after: ["m1", "w1", "w2", "m3"]) == "m3", "a master in the middle too")
        expect(landing(all, lost: "m3", after: ["m1", "w1", "w2", "m2", "w3"]) == "m2", "the last master hands over to the one before it, not to a worker")
        expect(landing(all, lost: "w1", after: ["m2", "w3", "m3"]) == "m2", "a worker whose master went too falls to the next master")
        expect(landing(all, lost: "w2", after: ["m1", "w1", "m2", "w3", "m3"]) == "m1", "a worker that left with a sibling goes to what is left")
        expect(landing(all, lost: "w1", after: ["m1", "m2", "w3", "m3"]) == "m1", "a worker whose later siblings left too goes to its master")
        expect(landing(["m1"], lost: "m1", after: []) == nil, "the last session has no neighbour")
        expect(landing(all, lost: "x", after: all) == nil, "a row the list never held has none")
    }

    /// The store hands each rebuild's loss to the navigator: a deleted session's neighbour takes the cursor (and the pane follows); a filter does not.
    private static func aSessionDeletedFromTheStoreMovesTheCursorToItsNeighbour() {
        let store = DashboardStore(calendar: tokyo)
        _ = store.sync(repos: group(masters: ["m1", "m2", "m3"], workers: ["w1", "w2"]), isVisible: true, attachedSessionID: "m3")
        store.navigator.select("w1")
        _ = store.sync(repos: group(masters: ["m1", "m2", "m3"], workers: ["w2"]), isVisible: true, attachedSessionID: "m3")
        expect(store.navigator.cursorID == "w2", "a deleted worker's next sibling takes the cursor, not the attached session's row")
        expect(store.pane?.row.id == "w2", "and the pane follows it")
        _ = store.sync(repos: group(masters: ["m1", "m2", "m3"]), isVisible: true, attachedSessionID: "m3")
        expect(store.navigator.cursorID == "m1", "the last worker's master takes it")
        store.navigator.select("m1")
        _ = store.sync(repos: group(masters: ["m2", "m3"]), isVisible: true, attachedSessionID: "m3")
        expect(store.navigator.cursorID == "m2", "a deleted master's next master takes it, though the attached session is another")
    }

    /// The list is a two-level tree: l steps into a group's workers, j and k walk them, h steps back out to the master.
    private static func lStepsIntoAGroupJAndKWalkItsWorkersAndHStepsOut() {
        let nav = navigator(["m1", "w1", "w2", "m2", "m3", "w3"])
        expect(nav.handle(key("l")) == .none && nav.cursorID == "w1" && nav.area == .sessions, "l on a master with workers goes to its first worker, and the list keeps the keys")
        _ = nav.handle(key("j"))
        expect(nav.cursorID == "w2", "j on a worker goes to the next worker in its group")
        _ = nav.handle(key("k"))
        expect(nav.cursorID == "w1", "k goes back to the previous worker")
        _ = nav.handle(key("k"))
        expect(nav.cursorID == "m1" && nav.area == .sessions, "k before the first worker goes to the group's own master")
        _ = nav.handle(key("l"))
        _ = nav.handle(key("j"))
        _ = nav.handle(key("j"))
        expect(nav.cursorID == "m2", "j past the last worker goes to the next master (m2 has no workers)")
        _ = nav.handle(key("j"))
        _ = nav.handle(key("l"))
        expect(nav.cursorID == "w3", "l into the last group")
        _ = nav.handle(key("j"))
        expect(nav.cursorID == "m1", "j past the last worker of the last group wraps to the first master")
        nav.select("w1")
        _ = nav.handle(key("k"))
        expect(nav.cursorID == "m1", "k from the first group's first worker is its own master, not a wrap")
        nav.select("w2")
        _ = nav.handle(key("h"))
        expect(nav.cursorID == "m1" && nav.area == .sessions, "h on a worker goes back to its master, whichever worker")
        _ = nav.handle(key("h"))
        expect(nav.area == .sessions && nav.cursorID == "m1", "h on a master does nothing: it does not cross to the sidebar (decided 2026-12-10)")
        nav.select("w3")
        _ = nav.handle(key(nil, keyCode: 123))
        expect(nav.cursorID == "m3", "the left arrow is h")
        _ = nav.handle(key(nil, keyCode: 124))
        expect(nav.cursorID == "w3", "and the right arrow is l")
        let arrow = navigator(["m1", "w1", "w2"])
        _ = arrow.handle(key(nil, keyCode: 125))
        expect(arrow.cursorID == "m1", "the down arrow on the only master wraps onto itself")
        arrow.select("w1")
        _ = arrow.handle(key(nil, keyCode: 125))
        expect(arrow.cursorID == "w2", "and on a worker is j")
        _ = arrow.handle(key(nil, keyCode: 126))
        expect(arrow.cursorID == "w1", "the up arrow is k")
    }

    /// l on a worker, and on a master with no workers, does nothing (decided 2026-12-10: ⇧⌘L is the only way to the pane); ⇧⌘L keeps its meaning on a worker.
    private static func lFromAWorkerOrAMasterWithNoWorkersDoesNothing() {
        let nav = navigator(["m1", "w1", "m2"])
        nav.select("w1")
        expect(nav.handle(key("l")) == .none && nav.area == .sessions && nav.cursorID == "w1", "l on a worker does nothing")
        nav.select("m2")
        expect(nav.handle(key("l")) == .none && nav.area == .sessions && nav.cursorID == "m2", "l on a master with no workers does nothing")
        nav.focus(.sessions)
        nav.select("w1")
        nav.moveArea(.right)
        expect(nav.area == .detail, "⇧⌘L from a worker goes to the pane")
        nav.focus(.sessions)
        nav.select("m1")
        nav.moveArea(.right)
        expect(nav.area == .detail && nav.cursorID == "m1", "⇧⌘L from a master with workers still goes straight to the pane")
    }

    /// A click on a worker selects it, and j and k then walk its group; Return and a double click still jump.
    private static func afterAClickOnAWorkerJAndKMoveWithinItsGroup() {
        let nav = navigator(["m1", "w1", "w2", "w3", "m2", "w4"])
        expect(nav.click("w2", count: 1) == .none && nav.cursorID == "w2", "a click on a worker selects it")
        _ = nav.handle(key("j"))
        expect(nav.cursorID == "w3", "j then goes to the next worker in the group")
        expect(nav.click("w1", count: 2) == .jump("w1") && nav.cursorID == "w1", "a double click jumps")
        _ = nav.handle(key("k"))
        expect(nav.cursorID == "m1", "k from the clicked first worker goes to its master")
        _ = nav.click("w4", count: 1)
        _ = nav.handle(key("j"))
        expect(nav.cursorID == "m1", "j from the last worker of the last group wraps to the first master")
        let sidebarClick = navigator(["m1", "w1", "m2"])
        _ = sidebarClick.click("w1", count: 1)
        _ = sidebarClick.handle(key("k"))
        expect(sidebarClick.cursorID == "m1", "after a click from another area the same holds")
    }

    private static func areaChordsJumpBetweenListAndPaneAndMasterChordsStepOverMasters() {
        let nav = navigator(["m1", "w1", "w2", "m2", "m3", "w3"])
        expect(nav.hasKeys(.sessions, modalDrawn: false) && !nav.hasKeys(.detail, modalDrawn: false), "the list has the keys at first")
        expect(!nav.hasKeys(.sessions, modalDrawn: true), "a modal over the page takes them")
        nav.moveArea(.right)
        expect(nav.area == .detail, "⇧⌘L jumps the keys to the pane")
        nav.moveArea(.left)
        expect(nav.area == .sessions, "⇧⌘H jumps them back to the list")
        nav.moveArea(.up)
        nav.moveArea(.down)
        expect(nav.area == .sessions && nav.cursorID == "m1", "the area moves leave ⇧⌘K and ⇧⌘J alone: they are not area jumps")
        expect(DashboardArea.column == [.detail], "the column is a stack, today the detail pane alone")

        nav.moveMaster(.down)
        expect(nav.cursorID == "m2", "⇧⌘J goes to the next master's row, past the workers, got \(nav.cursorID ?? "none")")
        nav.moveMaster(.down)
        expect(nav.cursorID == "m3", "and the next")
        nav.moveMaster(.down)
        expect(nav.cursorID == "m1", "past the last master it wraps, as j does")
        nav.moveMaster(.up)
        expect(nav.cursorID == "m3", "⇧⌘K goes to the previous master, wrapping back")
        nav.select("w2")
        nav.moveMaster(.up)
        expect(nav.cursorID == "m1", "from a worker, ⇧⌘K goes to its own master")
        nav.select("w2")
        nav.moveMaster(.down)
        expect(nav.cursorID == "m2", "and ⇧⌘J to the next master after it")
        nav.moveArea(.right)
        nav.moveMaster(.down)
        expect(nav.cursorID == "m3" && nav.area == .detail, "from the pane they step the selection and the pane keeps the keys")
        nav.moveMaster(.left)
        expect(nav.cursorID == "m3", "a sideways direction is no master step")
        expect(navigator([]).handle(key("j")) == .none, "an empty page has nothing to move")
        let empty = navigator([])
        empty.moveMaster(.down)
        expect(empty.cursorID == nil, "or to step over")
        let onlyWorkers = navigator(["w1", "w2"])
        onlyWorkers.moveMaster(.down)
        expect(onlyWorkers.cursorID == "w1", "with no masters the cursor stays")
    }

    /// Sideways between the areas is ⇧⌘H and ⇧⌘L only (decided 2026-12-10): h, l and the arrows never cross an area.
    private static func sidewaysBetweenAreasIsOnlyTheAreaChords() {
        let nav = navigator(["m1", "m2"])
        expect(nav.isRowCursor("m1"), "the cursor starts on the row")
        expect(nav.handle(key("l")) == .none && nav.area == .sessions && nav.cursorID == "m1", "l from a master with no workers does not move the keys to the pane")
        expect(nav.handle(key("h")) == .none && nav.area == .sessions && nav.cursorID == "m1", "h on a master does not move them to the sidebar")

        let direct = navigator(["m1", "m2"])
        direct.moveArea(.right)
        expect(direct.area == .detail, "⇧⌘L is a direct jump to the pane from a row")
        expect(direct.handle(key("l")) == .none && direct.area == .detail, "l in the pane does nothing")
        expect(direct.handle(key("h")) == .none && direct.area == .detail, "h in the pane does nothing: it no longer goes back to the row")
        expect(direct.handle(key("j")) == .none && direct.area == .detail, "j still scrolls it")
        direct.moveArea(.left)
        expect(direct.area == .sessions && direct.isRowCursor("m1"), "⇧⌘H goes back to the row")

        let arrows = navigator(["m1"])
        _ = arrows.handle(key(nil, keyCode: 124))
        expect(arrows.area == .sessions, "the right arrow is l: it does not cross either")
        arrows.moveArea(.right)
        _ = arrows.handle(key(nil, keyCode: 123))
        expect(arrows.area == .detail, "nor does the left arrow leave the pane")
    }

    /// The cursor moving into another group brings that whole group into view, whatever moved it (a key, a click, a jump), so its workers
    /// show; moving within a group asks for nothing beyond the cursor's own row, which the list shows after any move.
    private static func movingIntoAnotherGroupRevealsItAndWithinAGroupRevealsNothing() {
        let nav = navigator(["m1", "w1", "w2", "m2", "w3", "w4"])
        var intents: [DashboardScrollIntent] = []
        nav.onScrollAnchor = { intents.append($0) }
        // Typed values and one helper, so the checks stay cheap to type-check.
        let secondGroup: DashboardScrollIntent = .revealGroup(first: "m2", last: "w4")
        let firstGroup: DashboardScrollIntent = .revealGroup(first: "m1", last: "w2")
        func expectIntents(_ expected: [DashboardScrollIntent], _ message: String) {
            expect(intents == expected, "\(message), got \(intents)")
        }
        _ = nav.handle(key("l"))
        _ = nav.handle(key("j"))
        expect(nav.isRowCursor("w2"), "l and j land on the group's last worker")
        expectIntents([], "l into the group's workers and j within it reveal nothing")
        _ = nav.handle(key("j"))
        expect(nav.isRowCursor("m2"), "j past the last worker lands on the next master")
        expectIntents([secondGroup], "and reveals that group down to its last worker")
        _ = nav.handle(key("k"))
        expect(nav.isRowCursor("m1"), "k on a master goes to the previous master")
        expectIntents([secondGroup, firstGroup], "and reveals that group")
        _ = nav.handle(key("l"))
        _ = nav.handle(key("k"))
        expect(nav.isRowCursor("m1"), "k from the first worker goes to its own master")
        expectIntents([secondGroup, firstGroup], "and reveals nothing: the list shows the cursor's row")
        _ = nav.click("w1", count: 1)
        expectIntents([secondGroup, firstGroup], "a click within the group reveals nothing")
        _ = nav.click("w3", count: 1)
        expectIntents([secondGroup, firstGroup, secondGroup], "a click into another group reveals it")
        _ = nav.handle(key("h"))
        expect(nav.isRowCursor("m2"), "h from a worker steps to its own master")
        expectIntents([secondGroup, firstGroup, secondGroup], "and reveals nothing")
        nav.moveMaster(.up)
        expectIntents([secondGroup, firstGroup, secondGroup, firstGroup], "⇧⌘K to the master of another group reveals it")
        nav.moveMaster(.up)
        expectIntents([secondGroup, firstGroup, secondGroup, firstGroup, secondGroup], "⇧⌘K wrapping to the last group reveals it")
        _ = nav.handle(key("g"))
        _ = nav.handle(key("g"))
        expectIntents([secondGroup, firstGroup, secondGroup, firstGroup, secondGroup, firstGroup], "gg to the first master reveals the first group")
        _ = nav.handle(key("G"))
        expect(nav.isRowCursor("m2"), "G lands on the last master")
        expectIntents([secondGroup, firstGroup, secondGroup, firstGroup, secondGroup, firstGroup, secondGroup], "and reveals the last group")
        nav.select("w4")
        _ = nav.handle(key("j"))
        expect(nav.isRowCursor("m1"), "j past the last worker of the last group wraps to the first master")
        expect(intents.last == firstGroup && intents.count == 8, "and reveals it")
    }

    /// The Item Section is three 150 cells 10 apart (470) and nothing drops. A group's right column (the design `List Item`) is as wide as the section, at the
    /// card's right edge (so it stands under the master's section) with 10 between it and the workers' frames; it narrows a worker's log beside it until the log would fall under its floor: then the column
    /// drops from every group at once (the pull requests show as chips in the header). A master's message runs the card's whole width and has no such
    /// switch. The sidebar's threshold is the page that leaves the list the width where every row keeps its floors without the column.
    private static func theRowColumnsShareTheListWidthDownToTheirFloors() {
        typealias G = DashboardPageGeometry
        typealias Grid = DashboardGrid
        expect(G.listWidth(pageWidth: 1962, sidebarShown: true) == 1002, "a 1962 page gives the list 1002")
        expect(Grid.Cell.allCases == [.project, .age, .health], "the section's cells are the project, the age and the health bar, in that order")
        expect(Grid.Cell.allCases.map(Grid.width(of:)) == [150, 150, 150] && Grid.gap == 10, "each cell is 150 wide, 10 apart")
        expect(Grid.sectionWidth == 470, "the section is 470 across")
        expect(G.groupColumnWidth == Grid.sectionWidth && G.groupColumnWidth == 470 && G.groupColumnGap == 10, "the right column is as wide as the Item Section (470), 10 from the workers' frames")
        expect(G.masterMessageWidth(listWidth: 1002) == 1002 - (20 + 50 + 10), "a master's message has what the row's padding and the portrait leave: no column stands beside it")
        let beside: Double = 30 + 40 + 10 + 485
        let alone: Double = 30 + 40 + 10
        expect(
            G.workerLogWidth(listWidth: 1002, columnPresent: true) == 1002 - beside - 40,
            "a worker's log has what the padding, the inset of its frame on both sides, the portrait and the column with its gap and margin (10 + 470 + 10 - 5) leave, less its time column"
        )
        expect(G.workerLogWidth(listWidth: 1002, columnPresent: false) == 1002 - alone - 40, "with no column in its group the workers take the card's width")
        expect(G.workerInset == 5, "a worker's frame stands 5 in from a master's on each side")
        // The switch: the column stays while a worker's log keeps its floor beside it.
        let switchWidth = G.groupColumnMinListWidth
        expect(switchWidth == 805 && switchWidth == beside + 40 + 200, "the column stays down to the list where the worker's log keeps its floor beside it, got \(switchWidth)")
        expect(G.groupColumnShown(listWidth: switchWidth) && !G.groupColumnShown(listWidth: switchWidth - 1), "the column drops one point below it")
        expect(G.workerLogWidth(listWidth: switchWidth, columnPresent: true) == G.workerLogFloor, "a list at the switch leaves the worker's log its floor")
        expect(G.workerLogWidth(listWidth: switchWidth - 1, columnPresent: false) == G.workerLogFloor - 1 + 485, "and one point under, the log takes the column's room, 485 more")
        let step: Double = 10
        for width in stride(from: 800.0, through: 1400.0, by: step) {
            expect(G.masterMessageWidth(listWidth: width) >= G.masterMessageFloor, "a master's message keeps its floor at \(width)")
            let shown = G.groupColumnShown(listWidth: width)
            expect(G.workerLogWidth(listWidth: width, columnPresent: shown) >= G.workerLogFloor, "the worker's log keeps its floor at \(width) with or without the column")
        }
        // The narrowest list is a master's header: the title's floor, the chips' room and the section; the sidebar hides below the page that leaves it.
        let floorList = G.minListWidth
        expect(floorList == 20 + 150 + 140 + 470, "the minimum list is a master's header with the chips beside the section, got \(floorList)")
        expect(G.minPageWidthWithSidebar == 40 + 240 + 20 + floorList + 20 + 640, "the page's threshold adds the insets, the sidebar and the pane")
        // The sidebar shows from the page that leaves the list its minimum, and hides one point below.
        let threshold = DashboardSidebarVisibility.minPageWidth
        expect(G.listWidth(pageWidth: threshold, sidebarShown: true) == floorList, "the threshold leaves the list its minimum")
        expect(G.listWidth(pageWidth: threshold - 1, sidebarShown: true) < floorList, "one point under leaves it less")
        expect(DashboardSidebarVisibility.shows(pageWidth: threshold) && !DashboardSidebarVisibility.shows(pageWidth: threshold - 1), "so the sidebar shows from it")
        // The default 1962 page keeps the column; the list is narrow only without the sidebar, on a page narrower than 1505.
        expect(G.groupColumnShown(listWidth: G.listWidth(pageWidth: 1962, sidebarShown: true)), "the default page shows the column")
        // The column is as wide as the section now, so its minimum (805) is 25 over the sidebar's own (780): a sidebar page between 1740 and 1764 is narrow but whole, with chips.
        expect(!G.groupColumnShown(listWidth: G.listWidth(pageWidth: threshold, sidebarShown: true)), "a sidebar page at its threshold has the chips, not the column")
        expect(G.groupColumnShown(listWidth: G.listWidth(pageWidth: 1765, sidebarShown: true)) && !G.groupColumnShown(listWidth: G.listWidth(pageWidth: 1764, sidebarShown: true)), "and the column shows from a 1765 page with the sidebar")
        let edge = G.groupColumnShown(listWidth: G.listWidth(pageWidth: 1505, sidebarShown: false))
        let under = G.groupColumnShown(listWidth: G.listWidth(pageWidth: 1504, sidebarShown: false))
        expect(edge && !under, "without the sidebar, under a 1505 page")
    }

    /// The right column's left edge is the master's Item Section's (both end `rowPadding` from the card's edge and are as wide as the section), and a worker's
    /// health bar ends where a worker's content ends beside the column whether or not its group has one: with none, the header's rule carries on past the bar
    /// to where the frame ends, by the room the column would take less the gap after the bar.
    private static func theRightColumnStandsUnderTheMastersSectionAndTheWorkersBarStaysPut() {
        typealias G = DashboardPageGeometry
        defer { DashboardGrid.fit(measured: [:]) }
        for age in [0.0, 156.0] {
            DashboardGrid.fit(measured: [.age: age])
            let card = 1000.0
            let pad = 10.0
            let sectionLeft = card - pad - DashboardGrid.sectionWidth
            let columnLeft = card - pad - G.groupColumnWidth
            expect(columnLeft == sectionLeft, "the column's left edge is the section's (\(columnLeft) vs \(sectionLeft)) with the age cell at \(DashboardGrid.width(of: .age))")
            // A worker's content ends its frame's padding in from the frame: the frame ends `groupColumnGap` before the column with one, `workerInset` before the card's edge without.
            let barEndWithColumn = columnLeft - G.groupColumnGap - pad
            let contentEndWithout = card - G.workerInset - pad
            let barEndWithout = contentEndWithout - G.workerHeaderTrailRule - G.headerItemGap
            expect(barEndWithout == barEndWithColumn, "the bar ends at one x with and without the column: \(barEndWithout) vs \(barEndWithColumn)")
        }
        let wide = 1002.0
        expect(G.workerHeaderTrails(listWidth: wide, columnPresent: false), "a wide list whose group has no right column draws the rule past the bar")
        expect(!G.workerHeaderTrails(listWidth: wide, columnPresent: true), "a group with a right column draws none")
        expect(!G.workerHeaderTrails(listWidth: G.groupColumnMinListWidth - 1, columnPresent: false), "a narrow list keeps the bar at the line's end with the chips, no rule past it")
        expect(G.workerHeaderTrails(listWidth: G.groupColumnMinListWidth, columnPresent: false), "the list at the column's minimum still has the room, so the bar holds its place")
    }

    /// The grid's age cell follows the font the app measured: its widest pill plus the rule's 5 rounded up to the 5 rhythm, never under the designed
    /// 150, so a wider font widens the cell it overflows and nothing else; the project cell cuts its name and the health bar keeps its width.
    private static func theGridTakesItsWidthsFromTheMeasuredFont() {
        typealias Grid = DashboardGrid
        defer { Grid.fit(measured: [:]) }
        Grid.fit(measured: [.age: 101])
        expect(Grid.Cell.allCases.map(Grid.width(of:)) == [150, 150, 150], "JetBrains Mono's measures keep the designed widths, got \(Grid.Cell.allCases.map(Grid.width(of:)))")
        Grid.fit(measured: [.project: 400, .age: 156, .health: 400])
        expect(Grid.Cell.allCases.map(Grid.width(of:)) == [150, 165, 150], "a wider font widens the age cell it overflows (its pill and the 5 to the rule) and never the project cell or the bar, got \(Grid.Cell.allCases.map(Grid.width(of:)))")
        expect(Grid.sectionWidth == 485, "the section follows it, and the group's right column follows the section (485)")
        expect(DashboardPageGeometry.groupColumnWidth == 485, "the column is as wide as the widened section, got \(DashboardPageGeometry.groupColumnWidth)")
        Grid.fit(measured: [:])
        expect(Grid.width(of: .age) == 150 && Grid.sectionWidth == 470, "with nothing measured the cells are the designed ones")
    }

    /// A programmatic select, the page opening and a project filter bring the whole group into view.
    private static func aJumpBringsTheWholeGroupIntoView() {
        let nav = navigator(["m1", "w1", "m2", "w2", "w3"])
        var intents: [DashboardScrollIntent] = []
        nav.onScrollAnchor = { intents.append($0) }
        nav.select("m2")
        expect(intents == [.revealGroup(first: "m2", last: "w3")], "a select jumps to the group from its master to its last worker, got \(intents)")
        nav.select("w1")
        expect(intents.last == .revealGroup(first: "m1", last: "w1"), "a jump to a worker shows its group too, got \(intents)")
        nav.revealCursorGroup()
        expect(intents.last == .revealGroup(first: "m1", last: "w1") && intents.count == 3, "a filter change reveals the group the cursor stays in")
        let sidebar = navigator(["m1", "m2", "w2"])
        var landed: [DashboardScrollIntent] = []
        sidebar.onScrollAnchor = { landed.append($0) }
        sidebar.update(rows: navRows(["m2", "w2"]), attachedSessionID: nil)
        expect(landed == [.revealGroup(first: "m2", last: "w2")], "a cursor that lands again after a rebuild brings the new group into view, got \(landed)")
        // A page that opens with a restored selection (the attached session's row) shows that group.
        let opened = navigator(["m1", "w1", "m2", "w2", "w3"])
        var open: [DashboardScrollIntent] = []
        opened.onScrollAnchor = { open.append($0) }
        opened.open(attachedSessionID: "w3")
        expect(open == [.revealGroup(first: "m2", last: "w3")], "opening on a restored lower worker reveals its whole group, got \(open)")
        expect(opened.revealIntent() == .revealGroup(first: "m2", last: "w3"), "and the page can ask for it again when it appears")
        expect(DashboardScrollAnchor.intent(from: nil, to: nil, rows: []) == nil, "no row, no scroll")
        // Keys that come back to the list show the cursor's group, which the user may have scrolled away meanwhile.
        let back = navigator(["m1", "w1", "m2", "w2"])
        back.select("w2")
        var returned: [DashboardScrollIntent] = []
        back.onScrollAnchor = { returned.append($0) }
        back.focus(.detail)
        back.moveArea(.left)
        expect(back.area == .sessions && returned == [.revealGroup(first: "m2", last: "w2")], "⇧⌘H back to the list reveals the cursor's group, got \(returned)")
        back.moveArea(.right)
        expect(returned.count == 1, "leaving the list reveals nothing, got \(returned)")
    }

    /// Where the list scrolls to show a group: nowhere when it is in view, the least that shows it, and its top at the top when it is taller.
    private static func theListScrollsTheLeastToShowASpan() {
        func origin(_ top: Double, _ bottom: Double, at offset: Double, viewport: Double = 800) -> Double? {
            DashboardScrollTarget.origin(top: top, bottom: bottom, origin: offset, viewport: viewport, margin: 10)
        }
        expect(origin(100, 400, at: 0) == nil, "a group in view needs no scroll")
        expect(origin(10, 790, at: 0) == nil, "a group that just fits inside the margins needs none")
        expect(origin(900, 1300, at: 0) == 510, "a group below shows its bottom at the viewport's bottom, with the margin: \(String(describing: origin(900, 1300, at: 0)))")
        expect(origin(100, 400, at: 300) == 90, "a group above shows its top at the viewport's top, with the margin")
        expect(origin(700, 1000, at: 0) == 210, "a group half below scrolls only that far")
        expect(origin(900, 2000, at: 0) == 890, "a group taller than the list puts its header at the top")
        expect(origin(900, 2000, at: 890) == nil, "and stays there once it is")
        expect(origin(900, 1300, at: 0, viewport: 400) == 890, "a group taller than a short list does the same")
    }

    /// The cursor's group growing past the bottom edge scrolls the list to show it again, but only when it was fully in view, only for the
    /// cursor's group, only while the user is not scrolling, and never so far that the cursor's row leaves the view (decided 2026-12-10).
    private static func aGroupThatGrowsPastTheListsBottomIsShownAgain() {
        func span(_ top: Double, _ bottom: Double, origin: Double = 0, viewport: Double = 800) -> DashboardGroupSpan {
            DashboardGroupSpan(top: top, bottom: bottom, origin: origin, viewport: viewport)
        }
        func target(
            _ before: DashboardGroupSpan, _ after: DashboardGroupSpan, row: (top: Double, bottom: Double)? = nil, scrolling: Bool = false
        ) -> Double? {
            DashboardGroupGrowth.origin(before: before, after: after, row: row, margin: 10, userScrolling: scrolling)
        }
        expect(target(span(500, 780), span(500, 880)) == 90, "a group fully in view that grows past the bottom scrolls the least that shows it again, with the fade margin: \(String(describing: target(span(500, 780), span(500, 880))))")
        expect(target(span(500, 700), span(500, 760)) == nil, "growth that still ends inside the viewport scrolls nothing")
        expect(target(span(500, 700), span(500, 795)) == 5, "growth that ends inside the fade margin scrolls just that far")
        expect(target(span(500, 900), span(500, 1000)) == nil, "a group partly below the viewport before it grew is never pulled back")
        expect(target(span(900, 1100), span(900, 1200)) == nil, "nor one wholly out of view")
        expect(target(span(100, 400, origin: 300), span(100, 500, origin: 300)) == nil, "nor one partly above it")
        expect(target(span(500, 780), span(500, 880, origin: 40)) == nil, "a change that moved the scroll was a scroll, not growth")
        expect(target(span(500, 780), span(500, 880, viewport: 700)) == nil, "a resized viewport is not growth either")
        expect(target(span(500, 780), span(560, 840)) == nil, "a group moved down by growth above it, at the same height, scrolls nothing")
        expect(target(span(500, 780), span(500, 780)) == nil, "no growth, no scroll")
        expect(target(span(500, 780), span(500, 700)) == nil, "a shrinking group scrolls nothing")
        expect(target(span(500, 780), span(500, 880), scrolling: true) == nil, "while the user scrolls the list is not fought")
        // A group that grows taller than the viewport keeps its header at the top, and the cursor's row stays in view.
        expect(target(span(100, 700), span(100, 1000)) == 90, "a group taller than the viewport puts its header at the top")
        expect(target(span(100, 700), span(100, 1000), row: (top: 900, bottom: 960)) == 170, "but never so far that the cursor's row leaves the view: \(String(describing: target(span(100, 700), span(100, 1000), row: (top: 900, bottom: 960))))")
        expect(target(span(100, 700), span(100, 1000), row: (top: 120, bottom: 200)) == 90, "a row near the header leaves the header at the top")
        expect(target(span(500, 780), span(500, 880), row: (top: 840, bottom: 880)) == 90, "a row at the bottom of a group that fits is shown with it")
    }

    /// The user is scrolling during a gesture, with its momentum, and for a moment after the last wheel tick or drag.
    private static func scrollActivityCoversAGestureAndAMomentAfterIt() {
        let t = Date(timeIntervalSince1970: 1_000_000)
        var activity = DashboardScrollActivity()
        expect(!activity.isScrolling(at: t), "a list nobody scrolled is at rest")
        activity.began(at: t)
        expect(activity.isScrolling(at: t.addingTimeInterval(30)), "a gesture in progress is scrolling however long it lasts")
        activity.ended(at: t.addingTimeInterval(30))
        expect(activity.isScrolling(at: t.addingTimeInterval(30.2)), "just after it ends the user is still scrolling")
        expect(!activity.isScrolling(at: t.addingTimeInterval(30 + DashboardScrollActivity.grace + 0.1)), "and a moment later it is at rest")
        activity.moved(at: t.addingTimeInterval(60))
        expect(activity.isScrolling(at: t.addingTimeInterval(60.1)) && !activity.isScrolling(at: t.addingTimeInterval(61)), "a wheel tick or drag counts for the grace time")
    }

    /// A master's pane lists every pull request of its group, the master's and its workers', in the Watcher's order, each tagged with its session.
    private static func theMastersPaneListsEveryPullRequestOfItsGroupTagged() {
        let store = DashboardStore(calendar: tokyo)
        let requests = store.sync(repos: group(masters: ["m"], workers: ["w1", "w2"], rev: "r1"), isVisible: true)
        let rows = [
            pr(1, watchers: [("m", "2026-12-01T10:00:00Z")]),
            pr(2, watchers: [("w1", "2026-12-01T10:00:00Z")]),
            pr(3, watchers: [("w2", "2026-12-01T10:00:00Z")]),
        ]
        _ = store.apply(rows, for: requests.pullRequests[0])
        store.flushPendingRebuild()
        let pane = store.pane
        expect(pane?.pullRequestCount == 3, "the pane counts every pull request of the group, got \(String(describing: pane?.pullRequestCount))")
        let tags = pane?.pullRequests.map { $0.watcherTags.map(\.title) }
        expect(tags?.allSatisfy { $0.count == 1 } == true, "each is tagged with one session, got \(String(describing: tags))")
        let owners = Dictionary(uniqueKeysWithValues: (pane?.pullRequests ?? []).map { ($0.pullRequest.number, $0.watcherTags.first?.title ?? "") })
        expect(owners == [1: "m", 2: "w1", 3: "w2"], "the master's own and each worker's carry its title, got \(owners)")
        store.navigator.select("w1")
        expect(store.pane?.pullRequests.map(\.pullRequest.number) == [2] && store.pane?.pullRequests.first?.watcherTags.isEmpty == true, "a worker's pane lists its own, untagged")
    }

    private static func paneKeysScrollAndHDoesNothing() {
        let nav = navigator(["m1"])
        expect(nav.paneScroll == nil, "nothing has scrolled")
        nav.moveArea(.right)
        _ = nav.handle(key("j"))
        expect(nav.paneScroll?.step == .lines(1) && nav.cursorID == "m1" && nav.area == .detail, "j in the pane scrolls it a line and moves nothing else")
        let first = nav.paneScroll?.serial
        _ = nav.handle(key("j"))
        expect(nav.paneScroll?.step == .lines(1) && nav.paneScroll?.serial != first, "a second j is a second request")
        _ = nav.handle(key("k"))
        expect(nav.paneScroll?.step == .lines(-1), "k scrolls up")
        _ = nav.handle(key("f", [.control]))
        expect(nav.paneScroll?.step == .pages(1), "the page keys scroll a page")
        _ = nav.handle(key("d", [.control]))
        expect(nav.paneScroll?.step == .pages(0.5), "and half a page")
        _ = nav.handle(key("G"))
        expect(nav.paneScroll?.step == .bottom, "G scrolls to the bottom")
        _ = nav.handle(key("g"))
        _ = nav.handle(key("g"))
        expect(nav.paneScroll?.step == .top, "gg to the top")
        expect(nav.handle(key(nil, keyCode: 36)) == .none && nav.handle(key("o")) == .none && nav.handle(key("f")) == .none, "Return, o and f are not the pane's")
        expect(nav.handle(key("l")) == .none && nav.area == .detail, "l has nowhere further to go")
        expect(nav.handle(key(nil, keyCode: 53)) == .leave, "Esc leaves from the pane too")
        expect(nav.handle(key("h")) == .none && nav.area == .detail, "h does nothing in the pane: ⇧⌘H goes back to the row")
        nav.moveArea(.left)
        _ = nav.handle(key("j"))
        expect(nav.cursorID == "m1" && nav.area == .sessions, "j and k never leave the list for the pane")
    }

    private static func pullRequestCursorLook() {
        let row = PullRequestDisplayRow.make(from: [pr(1, watchers: [("m", "2026-12-01T10:00:00Z")])], selectedSessionID: nil, sessions: [])[0]
        expect(row.look(isCursor: true, areaFocused: true) == .highlighted, "the pull request under the cursor takes the app's cursor look")
        expect(row.look(isCursor: false, areaFocused: true) == .rest, "the others rest")
        expect(row.look(isCursor: true, areaFocused: false) == .rest, "and the cursor hides when the keys leave the list")
        expect(row.look(isCursor: false, areaFocused: true).underPointer(true) == RowLook.hovered, "hover stays the outline")
    }

    private static func fullMessageIsReadOnSelectionAndWhenTheRowMovesOn() {
        let store = DashboardStore(calendar: tokyo)
        var requested: [LastMessageRequest] = []
        store.onMessageRequest = { requested.append($0) }
        var repos = group(masters: ["m", "m2"], workers: ["w1"])
        let first = date("2026-12-01T00:20:00Z")
        repos[0].sessions[0].lastMessage = TrackerMessage(text: "preview of one", at: first)
        repos[0].sessions[2].lastMessage = TrackerMessage(text: "preview of two", at: first)
        _ = store.sync(repos: repos, isVisible: true)
        expect(requested.map(\.sessionID) == ["m"], "opening the page reads the selected master's whole message, got \(requested.map(\.sessionID))")
        let json = requested[0].jsonObject(id: "x")
        expect(json["method"] as? String == "last_message" && (json["data"] as? [String: Any])?["session_id"] as? String == "m", "the request is last_message with the session id")
        func shown() -> [String]? {
            if case .message(let message)? = store.pane?.body { return message?.paragraphs }
            return nil
        }
        expect(shown() == ["preview of one"], "until it comes back the pane shows the row's preview, got \(String(describing: shown()))")
        _ = store.sync(repos: repos, isVisible: true)
        expect(requested.count == 1, "a pending read is not asked twice")
        store.receive(LastMessagePayload(sessionID: "m", text: "The whole of one.\n\nMore.", at: "2026-12-01T00:20:00Z"), for: requested[0])
        expect(shown() == ["The whole of one.", "More."], "then the pane shows the whole message, got \(String(describing: shown()))")

        store.navigator.select("w1")
        expect(requested.count == 1, "a worker needs no read")
        store.navigator.select("m2")
        expect(requested.map(\.sessionID) == ["m", "m2"], "selecting another master reads its message")
        store.navigator.select("m")
        expect(requested.count == 2 && shown() == ["The whole of one.", "More."], "going back needs no new read: the whole message is kept")

        repos[0].sessions[0].lastMessage = TrackerMessage(text: "newer preview", at: date("2026-12-01T00:30:00Z"))
        _ = store.sync(repos: repos, isVisible: true)
        expect(requested.map(\.sessionID) == ["m", "m2", "m"], "when the row's message moves on the selected master is read again")
        expect(shown() == ["newer preview"], "and the preview shows meanwhile, not the old whole message, got \(String(describing: shown()))")
        store.fail(requested[2], error: ServeClientError.connect("down"))
        _ = store.sync(repos: repos, isVisible: true)
        expect(requested.count == 3 && shown() == ["newer preview"], "a failed read is not retried for the same message, and the preview stays")

        // A daemon that does not know the method is not asked again; opening the page tries once more.
        _ = store.sync(repos: repos, isVisible: false)
        _ = store.sync(repos: repos, isVisible: true)
        expect(requested.count == 4, "showing the page again asks again, got \(requested.count)")
        store.fail(requested[3], error: ServeClientError.unknownMethod("last_message"))
        store.navigator.select("m2")
        expect(requested.count == 4 && shown() == ["preview of two"], "an unknown method ends the asking and keeps the previews")
        store.receive(LastMessagePayload(sessionID: "m2", text: nil, at: nil), for: requested[1])
        expect(shown() == ["preview of two"], "a reply with no message changes nothing")
    }

    private static func rowsShowEveryPullRequestTheyOwn() {
        let store = DashboardStore(calendar: tokyo)
        let requests = store.sync(repos: group(masters: ["m"], workers: ["w1"], rev: "r1"), isVisible: true)
        let rows = (1...5).map { pr($0, watchers: [("m", "2026-12-01T10:00:00Z")]) } + [pr(9, watchers: [("w1", "2026-12-01T10:00:00Z")])]
        _ = store.apply(rows, for: requests.pullRequests[0])
        store.flushPendingRebuild()
        let master = store.page.groups[0].master
        expect(master.pullRequests.count == 5, "the row keeps every pull request it owns, got \(master.pullRequests.count)")
        expect(store.pane?.pullRequestCount == 6 && store.pane?.pullRequests.count == 6, "the master's pane lists all five and its worker's one")
        let worker = store.page.groups[0].workers[0]
        expect(worker.pullRequests.count == 1, "a worker's row has its own one")
    }

    private static func summaryCountsEverySessionByStatus() {
        func session(_ id: String, _ state: String, role: String = "worker", parent: String = "m") -> TrackerSession {
            TrackerSession(id: id, title: id, repoName: "A", agent: "claude", role: role, state: state, parentID: role == "master" ? "" : parent)
        }
        let sessions = [
            session("m", "done", role: "master"), session("w1", "working"), session("w2", "working"), session("w3", "working"),
            session("w4", "blocked"), session("w5", "done"), session("w6", "needs-input"),
        ]
        let summary = DashboardSummary.make(sessions: sessions)
        expect(summary.total == 7 && summary.totalLabel == "7 sessions", "the total counts masters and workers, got \(summary.totalLabel)")
        expect(summary.entries.map(\.label) == ["Working", "Done", "Blocked", "Needs input"], "only statuses with sessions list, in the fixed order, got \(summary.entries.map(\.label))")
        expect(summary.entries.map(\.count) == [3, 2, 1, 1], "each with its count, got \(summary.entries.map(\.count))")
        expect(DashboardSummary.make(sessions: [session("m", "working", role: "master")]).totalLabel == "1 session", "one session is singular")
        expect(DashboardSummary.make(sessions: []).entries.isEmpty && DashboardSummary.make(sessions: []).total == 0, "an empty page lists none")
        let stopped = TrackerSession(id: "s", title: "s", repoName: "A", agent: "claude", role: "worker", state: "stopped", lifecycle: "stopped", parentID: "m")
        expect(DashboardSummary.make(sessions: [stopped]).entries.map(\.label) == ["Stopped"], "a stopped session reads Stopped, not its tag's long label")
        let page = DashboardPage(groups: [DashboardGroup(
            projectName: "A",
            master: DashboardRow(session: session("m", "working", role: "master"), kind: .master, lines: [], runtime: [], pullRequests: []),
            workers: [DashboardRow(session: session("w", "done"), kind: .worker, lines: [], runtime: [], pullRequests: [])]
        )])
        expect(page.summary.total == 2 && page.summary.entries.map(\.count) == [1, 1], "the page's summary counts its rows")
    }

    private static func fOpensTheFilterMenuAndEscClosesItBeforeLeaving() {
        let store = DashboardStore(calendar: tokyo)
        _ = store.sync(repos: group(masters: ["m"], workers: ["w1"]), isVisible: true)
        expect(store.handle(key("f")) == .none && store.filterMenu.isOpen, "f on the sessions list opens the filter menu")
        expect(store.handle(key("f")) == .none && !store.filterMenu.isOpen, "and closes it again")
        expect(store.navigator.cursorID == "m", "the cursor stays where it was")
        _ = store.handle(key("f"))
        expect(store.handle(key(nil, keyCode: 53)) == .none && !store.filterMenu.isOpen, "Esc closes an open menu before it leaves the page")
        expect(store.handle(key(nil, keyCode: 53)) == .leave, "and leaves once it is closed")
        _ = store.sync(repos: group(masters: ["m", "n"], workers: []), isVisible: true)
        _ = store.handle(key("f"))
        expect(store.handle(key("j")) == .none && store.filterMenu.cursor == 1, "j moves the open menu's cursor")
        expect(store.navigator.cursorID == "m", "and not the list's")
        expect(store.handle(key("k")) == .none && store.filterMenu.cursor == 0, "k moves it back")
        let first = WorkerLogAction.allCases[0]
        let ticked = store.actions.contains(first)
        expect(store.handle(key(nil, keyCode: 36)) == .none && store.actions.contains(first) != ticked, "Return ticks the menu's row")
        _ = store.handle(key(nil, keyCode: 36))
        expect(store.handle(key("f")) == .none && !store.filterMenu.isOpen, "f closes the open menu")
        expect(store.handle(key("j")) == .none && store.navigator.cursorID == "n", "with it closed, j moves the list again")
        let nav = navigator(["m1"])
        expect(nav.handle(key("f")) == .toggleFilter, "the navigator reports f for the store")
        nav.focus(.detail)
        expect(nav.handle(key("f")) == .none, "f is the sessions list's key, not the pane's")
        for letter in ["j", "k", "g", "G", "o"] {
            expect(Keymap.matches(key(letter), .toggleFilterMenu) == false, "\(letter) is not the filter key")
        }
        expect(Keymap.Command.toggleDashboard.title == "Battle Report", "the View menu item is named Battle Report")
    }

    private static func clicksSelectAtOnceAndDoubleClicksJump() {
        let nav = navigator(["m1", "w1", "m2"])
        expect(nav.click("w1", count: 1) == .none && nav.cursorID == "w1", "the first click selects the row and does not jump")
        expect(nav.click("m2", count: 1) == .none && nav.cursorID == "m2", "another row's click moves the cursor there")
        expect(nav.click("m2", count: 2) == .jump("m2") && nav.cursorID == "m2", "the second click of a double click jumps")
        expect(nav.click("w1", count: 2) == .jump("w1") && nav.cursorID == "w1", "a double click on another row selects it and jumps to it")
        nav.focus(.detail)
        expect(nav.click("m1", count: 1) == .none && nav.area == .sessions && nav.cursorID == "m1", "a click gives the sessions list the keys when it had not")
        expect(nav.click("gone", count: 2) == .none && nav.cursorID == "m1", "a click on a row the page does not list does nothing")
        nav.moveArea(.right)
        _ = nav.click("m2", count: 2)
        expect(nav.area == .sessions, "a jumping double click takes the keys too")
    }

    private static func paneFollowsTheCursorAndShowsWhatEachKindShows() {
        let store = DashboardStore(calendar: tokyo)
        var repos = group(masters: ["m"], workers: ["w1", "w2"], rev: "r1")
        let said = date("2026-12-01T00:20:00Z")
        repos[0].sessions[0].lastMessage = TrackerMessage(text: "**Done.**\n\nSecond paragraph with `code`.\n- one\n- two", at: said)
        let requests = store.sync(repos: repos, isVisible: true)
        expect(store.pane?.entry.id == "m" && store.pane?.isMaster == true, "the pane opens on the cursor's session, the first master")
        let message = { () -> DashboardPaneMessage? in
            if case .message(let message)? = store.pane?.body { return message }
            return nil
        }()
        expect(message?.paragraphs == ["Done.", "Second paragraph with code. one two"], "a master's pane holds its whole message as plain paragraphs, got \(String(describing: message?.paragraphs))")
        expect(message?.time == "09:20", "with the message's own time, got \(String(describing: message?.time))")
        _ = store.receive(WorkerFeedPayload(entries: (0..<6).flatMap { (index: Int) -> [WorkerFeedEntry] in
            [entry(TimeInterval(index * 2), "w1", "say", "line \(index)"), entry(TimeInterval(index * 2 + 1), "w1", "thinking", "hidden \(index)")]
        }), for: requests.feeds[0])
        store.navigator.select("w1")
        expect(store.pane?.entry.id == "w1" && store.pane?.isMaster == false, "the pane follows the cursor onto a worker")
        guard case .workerLog(let lines)? = store.pane?.body else {
            expect(false, "a worker's pane is its Worker Log")
            return
        }
        expect(lines.count == 12 && lines.count > DashboardModel.workerEntryLimit, "it holds more lines than the row's three, got \(lines.count)")
        expect(lines.contains { $0.kind == .thinking }, "with nothing ticked thinking shows, as in the Worker Log")
        expect(store.pane?.pullRequests.isEmpty == true && store.pane?.pullRequestCount == 0, "a session with no PRs shows none")
        if let thinking = WorkerLogAction.allCases.firstIndex(of: .thinking) {
            store.toggleAction(at: thinking)
        }
        if case .workerLog(let ticked)? = store.pane?.body {
            expect(ticked.allSatisfy { $0.kind == .thinking } && !ticked.isEmpty, "the Action ticks narrow the pane's lines as they do the rows'")
        }
        let before = store.pane
        _ = store.receive(WorkerFeedPayload(entries: [entry(100, "w1", "thinking", "newer")]), for: requests.feeds[0])
        store.flushPendingRebuild()
        expect(store.pane != before, "a read that lands changes the pane, so it redraws")
        store.navigator.update(rows: [], attachedSessionID: nil)
        expect(store.pane == nil, "an empty page has no pane")
    }

    private static func plainTextKeepsParagraphsWithoutLeadingSpace() {
        expect(DashboardPlainText.paragraphs("  first line\nsecond\n\n\n  Next one  \n") == ["first line second", "Next one"], "paragraphs split on blank lines, with no space before or after any")
        expect(DashboardPlainText.paragraphs("   \n\n").isEmpty, "blank text has none")
        expect(DashboardPlainText.paragraphs("# Plan\n\n- a\n- b\n\n```\ncode\n```") == ["Plan", "a b", "code"], "markdown is stripped as on the rows")
    }

    private static func cursorAndHoverLooks() {
        expect(DashboardLook.row(isCursor: true, isShown: false, areaFocused: true) == .hovered, "the cursor row is the hover outline while the list has the keys")
        expect(DashboardLook.row(isCursor: true, isShown: false, areaFocused: false) == .rest, "it hides when the keys leave, like every pure cursor")
        expect(DashboardLook.row(isCursor: false, isShown: false, areaFocused: true) == .rest, "no other row is lit")
        expect(DashboardLook.row(isCursor: false, isShown: true, areaFocused: false) == .highlighted, "the shown row keeps its fill whichever area has the keys")
        expect(DashboardLook.groupIsLit(containsShown: true, modalDrawn: false), "the group of the session the pane shows takes the panel, whichever area has the keys")
        expect(!DashboardLook.groupIsLit(containsShown: false, modalDrawn: false), "and no other group does")
        expect(!DashboardLook.groupIsLit(containsShown: true, modalDrawn: true), "a modal over the page takes the panel with the keys")
        expect(DashboardLook.row(isCursor: false, isShown: false, areaFocused: true).underPointer(true) == RowLook.hovered, "the pointer is the standard hover outline, no fill, on a resting row")
        expect(DashboardLook.row(isCursor: true, isShown: true, areaFocused: true).underPointer(true) == RowLook.shownCursor, "a hovered row that is both keeps its look")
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
        TrackerSession(id: id, title: id, repoName: "A", agent: "codex", role: "worker", state: "working", parentID: parent)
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

    // MARK: - The message field

    private static func iEntersTheMessageFieldAndEscReturnsTheKeysWhereTheyWere() {
        let nav = navigator(["m1", "w1", "m2"])
        nav.select("w1")
        expect(nav.handle(key("i")) == .focusCompose && nav.area == .compose && nav.cursorID == "w1", "i on a row puts the keys in the field, the cursor staying")
        expect(nav.composeKey(key(nil, keyCode: 53)) == .leave && nav.area == .sessions && nav.cursorID == "w1", "Esc returns the keys to the list, cursor where it was")

        nav.focus(.detail)
        expect(nav.handle(key("i")) == .focusCompose && nav.area == .compose, "i from the pane enters the field")
        _ = nav.composeKey(key(nil, keyCode: 53))
        expect(nav.area == .detail && nav.cursorID == "w1", "Esc returns the keys to the pane")

        nav.focus(.sessions)
        expect(nav.enterCompose() && nav.enterCompose() && nav.area == .compose, "entering twice (i, then the field taking the keyboard) is one entry")
        nav.leaveCompose()
        expect(nav.area == .sessions, "and one leave returns to the area it came from, not to the field")

        let empty = navigator([])
        expect(empty.handle(key("i")) == .none && empty.area == .sessions, "a page with no session has no field to enter")
        expect(Keymap.matches(key("i"), .composeMessage) && !Keymap.matches(key("i", [.command]), .composeMessage), "i is the key, and ⌘i is not")

        let lost = navigator(["m1"])
        _ = lost.handle(key("i"))
        expect(lost.handle(key("j")) == .none && lost.area == .sessions, "a press that reaches the page while the field has the keys means the field lost them: the list takes them back")
    }

    private static func theFieldTakesReturnToSendAndShiftReturnForALine() {
        let nav = navigator(["m1"])
        _ = nav.handle(key("i"))
        expect(nav.composeKey(key("\r", keyCode: 36)) == .send && nav.area == .compose, "Return sends and the field keeps the keys")
        expect(nav.composeKey(key("\r", keyCode: 76)) == .send, "keypad Enter sends")
        expect(nav.composeKey(key("\r", [.shift], keyCode: 36)) == .type, "Shift-Return is the text's: a new line")
        for letter in ["j", "k", "i", "h", "l", "f", "g"] {
            expect(nav.composeKey(key(letter)) == .type && nav.area == .compose, "\(letter) types in the field")
        }
        expect(nav.composeKey(key(nil, keyCode: 53)) == .leave && nav.area == .sessions, "Esc leaves the field, not the page")
        expect(nav.handle(key(nil, keyCode: 53)) == .leave, "and the next Esc leaves the page")

        let store = DashboardStore(calendar: tokyo)
        _ = store.sync(repos: group(masters: ["m"], workers: ["w1"]), isVisible: true)
        let requested = store.compose.focusRequest
        expect(store.handle(key("i")) == .none && store.navigator.area == .compose && store.compose.focusRequest == requested + 1, "the store turns i into a focus request for the field")
        expect(store.composeFocusChanged(false) && store.navigator.area == .sessions, "the field losing the keyboard returns the keys, and asks the page to take it")
        expect(!store.composeFocusChanged(false), "a second loss is nothing")
        expect(!store.composeFocusChanged(true) && store.navigator.area == .compose, "a click in the field enters it")
        store.navigator.leaveCompose()
        _ = store.sync(repos: group(masters: ["m"]), isVisible: true)
        _ = store.handle(key("i"))
        _ = store.sync(repos: group(masters: ["m"]), isVisible: false)
        expect(store.navigator.area == .sessions, "hiding the page leaves the field")
    }

    private static func aSendClearsTheFieldOnlyWhenTheMessageWent() {
        let store = DashboardStore(calendar: tokyo)
        _ = store.sync(repos: group(masters: ["m"], workers: ["w1"]), isVisible: true)
        var sent: [(String, ServeMutationRequest)] = []
        store.onSendRequest = { sent.append(($0, $1)) }

        store.send()
        expect(sent.isEmpty, "an empty field sends nothing")
        store.compose.setDraft("  \n ", for: "m")
        store.send()
        expect(sent.isEmpty, "nor does a blank one")

        store.compose.setDraft("Please rebase\nonto main.", for: "m")
        store.send()
        expect(sent.count == 1 && sent[0].0 == "m" && sent[0].1.method == "session.send", "Return sends the pane's session its draft as session.send")
        expect(sent[0].1.data == ["session_id": "m", "text": "Please rebase\nonto main."], "the text goes as typed, line breaks kept")
        expect(store.compose.draft(for: "m").isEmpty, "the field clears at once")
        store.send()
        expect(sent.count == 1 && store.compose.isSending("m"), "a second Return while the send is out sends nothing")

        store.compose.finish(sessionID: "m", result: .success(SessionSendPayload(sessionID: "m", delivery: "accepted")))
        expect(store.compose.draft(for: "m").isEmpty && store.compose.status?.outcome == .accepted && !store.compose.isSending("m"), "accepted clears the field and says so")
        store.compose.setDraft("again", for: "m")
        store.send()
        store.compose.finish(sessionID: "m", result: .success(SessionSendPayload(sessionID: "m", delivery: "submitted")))
        expect(store.compose.draft(for: "m").isEmpty && store.compose.status?.outcome == .submitted, "submitted clears it too")

        store.compose.setDraft("hold", for: "m")
        store.send()
        store.compose.finish(sessionID: "m", result: .success(SessionSendPayload(sessionID: "m", delivery: "", reason: "text is typed in the input line")))
        expect(store.compose.draft(for: "m") == "hold" && store.compose.status?.outcome == .held("text is typed in the input line"), "a held send puts the text back and shows the daemon's reason")
        expect(store.compose.status?.outcome.text == "Held: text is typed in the input line" && store.compose.status?.outcome.statusKind == .blocked, "the line names it held, in the Blocked colour")
        store.compose.setDraft("hold on", for: "m")
        expect(store.compose.status == nil, "typing again drops the refusal's line")

        store.send()
        store.compose.finish(sessionID: "m", result: .failure(ServeClientError.serverRejected("worker session is not running")))
        expect(store.compose.draft(for: "m") == "hold on" && store.compose.status?.outcome == .failed("worker session is not running"), "a failed send puts the text back and shows the error")

        store.send()
        store.compose.setDraft("hold on, and more", for: "m")
        store.compose.finish(sessionID: "m", result: .success(SessionSendPayload(sessionID: "m", delivery: "accepted")))
        expect(store.compose.draft(for: "m") == "hold on, and more", "text written while the send was out is not cleared with it")

        expect(DashboardSendOutcome.accepted.lifetime < DashboardSendOutcome.held("x").lifetime, "a sent message's line is a flash, a refusal's stays long enough to read")
        var shown: [(Int, TimeInterval)] = []
        store.compose.onStatus = { shown.append(($0, $1)) }
        store.compose.setDraft("x", for: "m")
        store.send()
        store.compose.finish(sessionID: "m", result: .success(SessionSendPayload(sessionID: "m", delivery: "accepted")))
        let first = store.compose.status?.serial ?? -1
        expect(shown.count == 1 && shown[0].0 == first, "a line asks the app to expire it")
        store.compose.setDraft("y", for: "m")
        store.send()
        store.compose.finish(sessionID: "m", result: .success(SessionSendPayload(sessionID: "m", delivery: "accepted")))
        store.compose.expire(serial: first)
        expect(store.compose.status != nil, "an old line's expiry does not clear a newer one")
        store.compose.expire(serial: store.compose.status?.serial ?? -1)
        expect(store.compose.status == nil, "its own expiry does")
    }

    private static func draftsBelongToTheirSessionAndTheLineToItsSend() {
        let store = DashboardStore(calendar: tokyo)
        _ = store.sync(repos: group(masters: ["m"], workers: ["w1"]), isVisible: true)
        var sent: [String] = []
        store.onSendRequest = { id, _ in sent.append(id) }
        store.compose.setDraft("for the master", for: "m")
        store.navigator.select("w1")
        expect(store.compose.draft(for: "w1").isEmpty && store.compose.draft(for: "m") == "for the master", "the worker's field is its own; the master's draft waits")
        store.send()
        expect(sent.isEmpty, "Return in the worker's empty field sends nothing, whatever the master's draft says")
        store.compose.setDraft("for the worker", for: "w1")
        store.send()
        expect(sent == ["w1"], "a send goes to the session the pane shows")
        store.compose.finish(sessionID: "w1", result: .success(SessionSendPayload(sessionID: "w1", delivery: "accepted")))
        store.navigator.select("m")
        expect(store.compose.status?.sessionID == "w1", "the line belongs to the session it was sent to (the pane shows it only there)")
        _ = store.sync(repos: group(masters: ["m"]), isVisible: true)
        expect(store.compose.draft(for: "m") == "for the master" && store.compose.status == nil, "a session that leaves takes its line with it, the others keep their drafts")
    }

    private static func theSendReplyReadsAsWhatHappened() {
        func payload(_ json: String) -> SessionSendPayload? {
            try? JSONDecoder().decode(SessionSendPayload.self, from: Data(json.utf8))
        }
        let accepted = payload(#"{"session_id":"qm-demo","delivery":"accepted"}"#)
        let held = payload(#"{"session_id":"qm-demo","delivery":"","reason":"no input box is on the screen, so a dialog may be up"}"#)
        expect(accepted.map(DashboardSendOutcome.init) == .accepted, "accepted decodes")
        expect(held.map(DashboardSendOutcome.init) == .held("no input box is on the screen, so a dialog may be up"), "a held reply carries the screen check's reason")
        expect(DashboardSendOutcome(SessionSendPayload(sessionID: "s", delivery: "")) == .held("the session did not take it"), "a held reply with no reason still says it was held")
        expect(DashboardSendOutcome(SessionSendPayload(sessionID: "s", delivery: "received")).sent == false, "a label the app does not know is not taken as sent")
        expect(DashboardSendOutcome.accepted.text == "Accepted" && DashboardSendOutcome.submitted.text == "Submitted", "the labels are what happened, never received")
        expect(DashboardSendOutcome.accepted.statusKind == nil && DashboardSendOutcome.failed("x").text == "Not sent: x", "a sent line is plain, a failed one reads not sent")
    }

    private static func sessionSendRequestCarriesTheSessionAndTheText() {
        guard let request = try? ServeMutationRequests.sessionSend(sessionID: "qm-demo", text: " Please rebase on main.\n") else {
            expect(false, "a session and a text make a request")
            return
        }
        expect(request.method == "session.send" && request.data == ["session_id": "qm-demo", "text": "Please rebase on main."], "the request is session.send with the session and the trimmed text")
        let object = request.jsonObject(id: "send") as NSDictionary
        expect((object["data"] as? NSDictionary)?["text"] as? String == "Please rebase on main.", "the text is in the data")
        for (id, text) in [("", "hi"), ("qm-demo", ""), ("qm-demo", " \n ")] {
            expect((try? ServeMutationRequests.sessionSend(sessionID: id, text: text)) == nil, "a request with no session or no text is refused: '\(id)' '\(text)'")
        }
    }
}
