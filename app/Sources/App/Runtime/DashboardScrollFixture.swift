#if DEBUG
import AppKit
import QuestmasterCore
import SwiftUI

/// Dev-only: hosts the Battle Report's sessions list off-screen over invented sessions, and moves its cursor about it, for the renders.
@MainActor
enum DashboardScrollFixture {
    static func page(groups groupCount: Int, workers workerCount: Int) -> DashboardPage {
        let now = Date()
        let lorem = "Lorem ipsum dolor sit amet, consectetur adipiscing elit. Sed in purus vel risus tincidunt tincidunt. Nunc eu justo id ex ornare vehicula metus sem, sit amet vulputate ex laoreet id. Praesent mollis porta mauris non congue."
        var seed: UInt64 = 12345
        func random(_ count: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(count))
        }
        func text() -> String { String(lorem.prefix(20 + random(lorem.count - 20))) }
        func session(_ id: String, _ title: String, role: String, parent: String = "", state: String) -> TrackerSession {
            TrackerSession(
                id: id, title: title, repoName: "Example", displayColor: "green", sessionClass: "cleric", agent: "claude", role: role,
                state: state, parentID: parent, elapsedSince: state == "working" ? now.addingTimeInterval(-5400) : nil,
                lastChatAt: now.addingTimeInterval(-9000), narration: lorem,
                lastMessage: role == "master" ? TrackerMessage(text: lorem, at: now.addingTimeInterval(-9000)) : nil,
                healthScore: 0.6, createdAt: now.addingTimeInterval(-200_000), mode: "", model: "claude-opus-5-5", reasoningEffort: "high"
            )
        }
        func line(_ id: String, _ worker: String, _ kind: WorkerChatLineKind, _ segments: [WorkerChatSegment]) -> WorkerChatLine {
            WorkerChatLine(id: id, time: "08:20", agent: "claude", segments: segments, workerID: worker, kind: kind, showsName: false)
        }
        func row(_ session: TrackerSession, _ kind: DashboardRowKind) -> DashboardRow {
            let feed = [
                line("\(session.id)-1", session.id, .uncut, [WorkerChatSegment("Received status ", .muted), WorkerChatSegment("[Working]", .working)]),
                line("\(session.id)-2", session.id, .speech, [WorkerChatSegment(text(), .normal)]),
                line("\(session.id)-3", session.id, .report, [WorkerChatSegment("Used item ", .muted), WorkerChatSegment(text(), .normal)]),
            ]
            return DashboardRow(
                session: session, kind: kind,
                lines: kind == .master ? [] : Array(feed.prefix(1 + random(3))),
                message: kind == .master ? text() + text() : "", runtime: [ModelDisplayName.name(for: session.model), session.reasoningEffort], pullRequests: [],
                groupColor: DashboardGroupColor(sessionColor: "green")
            )
        }
        var groups: [DashboardGroup] = []
        for index in 0..<groupCount {
            let master = session("qm-\(1000 + index)", "Master \(index)", role: "master", state: index.isMultiple(of: 2) ? "working" : "idle")
            let workers = (0..<workerCount).map {
                session("qm-\(1000 + index)-w\($0)", "worker \($0)", role: "worker", parent: master.id, state: "working")
            }
            let group = DashboardGroup(projectName: "Example", master: row(master, .master), workers: workers.map { row($0, .worker) })
            groups.append(group)
        }
        return DashboardPage(groups: groups)
    }

    /// The run loop in 5 ms slices until `condition` holds, for at most `timeout`: what the fixture waits for, not a fixed time. Returns whether it held.
    @discardableResult
    private static func pump(until condition: () -> Bool, timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        return condition()
    }

    /// Lets the list lay out, then waits until `condition` holds and the scroller has run everything it scheduled. The first turns always run: the
    /// scroller learns of a move on the next one, and is not yet unsettled before it.
    @discardableResult
    private static func settle(_ scroller: DashboardListScroller, until condition: () -> Bool = { true }) -> Bool {
        for _ in 0..<3 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        let held = pump(until: { condition() && scroller.isSettled }, timeout: 5)
        for _ in 0..<2 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        return held
    }

    /// Whether `ids`' rows are laid out in the list: the first row's top to the last row's bottom has a height.
    private static func laidOut(_ scroller: DashboardListScroller, _ ids: [String]) -> Bool {
        guard let first = ids.first, let last = ids.last, let span = scroller.span(from: first, to: last) else {
            return false
        }
        return span.bottom - span.top > 0
    }

    /// The page opens with the cursor on each of `rows` in turn (a restored selection far down the list, a worker, the last row), and the
    /// cursor's whole group must stand inside the viewport each time. Returns whether it did, and writes the last one's snapshot to `path`.
    static func reopen(groups: Int, workers: Int, rows rowIndexes: [Int], snapshotTo path: String? = nil) throws -> [Bool] {
        try shownAfter(groups: groups, workers: workers, moves: rowIndexes.map { index in { navigator, ids in navigator.open(attachedSessionID: ids[index]) } }, snapshotTo: path)
    }

    /// Each of `moves` moves the navigator's cursor (a click on an Attention row, a programmatic select) in a list of `groups` groups, and the
    /// cursor's whole group must stand inside the viewport after each. Returns whether it did, and writes the last one's snapshot to `path`.
    private static func shownAfter(groups: Int, workers: Int, moves: [(DashboardNavigator, [String]) -> Void], snapshotTo path: String? = nil) throws -> [Bool] {
        let page = page(groups: groups, workers: workers)
        let navigator = DashboardNavigator()
        navigator.update(rows: page.navRows, attachedSessionID: nil)
        navigator.update(sidebar: page.entries.filter { $0.row.kind == .master }.map { .attention($0.id) })
        // A scroller that settles at once and reads a clock that stands still, so nothing here waits out a delay or a grace time.
        let now = Date()
        let scroller = DashboardListScroller(settleDelay: 0.001, clock: { now })
        let size = CGSize(width: 1000, height: 800)
        let list = DashboardListView(
            page: page, navigator: navigator, areaFocused: true, modalDrawn: false,
            listWidth: size.width, onClick: { _, _ in }, injectedScroller: scroller
        )
        let hosting = NSHostingView(rootView: list.frame(width: size.width, height: size.height))
        let window = HeadlessWindow(size: size)
        hosting.frame = NSRect(origin: .zero, size: size)
        window.contentView = hosting
        window.show()
        defer { window.close() }
        let ids = page.rowIDs
        pump(until: { laidOut(scroller, ids) })
        var shown: [Bool] = []
        func groupShown() -> Bool {
            guard case .revealGroup(let first, let last)? = navigator.revealIntent(), let span = scroller.span(from: first, to: last) else {
                return false
            }
            return span.top >= 0 && span.bottom <= span.viewport
        }
        for move in moves {
            move(navigator, ids)
            settle(scroller, until: groupShown)
            shown.append(groupShown())
        }
        if let path, let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        return shown
    }
}
#endif
