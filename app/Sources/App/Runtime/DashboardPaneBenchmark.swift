#if DEBUG
import AppKit
import Darwin
import Foundation
import QuestmasterCore
import SwiftUI

/// What moving the Battle Report's cursor costs the main thread with the real page (sidebar, list, pane) on an off-screen window:
/// six masters of four workers, each master's 20-entry conversation of about 600 characters of Markdown held, pull requests on every
/// session. Every number is the process's retired instructions in millions (stable across core types and load) and this thread's CPU
/// milliseconds, medians over the runs.
///
/// Each scenario is measured twice: "at once" is the move plus the two layout turns that draw its first frame, and "total" runs the run loop
/// on for `settleWait` after it, so whatever a settling pane fills in later is counted, less the same wait with no move (the idle floor).
/// Moves go through the page's own key path (`DashboardStore.handle`, ⇧⌘J as `moveMaster`) so a pane that settles on a rest does so here.
/// Run: `QUESTMASTER_DASHBOARD_PANE_BENCHMARK=1 swift run -c release -Xswiftc -DDEBUG --package-path app Questmaster --run-logic-tests`
/// (`QUESTMASTER_DASHBOARD_PANE_RUNS` sets the runs, 20 by default; `QUESTMASTER_DASHBOARD_PANE_PRS=0` leaves out the pull requests).
/// Prints a table and asserts nothing.
@MainActor
enum DashboardPaneBenchmark {
    private static let environment = ProcessInfo.processInfo.environment
    private static let runs = environment["QUESTMASTER_DASHBOARD_PANE_RUNS"].flatMap(Int.init) ?? 20
    private static let withPullRequests = environment["QUESTMASTER_DASHBOARD_PANE_PRS"] != "0"
    private static let masterCount = 6
    private static let workersPerMaster = 4
    private static let warmups = 3
    /// Long enough for a rest-and-settle pane (120 ms) and the second step of a Log's fill to land.
    private static let settleWait: TimeInterval = 0.35
    /// A held key repeats about every 30 ms.
    private static let repeatGap: TimeInterval = 0.04

    @MainActor
    private final class Page {
        let store: DashboardStore
        let window: HeadlessWindow
        var conversations: [ConversationRequest] = []
        let masterIDs: [String]
        let workerIDs: [String: [String]]

        init() {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC")!
            let now = Date()
            let lorem = "Lorem ipsum dolor sit amet, consectetur adipiscing elit. Sed in purus vel risus tincidunt tincidunt. Nunc eu justo id ex ornare vehicula metus sem, sit amet vulputate ex laoreet id."
            var sessions: [TrackerSession] = []
            var masters: [String] = []
            var workers: [String: [String]] = [:]
            let classes = ["cleric", "druid", "paladin", "rogue", "bard", "sorcerer"]
            for index in 0..<DashboardPaneBenchmark.masterCount {
                let id = "qm-\(1000 + index)"
                masters.append(id)
                sessions.append(TrackerSession(
                    id: id, title: "Master \(index)", repoIdentity: "/p/example", repoName: "Example", displayColor: "green",
                    sessionClass: classes[index % classes.count], agent: "claude", role: "master", state: index.isMultiple(of: 2) ? "working" : "done",
                    pullRequestsRev: "r1", elapsedSince: now.addingTimeInterval(-5400), lastChatAt: now.addingTimeInterval(-600), narration: lorem,
                    lastMessage: TrackerMessage(text: lorem, at: now.addingTimeInterval(-600), isFinal: true),
                    conversationAt: now.addingTimeInterval(-600), healthScore: 0.6,
                    createdAt: now.addingTimeInterval(-200_000), model: "claude-opus-5-5", reasoningEffort: "high"
                ))
                workers[id] = (0..<DashboardPaneBenchmark.workersPerMaster).map { worker in
                    let workerID = "\(id)-w\(worker)"
                    sessions.append(TrackerSession(
                        id: workerID, title: "worker \(worker)", repoIdentity: "/p/example", repoName: "Example", displayColor: "green",
                        sessionClass: classes[index % classes.count], agent: "claude", role: "worker", state: "working", parentID: id,
                        elapsedSince: now.addingTimeInterval(-900), lastChatAt: now.addingTimeInterval(-60), narration: lorem,
                        healthScore: 0.7, createdAt: now.addingTimeInterval(-100_000), model: "claude-sonnet-5-5", reasoningEffort: "high"
                    ))
                    return workerID
                }
            }
            masterIDs = masters
            workerIDs = workers
            store = DashboardStore(calendar: calendar)
            let navigation = NavigationStore()
            let size = CGSize(width: 1962, height: 1100)
            let root = DashboardRootView(
                navigation: navigation, store: store, onJump: { _ in }, onOpenPullRequest: { _ in }, onFocusPage: {}, page: .alwaysShowing
            )
            window = HeadlessWindow(size: size, scale: 2)
            let hosting = NSHostingView(rootView: root)
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.sizingOptions = []
            let container = NSView(frame: hosting.frame)
            container.addSubview(hosting)
            window.contentView = container
            window.show()
            store.onConversationRequest = { [unowned self] in conversations.append($0) }
            let requests = store.sync(repos: [TrackerRepo(id: "r", name: "Example", sessions: sessions)], isVisible: true, attachedSessionID: masters[0])
            if DashboardPaneBenchmark.withPullRequests {
                for request in requests.pullRequests {
                    let rows = pullRequests(for: request.sessionID)
                    _ = store.apply(rows, for: request)
                }
            }
            store.flushPendingRebuild()
            for _ in 0..<10 { DashboardPaneBenchmark.settle(window) }
        }

