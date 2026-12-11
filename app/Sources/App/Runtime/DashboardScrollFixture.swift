#if DEBUG
import AppKit
import QuestmasterCore
import SwiftUI

/// Dev-only: hosts the Battle Report's sessions list off-screen over invented sessions, and scrolls it through its height and back, then
/// moves its cursor to rows across it (which scrolls to each). `testDashboardListScrollsWithoutDrawingRowsAgain` reads what it saw.
@MainActor
enum DashboardScrollFixture {
    struct Outcome {
        var rowCount = 0
        /// Row bodies run once the list first laid out, after the scrolling, and after the cursor moves as well.
        var bodiesAfterLayout = 0
        var bodiesAfterScrolling = 0
        var bodiesAfterCursorMoves = 0
        var cursorMoves = 0
        var groupSize = 0
        /// The scroll content's height at each step: a list that estimates the rows it has not drawn changes it as it learns them.
        var documentHeights: Set<Int> = []
        var slowestStep: TimeInterval = 0
        var scrolledTo: CGFloat = 0
        var viewportHeight: CGFloat = 0
    }

    static func page(groups groupCount: Int, workers workerCount: Int, lastGroupWorkers: Int? = nil) -> DashboardPage {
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
                message: kind == .master ? text() + text() : "", runtime: [session.model, session.reasoningEffort], pullRequests: [],
                groupColor: DashboardGroupColor(sessionColor: "green")
            )
        }
        var groups: [DashboardGroup] = []
        for index in 0..<groupCount {
            let master = session("qm-\(1000 + index)", "Master \(index)", role: "master", state: index.isMultiple(of: 2) ? "working" : "idle")
            let workers = (0..<(index == groupCount - 1 ? lastGroupWorkers ?? workerCount : workerCount)).map {
                session("qm-\(1000 + index)-w\($0)", "worker \($0)", role: "worker", parent: master.id, state: "working")
            }
            let group = DashboardGroup(projectName: "Example", master: row(master, .master), workers: workers.map { row($0, .worker) })
            groups.append(group)
        }
        return DashboardPage(groups: groups)
    }

    /// What a growing last group did to the list.
    struct GrowthOutcome {
        /// The cursor group's whole span stood inside the viewport before it grew, and after.
        var shownBefore = false
        var shownAfter = false
        /// The scroll offset before the growth and after it.
        var originBefore: CGFloat = 0
        var originAfter: CGFloat = 0
        /// How much taller the group became.
        var grewBy: CGFloat = 0
    }

    /// The cursor is on the last row of a list of `groups` groups (the list scrolls to its group, at the bottom), and the last group gains
    /// `added` workers, as a worker spawning does. With `scrolledAway`, the user has first scrolled the list up by 300 (a scroll the list did not
    /// make) and then waited out the grace time, so the group stands partly out of view when it grows and must be left where it is.
    static func growLastGroup(groups: Int, workers: Int, added: Int, scrolledAway: Bool = false) throws -> GrowthOutcome {
        let start = page(groups: groups, workers: workers)
        let grown = page(groups: groups, workers: workers, lastGroupWorkers: workers + added)
        let navigator = DashboardNavigator()
        navigator.update(rows: start.navRows, attachedSessionID: nil)
        let clock = FixtureClock()
        let scroller = fixtureScroller(clock)
        let box = PageBox(start)
        let size = CGSize(width: 1000, height: 800)
        let hosting = NSHostingView(rootView: FilterHost(box: box, navigator: navigator, scroller: scroller, width: size.width).frame(width: size.width, height: size.height))
        let window = HeadlessWindow(size: size)
        hosting.frame = NSRect(origin: .zero, size: size)
        window.contentView = hosting
        window.show()
        defer { window.close() }
        pump(until: { laidOut(scroller, start.rowIDs) })
        navigator.open(attachedSessionID: start.rowIDs.last)
        guard case .revealGroup(let first, let last)? = navigator.revealIntent() else {
            throw NSError(domain: "DashboardScrollFixture", code: 4, userInfo: [NSLocalizedDescriptionKey: "opening on the last row should reveal its group"])
        }
        settle(scroller, until: { scroller.span(from: first, to: last).map { $0.top >= 0 && $0.bottom <= $0.viewport } == true })
        guard let scroll = scrollView(in: hosting) else {
            throw NSError(domain: "DashboardScrollFixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "the list has no scroll view"])
        }
        func shown() -> (Bool, CGFloat)? {
            guard case .revealGroup(let first, let last)? = navigator.revealIntent(), let span = scroller.span(from: first, to: last) else {
                return nil
            }
            return (span.top >= 0 && span.bottom <= span.viewport, span.bottom - span.top)
        }
        if scrolledAway {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, scroll.contentView.bounds.origin.y - 300)))
            scroll.reflectScrolledClipView(scroll.contentView)
            clock.now.addTimeInterval(DashboardScrollActivity.grace + 0.3)
            settle(scroller)
        }
        guard let before = shown() else {
            throw NSError(domain: "DashboardScrollFixture", code: 2, userInfo: [NSLocalizedDescriptionKey: "the cursor's group is not laid out"])
        }
        var outcome = GrowthOutcome(shownBefore: before.0, originBefore: scroll.contentView.bounds.origin.y)
        box.page = grown
        navigator.update(rows: grown.navRows, attachedSessionID: nil)
        settle(scroller, until: { (shown()?.1 ?? 0) > before.1 })
        guard let after = shown() else {
            throw NSError(domain: "DashboardScrollFixture", code: 3, userInfo: [NSLocalizedDescriptionKey: "the grown group is not laid out"])
        }
        outcome.shownAfter = after.0
        outcome.originAfter = scroll.contentView.bounds.origin.y
        outcome.grewBy = after.1 - before.1
        return outcome
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView {
            return scroll
        }
        return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }

    /// How many times a row's or a quiet line's body has run.
    @MainActor private static var bodies: Int { DashboardRowView.bodyEvaluations + DashboardQuietLineView.bodyEvaluations }

    private static func pump(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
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

    /// A scroller that settles at once and reads a clock the fixture moves, so nothing here waits out a delay or a grace time.
    private final class FixtureClock {
        var now = Date()
    }

    private static func fixtureScroller(_ clock: FixtureClock = FixtureClock()) -> DashboardListScroller {
        DashboardListScroller(settleDelay: 0.001, clock: { clock.now })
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

    static func run(groups: Int, workers: Int, step: CGFloat = 400) throws -> Outcome {
        let page = page(groups: groups, workers: workers)
        let first = DashboardScrollFixture.bodies
        let navigator = DashboardNavigator()
        navigator.update(rows: page.navRows, attachedSessionID: nil)
        let size = CGSize(width: 1000, height: 800)
        let list = DashboardListView(
            page: page, navigator: navigator, areaFocused: true, modalDrawn: false,
            listWidth: size.width, onClick: { _, _ in }
        )
        let hosting = NSHostingView(rootView: list.frame(width: size.width, height: size.height))
        let window = HeadlessWindow(size: size)
        hosting.frame = NSRect(origin: .zero, size: size)
        window.contentView = hosting
        window.show()
        defer { window.close() }
        pump(0.05)
        guard let scroll = scrollView(in: hosting), let document = scroll.documentView else {
            throw NSError(domain: "DashboardScrollFixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "the list has no scroll view"])
        }
        var outcome = Outcome(rowCount: page.items.count, viewportHeight: scroll.contentView.bounds.height)
        outcome.bodiesAfterLayout = DashboardScrollFixture.bodies - first
        func settle(_ move: () -> Void) {
            let started = Date()
            move()
            hosting.layoutSubtreeIfNeeded()
            pump(0.005)
            outcome.slowestStep = max(outcome.slowestStep, Date().timeIntervalSince(started))
            outcome.documentHeights.insert(Int(document.frame.height.rounded()))
        }
        let bottom = max(0, document.frame.height - scroll.contentView.bounds.height)
        outcome.scrolledTo = bottom
        let offsets = Array(stride(from: CGFloat(0), through: bottom, by: step)) + Array(stride(from: bottom, through: 0, by: -step))
        for offset in offsets {
            settle {
                scroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }
        outcome.bodiesAfterScrolling = DashboardScrollFixture.bodies - first
        // The cursor to rows across the list: each move scrolls to its row.
        let ids = page.rowIDs
        outcome.cursorMoves = 24
        outcome.groupSize = page.items.count / groups
        for index in 0..<outcome.cursorMoves {
            settle { navigator.open(attachedSessionID: ids[(index * 37) % ids.count]) }
        }
        outcome.bodiesAfterCursorMoves = DashboardScrollFixture.bodies - first
        return outcome
    }

    /// The page opens with the cursor on each of `rows` in turn (a restored selection far down the list, a worker, the last row), and the
    /// cursor's whole group must stand inside the viewport each time. Returns whether it did, and writes the last one's snapshot to `path`.
    static func reopen(groups: Int, workers: Int, rows rowIndexes: [Int], snapshotTo path: String? = nil) throws -> [Bool] {
        try shownAfter(groups: groups, workers: workers, moves: rowIndexes.map { index in { navigator, ids in navigator.open(attachedSessionID: ids[index]) } }, snapshotTo: path)
    }

    /// Each of `moves` moves the navigator's cursor (a click on an Attention row, a programmatic select) in a list of `groups` groups, and the
    /// cursor's whole group must stand inside the viewport after each. Returns whether it did, and writes the last one's snapshot to `path`.
    static func shownAfter(groups: Int, workers: Int, moves: [(DashboardNavigator, [String]) -> Void], snapshotTo path: String? = nil) throws -> [Bool] {
        let page = page(groups: groups, workers: workers)
        let navigator = DashboardNavigator()
        navigator.update(rows: page.navRows, attachedSessionID: nil)
        navigator.update(sidebar: page.entries.filter { $0.row.kind == .master }.map { .attention($0.id) })
        let scroller = fixtureScroller()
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

    /// Hosts a list whose page the fixture swaps, as the project filter does.
    @MainActor
    private final class PageBox: ObservableObject {
        @Published var page: DashboardPage
        init(_ page: DashboardPage) { self.page = page }
    }

    private struct FilterHost: View {
        @ObservedObject var box: PageBox
        let navigator: DashboardNavigator
        let scroller: DashboardListScroller
        let width: CGFloat

        var body: some View {
            DashboardListView(
                page: box.page, navigator: navigator, areaFocused: true, modalDrawn: false,
                listWidth: width, onClick: { _, _ in }, injectedScroller: scroller
            )
        }
    }

    /// The page opens on `row` of a list of `groups` groups, then a project filter drops the first `dropped` groups (the page is rebuilt, then the
    /// cursor's group is revealed, as `DashboardStore.toggleProjectFilter` does). The cursor stays on its row, and its whole group must stand
    /// inside the viewport. Returns whether it did.
    static func shownAfterFilter(groups: Int, workers: Int, row: Int, dropped: Int) throws -> Bool {
        let full = page(groups: groups, workers: workers)
        let filtered = DashboardPage(groups: Array(full.groups.dropFirst(dropped)))
        let navigator = DashboardNavigator()
        navigator.update(rows: full.navRows, attachedSessionID: nil)
        let scroller = fixtureScroller()
        let box = PageBox(full)
        let size = CGSize(width: 1000, height: 800)
        let hosting = NSHostingView(rootView: FilterHost(box: box, navigator: navigator, scroller: scroller, width: size.width).frame(width: size.width, height: size.height))
        let window = HeadlessWindow(size: size)
        hosting.frame = NSRect(origin: .zero, size: size)
        window.contentView = hosting
        window.show()
        defer { window.close() }
        pump(until: { laidOut(scroller, full.rowIDs) })
        navigator.open(attachedSessionID: full.rowIDs[row])
        settle(scroller)
        box.page = filtered
        navigator.update(rows: filtered.navRows, attachedSessionID: nil)
        navigator.revealCursorGroup()
        func groupShown() -> Bool {
            guard case .revealGroup(let first, let last)? = navigator.revealIntent(), let span = scroller.span(from: first, to: last) else {
                return false
            }
            return span.top >= 0 && span.bottom <= span.viewport
        }
        settle(scroller, until: groupShown)
        guard case .revealGroup(let first, let last)? = navigator.revealIntent(), let span = scroller.span(from: first, to: last) else {
            return false
        }
        return span.top >= 0 && span.bottom <= span.viewport
    }
}
#endif
