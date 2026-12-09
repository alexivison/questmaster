import Foundation
import QuestmasterCore

struct PageVisibilityTests {
    static func run() {
        observersRunAfterTheFlagChangesAndOnlyOnShow()
        observationTokensUnsubscribe()
        switchingPagesSetsBothFlagsBeforeCatchUpRuns()
        clockGateFollowsAppearanceAndPage()
        docksReadOnlyWhileTheTerminalPageShows()
        heldDocksAskNothingAndCatchUpWithTheirCursors()
        print("PageVisibilityTests: all tests passed")
    }

    private static func observersRunAfterTheFlagChangesAndOnlyOnShow() {
        let page = PageVisibility(isShowing: false)
        var seen: [Bool] = []
        let token = page.onShow { seen.append(page.isShowing) }
        page.setShowing(false)
        expect(seen.isEmpty, "setting the flag it already has runs nothing")
        page.setShowing(true)
        expect(seen == [true], "a show runs its observers once, with the flag already set")
        page.setShowing(true)
        expect(seen == [true], "a page that already shows is not shown again")
        page.setShowing(false)
        expect(seen == [true], "hiding runs no show observer")
        page.setShowing(true)
        expect(seen == [true, true], "each show runs them")
        _ = token
    }

    private static func observationTokensUnsubscribe() {
        let page = PageVisibility(isShowing: false)
        var runs = 0
        var token: PageVisibilityObservation? = page.onShow { runs += 1 }
        token?.cancel()
        page.setShowing(true)
        expect(runs == 0, "a cancelled observation runs nothing")
        page.setShowing(false)
        token = page.onShow { runs += 1 }
        token = nil
        page.setShowing(true)
        expect(runs == 0, "a released observation runs nothing")
        expect(PageVisibility.alwaysShowing.isShowing, "a view outside the shell sees a page that shows")
    }

    private static func switchingPagesSetsBothFlagsBeforeCatchUpRuns() {
        let pages = ShellPages()
        expect(pages.terminal.isShowing && !pages.dashboard.isShowing, "the terminal page shows first")
        var atCatchUp: [(terminal: Bool, dashboard: Bool)] = []
        let token = pages.terminal.onShow { atCatchUp.append((pages.terminal.isShowing, pages.dashboard.isShowing)) }
        pages.show(.dashboard)
        expect(!pages.terminal.isShowing && pages.dashboard.isShowing, "the Battle Report shows and the terminal page is held")
        expect(atCatchUp.isEmpty, "showing the Battle Report catches the terminal page up on nothing")
        pages.show(.dashboard)
        pages.show(.terminal)
        expect(atCatchUp.count == 1 && atCatchUp[0].terminal && !atCatchUp[0].dashboard,
               "the Battle Report is already held when the terminal page catches up")
        _ = token
    }

    private static func clockGateFollowsAppearanceAndPage() {
        var gate = ClockSubscriptionGate()
        expect(gate.update(wantsClock: true, onScreen: false, pageShows: true) == nil, "a view not on screen holds no clock")
        expect(gate.update(wantsClock: true, onScreen: true, pageShows: true) == .subscribe, "on screen on a page that shows subscribes")
        expect(gate.update(wantsClock: true, onScreen: true, pageShows: true) == nil, "nothing changed, nothing to do")
        expect(gate.update(wantsClock: true, onScreen: true, pageShows: false) == .unsubscribe, "a hidden page's view lets the clock go while still on screen")
        expect(gate.update(wantsClock: true, onScreen: false, pageShows: false) == nil, "leaving a hidden page changes nothing")
        expect(gate.update(wantsClock: true, onScreen: true, pageShows: true) == .subscribe, "the page showing again takes the clock back")
        expect(gate.update(wantsClock: true, onScreen: false, pageShows: true) == .unsubscribe, "leaving the screen lets it go")
        expect(gate.update(wantsClock: false, onScreen: true, pageShows: true) == nil, "a view with no live time never subscribes")
    }