        private func pullRequests(for master: String) -> [PullRequestRow] {
            let owners = [master] + (workerIDs[master] ?? [])
            return owners.enumerated().map { offset, owner in
                let number = Int(master.dropFirst(3))! * 100 + offset
                let object: [String: Any] = [
                    "key": "github.com/owner/repo#\(number)", "host": "github.com", "owner": "owner", "repo": "repo", "number": number,
                    "watchers": [["session_id": owner, "added_at": "2026-12-01T10:00:00Z"]],
                    "status": [
                        "state": "open", "draft": false, "additions": 120, "deletions": 40, "stale": false,
                        "title": "Support independent editing of long titles in the list", "updated_at": "2026-12-01T00:00:00Z",
                        "review": "approved", "ci": "success",
                    ] as [String: Any],
                ]
                return try! JSONDecoder().decode(PullRequestRow.self, from: JSONSerialization.data(withJSONObject: object))
            }
        }

        /// A conversation of 20 entries, the user's short and the agent's long, with Markdown.
        func conversation(for session: String) -> ConversationPayload {
            let body = "Done. I changed `internal/session/lifecycle.go` so a **closed** session is never reported as deleted, and added a table test for the three cases.\n\n- the `Close` path keeps the manifest\n- `Delete` removes it only after the pane is gone\n- `Prune` skips anything with a live tmux session\n\n```\ngo test ./internal/session/...\nok  \tquestmaster/internal/session\t0.412s\n```\n\nNothing else moved; the contract fixtures are unchanged. Next I will look at how the daemon audits the inventory, since the same ordering applies there and a stale manifest could otherwise survive a restart."
            let now = Date()
            let entries = (0..<20).map { index -> ConversationEntry in
                let at = now.addingTimeInterval(-Double(20 - index) * 120)
                return index.isMultiple(of: 2)
                    ? ConversationEntry(role: .user, text: "Please check the lifecycle ordering for step \(index) and report back.", at: at, takenAt: at)
                    : ConversationEntry(role: .agent, text: body, at: at)
            }
            return ConversationPayload(sessionID: session, entries: entries)
        }

        /// Answers every conversation read the store asked for.
        func deliverConversations() {
            while !conversations.isEmpty {
                let request = conversations.removeFirst()
                store.receive(conversation(for: request.sessionID), for: request)
            }
        }

        /// Visits every session so each master's conversation is held, then returns to the first master.
        func prime() {
            for id in masterIDs {
                store.navigator.select(id)
                DashboardPaneBenchmark.pump(window, 0.3)
                deliverConversations()
                DashboardPaneBenchmark.pump(window, 0.3)
            }
            store.navigator.select(masterIDs[0])
            DashboardPaneBenchmark.pump(window, 0.3)
        }
    }