    private static func docksReadOnlyWhileTheTerminalPageShows() {
        let pages = ShellPages()
        expect(pages.dockReads(panelOpen: true), "an open panel reads while the terminal page shows")
        expect(!pages.dockReads(panelOpen: false), "a closed panel reads nothing")
        pages.show(.dashboard)
        expect(!pages.dockReads(panelOpen: true), "an open panel reads nothing under the Battle Report")
        pages.show(.terminal)
        expect(pages.dockReads(panelOpen: true), "and reads again once the terminal page shows")
    }

    /// The wiring `AppDelegate` runs: each sync of the Worker Log and the Watcher passes `dockReads`, and the terminal page's
    /// show runs both again. Counts every request the two docks' stores ask for.
    private static func heldDocksAskNothingAndCatchUpWithTheirCursors() {
        let pages = ShellPages()
        let log = WorkerChatStore(calendar: Calendar(identifier: .gregorian))
        let watcher = PullRequestStore()
        var feedRequests: [WorkerFeedRequest] = []
        var pullRequests: [PullRequestsRequest] = []
        var revision = 1
        var chatAt = 0.0

        func sessions() -> [TrackerSession] {
            var worker = TrackerSession(id: "w1", title: "Worker", repoName: "Repo", agent: "claude", role: "worker", parentID: "m")
            worker.lastChatAt = chatAt == 0 ? nil : Date(timeIntervalSince1970: chatAt)
            return [TrackerSession(id: "m", title: "Master", repoName: "Repo", agent: "claude", role: "master", pullRequestsRev: "\(revision)"), worker]
        }
        func sync() {
            let reads = pages.dockReads(panelOpen: true)
            if let request = log.sync(selectedSessionID: "m", sessions: reads ? sessions() : [], isVisible: reads) {
                feedRequests.append(request)
            }
            if let request = watcher.sync(selectedSessionID: "m", sessions: sessions(), isVisible: reads) {
                pullRequests.append(request)
            }
        }
        let token = pages.terminal.onShow { sync() }

        sync()
        expect(feedRequests.count == 1 && pullRequests.count == 1, "the first sync reads each once")
        let cursor = WorkerFeedCursor(offset: 100, fileID: "f1")
        _ = log.receive(WorkerFeedPayload(entries: [entry(1, "first")], cursors: ["w1": cursor], hasMore: ["w1": false]), for: feedRequests[0])
        _ = watcher.apply(response: [], for: pullRequests[0])

        pages.show(.dashboard)
        for step in 1...20 {
            chatAt += 1
            revision += 1
            sync()
            expect(feedRequests.count == 1 && pullRequests.count == 1, "no read while the Battle Report shows (push \(step))")
        }

        pages.show(.terminal)
        expect(feedRequests.count == 2, "showing the terminal page asks the Worker Log once, got \(feedRequests.count)")
        expect(pullRequests.count == 2, "showing the terminal page asks the Watcher once, got \(pullRequests.count)")
        expect(feedRequests[1].cursors["w1"] == cursor, "the Worker Log reads on from the cursor it kept")
        expect(pullRequests[1].revision == "\(revision)", "the Watcher asks for the latest revision")
        sync()
        expect(feedRequests.count == 2 && pullRequests.count == 2, "a sync while those reads are out asks for nothing more")

        _ = log.receive(WorkerFeedPayload(entries: [entry(2, "held entry")], cursors: ["w1": WorkerFeedCursor(offset: 200, fileID: "f1")], hasMore: ["w1": false]), for: feedRequests[1])
        expect(log.lines.count == 2, "the entry that came while held is in the log, with the one before it, got \(log.lines.count)")
        token.cancel()
    }

    private static func entry(_ seconds: TimeInterval, _ text: String) -> WorkerFeedEntry {
        WorkerFeedEntry(
            timestamp: ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: 1_800_000_000 + seconds)),
            workerID: "w1", workerTitle: "Worker", kind: "say", text: text
        )
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        precondition(condition(), message)
    }
}