    static func run() {
        let page = Page()
        page.prime()
        print("DASHBOARD_PANE runs=\(runs) masters=\(masterCount) workers/master=\(workersPerMaster) prs=\(withPullRequests ? "on" : "off") conversation=20 entries; instructions in millions (median), main-thread cpu ms")

        let down = Keymap.KeyPress(keyCode: 0, character: "j", modifiers: [])
        let floor = measureFloor(page)

        // Another master: the cursor on a master goes to the next master (⇧⌘J).
        scenario("A key move to another master", page: page, floor: floor, prepare: { _ in }, move: { page in page.store.navigator.moveMaster(.down) })
        // The jump equivalent: a click, the Attention row, the page opening. Not a rest-and-settle move.
        var jumpIndex = 0
        scenario("B jump (click) to another master", page: page, floor: floor, prepare: { _ in }, move: { page in
            jumpIndex += 1
            page.store.navigator.select(page.masterIDs[jumpIndex % page.masterIDs.count])
        })
        // Within a group: the cursor stands on a master's first worker and j goes to the next one.
        scenario("C key move within a group (worker to worker)", page: page, floor: floor, prepare: { page in
            page.store.navigator.select(page.workerIDs[page.masterIDs[1]]![0])
        }, move: { page in _ = page.store.handle(down) })

        // Ten held presses, 40 ms apart, as a held j delivers them.
        for (name, key) in [("D 10 held key moves (settling when it settles)", true), ("E 10 jumps in a row (no settling)", false)] {
            var samples: [(first: Cost, total: Cost)] = []
            for run in 0..<(runs + warmups) {
                page.store.navigator.select(page.masterIDs[0])
                pump(page.window, settleWait)
                page.deliverConversations()
                let start = Cost.now()
                var firstFrames = Cost.zero
                for step in 0..<10 {
                    let before = Cost.now()
                    if key {
                        page.store.navigator.moveMaster(.down)
                    } else {
                        page.store.navigator.select(page.masterIDs[(step + 1) % page.masterIDs.count])
                    }
                    settle(page.window)
                    firstFrames = firstFrames + (Cost.now() - before)
                    pump(page.window, repeatGap)
                }
                pump(page.window, settleWait)
                let total = Cost.now() - start
                page.deliverConversations()
                if run >= warmups {
                    samples.append((firstFrames, total))
                }
            }
            let held = 10 * repeatGap + settleWait
            let heldFloor = measureFloor(page, seconds: held)
            let totals = samples.map { $0.total - heldFloor }
            let firsts = samples.map(\.first)
            print(String(
                format: "%@  frames while held %6.1f Mi %7.1f ms | total %6.1f Mi %7.1f ms (idle floor %.1f Mi removed)",
                name.padding(toLength: 52, withPad: " ", startingAt: 0), median(firsts.map(\.instructions)), median(firsts.map(\.milliseconds)),
                median(totals.map(\.instructions)), median(totals.map(\.milliseconds)), heldFloor.instructions
            ))
        }
        page.window.contentView = nil
        settle(page.window)
        page.window.close()
    }

    private struct Cost {
        var instructions: Double
        var milliseconds: Double
        static let zero = Cost(instructions: 0, milliseconds: 0)

        @MainActor
        static func now() -> Cost {
            Cost(instructions: Double(retiredInstructions()) / 1_000_000, milliseconds: Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000)
        }

        static func - (lhs: Cost, rhs: Cost) -> Cost { Cost(instructions: lhs.instructions - rhs.instructions, milliseconds: lhs.milliseconds - rhs.milliseconds) }
        static func + (lhs: Cost, rhs: Cost) -> Cost { Cost(instructions: lhs.instructions + rhs.instructions, milliseconds: lhs.milliseconds + rhs.milliseconds) }
    }

    /// What the run loop costs for `seconds` with nothing moving: the page's clocks, animations and timers.
    private static func measureFloor(_ page: Page, seconds: TimeInterval = settleWait) -> Cost {
        var samples: [Cost] = []
        for run in 0..<(runs + warmups) {
            let start = Cost.now()
            pump(page.window, seconds)
            if run >= warmups {
                samples.append(Cost.now() - start)
            }
        }
        return Cost(instructions: median(samples.map(\.instructions)), milliseconds: median(samples.map(\.milliseconds)))
    }

    private static func scenario(_ name: String, page: Page, floor: Cost, prepare: (Page) -> Void, move: (Page) -> Void) {
        var atOnce: [Cost] = []
        var total: [Cost] = []
        for run in 0..<(runs + warmups) {
            prepare(page)
            pump(page.window, settleWait)
            page.deliverConversations()
            let start = Cost.now()
            move(page)
            settle(page.window)
            let first = Cost.now() - start
            pump(page.window, settleWait)
            let all = Cost.now() - start
            if run >= warmups {
                atOnce.append(first)
                total.append(all - floor)
            }
        }
        print(String(
            format: "%@  at once %6.1f Mi %7.1f ms | total %6.1f Mi %7.1f ms",
            name.padding(toLength: 52, withPad: " ", startingAt: 0), median(atOnce.map(\.instructions)), median(atOnce.map(\.milliseconds)),
            median(total.map(\.instructions)), median(total.map(\.milliseconds))
        ))
    }

    /// Layout, display and the turn that flushes SwiftUI's own updates, as the app's run loop would after an event.
    fileprivate static func settle(_ window: NSWindow) {
        for _ in 0..<2 {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
            RunLoop.current.run(until: Date().addingTimeInterval(0.004))
        }
    }

    /// The run loop for `seconds`, drawing as it goes (a settle timer fires and its fill is drawn inside it).
    fileprivate static func pump(_ window: NSWindow, _ seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
        }
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }

    private static func retiredInstructions() -> UInt64 {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return status == 0 ? info.ri_instructions : 0
    }
}
#endif
