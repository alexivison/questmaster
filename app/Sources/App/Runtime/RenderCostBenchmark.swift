#if DEBUG
import AppKit
import Darwin
import Foundation
import QuestmasterCore
import SwiftUI

/// What one event costs the main thread once the real views are on a window: the store's update, then SwiftUI's own pass
/// (bodies, layout, the display list) and the commit. `TrackerEventCostBenchmark` times the data steps with no window;
/// this times what it leaves out.
/// Run: `QUESTMASTER_RENDER_COST_BENCHMARK=1 swift run -c release -Xswiftc -DDEBUG --package-path app Questmaster --run-logic-tests`
/// (the self-tests are DEBUG-only, so an optimised run defines it; a plain release build refuses the flag).
/// The window is off-screen (`HeadlessWindow`). Times are this thread's CPU time, which a loaded machine still stretches
/// (an efficiency core takes about three times a performance core's), so each row also counts the instructions the
/// whole process retired, which it does not: compare builds by those. An off-screen window also looks its display up
/// each time a layer draws (`CGSGetDisplaySystemState`, about a fifth of a tracker row here), which a window on a
/// screen does not. Prints a table and asserts nothing; `testUpdatesDrawOnlyWhatChanged` asserts what an update draws.
@MainActor
enum RenderCostBenchmark {
    /// `QUESTMASTER_RENDER_COST_RUNS` raises the count, to hold one scenario under a profiler.
    static let runs = ProcessInfo.processInfo.environment["QUESTMASTER_RENDER_COST_RUNS"].flatMap(Int.init) ?? 40
    /// `QUESTMASTER_RENDER_COST_ONLY` keeps the scenarios whose name starts with it (`T1`, `W`).
    static let only = ProcessInfo.processInfo.environment["QUESTMASTER_RENDER_COST_ONLY"] ?? ""
    static let warmups = 5
    static let trackerSize = CGSize(width: 260, height: 1_390)
    /// The row the tracker scenarios change: a worker in the second master's group.
    private static let changedIndex = 7
    static let dockSize = CGSize(width: 520, height: 900)

    static func run() throws {
        // The app's main thread runs at the user-interactive class; a process started from a shell does not.
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
        print("RENDER_COST runs=\(runs) warmups=\(warmups) per event: main-thread cpu ms (median / p90) and process instructions in millions (median), off-screen window")
        try trackerPushes()
        workerLogAppends()
    }

    // MARK: tracker

    /// One working worker's row changes, as a hook event changes it, in a tracker of 30 live sessions.
    private static func trackerPushes() throws {
        let scenarios: [(String, (inout [String: Any], Int) -> Void)] = [
            ("T1 a worker's narration changes", { row, revision in row["narration"] = "Pinning the retry seed, pass \(revision)." }),
            ("T2 a worker's activity and last message change", { row, revision in
                row["latest_activity"] = "Bash: go test ./internal/pkg\(revision)"
                row["last_message"] = ["text": "Ran the suite, pass \(revision); two cases still fail on the retry path.", "at": "2026-12-05T10:00:00Z"] as [String: Any]
            }),
            ("T3 a worker flips between working and idle", { row, revision in
                row["state"] = revision.isMultiple(of: 2) ? "working" : "idle"
                row["last_kind"] = revision.isMultiple(of: 2) ? "PreToolUse" : "Stop"
            }),
            ("T4 a worker's tool call starts and ends", { row, revision in
                row["cast"] = revision.isMultiple(of: 2) ? (["tool": "Bash", "started_at": "2026-12-05T09:59:48.529Z", "typical_ms": 6000] as [String: Any]) : nil
            }),
            ("T5 only the observed time changes", { _, _ in }),
        ]
        for (name, change) in scenarios where name.hasPrefix(only) {
            let (store, window) = try showTracker(line(0, change))
            let updates = try (1...(runs + warmups)).map { try line($0, change) }
            report(name, window: window, events: updates.map { update in { store.apply(update) } })
            close(window)
        }
    }

    /// The fixture's tracker line with `change` made to one worker's row, and a new observed time.
    private static func line(_ revision: Int, _ change: (inout [String: Any], Int) -> Void) throws -> RuntimeUpdate {
        let base = TrackerEventFixture.line(sessionCount: TrackerEventFixture.activeSessionCount)
        guard var envelope = try JSONSerialization.jsonObject(with: base) as? [String: Any],
              var data = envelope["data"] as? [String: Any],
              var sessions = data["sessions"] as? [[String: Any]] else {
            throw RenderCostFailure("the fixture line has no sessions")
        }
        change(&sessions[changedIndex], revision)
        data["sessions"] = sessions
        data["observed_at"] = String(format: "2026-12-05T10:%02d:%02dZ", (revision / 60) % 60, revision % 60)
        envelope["data"] = data
        return try TrackerEventCostBenchmark.decode(JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys, .withoutEscapingSlashes]))
    }

    /// The real tracker on an off-screen window, holding `first`.
    private static func showTracker(_ first: RuntimeUpdate) -> (store: RuntimeStore, window: HeadlessWindow) {
        let store = RuntimeStore(sourceLabel: "render-cost", currentTerminalSessionID: TrackerEventFixture.attachedID)
        store.apply(first)
        let host = TrackerKeyboardHostingView(rootView: TrackerRootView(
            store: store,
            newSessionPresenter: NewSessionSheetPresenter(),
            destructiveConfirmationPresenter: DestructiveConfirmationPresenter()
        ))
        return (store, show(host, size: trackerSize))
    }

    // MARK: Worker Log

    /// One entry arrives in a Worker Log that already holds a full history, on the All tab.
    private static func workerLogAppends() {
        for (name, workers, history) in [("W1 one entry arrives, 10 workers, 150 lines held", 10, 150), ("W2 one entry arrives, 10 workers, 20 lines held", 10, 20)] where name.hasPrefix(only) {
            let feed = WorkerLogFeed(workers: workers)
            feed.deliver(history)
            let window = showWorkerLog(feed.store)
            report(name, window: window, events: (0..<(runs + warmups)).map { _ in { feed.deliver(1) } })
            close(window)
        }
    }

    /// A master's Worker Log store and the entries its workers send it.
    private final class WorkerLogFeed {
        let store = WorkerChatStore(calendar: Calendar(identifier: .gregorian))
        private let workers: Int
        private let sessions: [TrackerSession]
        private var request: WorkerFeedRequest?
        private var lastRequest: WorkerFeedRequest?
        private var clock = 0

        init(workers: Int) {
            self.workers = workers
            sessions = [TrackerSession(id: "m", title: "Master", repoName: "example-app", agent: "claude", role: "master")]
                + (1...workers).map { TrackerSession(id: "w\($0)", title: "Worker \($0)", repoName: "example-app", agent: ["claude", "codex", "pi"][$0 % 3], role: "worker", state: "working", parentID: "m") }
            request = store.sync(selectedSessionID: "m", sessions: sessions, isVisible: true)
        }

        /// The next `count` entries arrive in one pull.
        func deliver(_ count: Int) {
            if request == nil, let lastRequest {
                // No tracker change asks for a pull here, so the bench asks as a failed pull's retry does.
                store.fail(lastRequest)
                request = store.sync(selectedSessionID: "m", sessions: sessions, isVisible: true)
            }
            guard let current = request else { return }
            lastRequest = current
            request = store.receive(WorkerFeedPayload(entries: (0..<count).map { _ in entry() }), for: current)
        }

        private func entry() -> WorkerFeedEntry {
            clock += 1
            let worker = "w\(1 + clock % workers)"
            let stamp = String(format: "2026-12-05T10:%02d:%02dZ", (clock / 60) % 60, clock % 60)
            // Three in four lines are speech that wraps; the rest are tool calls.
            return clock.isMultiple(of: 4)
                ? WorkerFeedEntry(timestamp: stamp, workerID: worker, kind: "action", text: "Bash")
                : WorkerFeedEntry(timestamp: stamp, workerID: worker, kind: "say", text: "Entry \(clock): the retry path still drops the second attempt when the first one times out, so I am pinning the seed and reading the log again.")
        }
    }

    /// The real Worker Log on an off-screen window.
    private static func showWorkerLog(_ store: WorkerChatStore) -> HeadlessWindow {
        show(NSHostingView(rootView: WorkerChatDockView(store: store, areaFocused: true).background(AppPalette.panel.swiftUI)), size: dockSize)
    }

    // MARK: what an update draws

    /// An update draws what it changed and no more: one worker's change runs its master's plate alone, an update with
    /// the same rows runs none (the projection stops it before the plates), an arriving entry runs its own line alone,
    /// and a line leaving the feed's head runs none. A plate or a line that takes a value SwiftUI cannot compare, or
    /// blocks cut by their place in the feed, would run them all again, which is what this holds.
    static func testUpdatesDrawOnlyWhatChanged() throws {
        let narration: (inout [String: Any], Int) -> Void = { row, revision in row["narration"] = "Pinning the retry seed, pass \(revision)." }
        let (store, trackerWindow) = try showTracker(line(0, narration))
        defer { close(trackerWindow) }
        var before = RenderBodyCount.trackerPlates
        store.apply(try line(1, narration))
        settle(trackerWindow)
        try require(RenderBodyCount.trackerPlates - before == 1, "one worker's change should draw its master's plate alone, drew \(RenderBodyCount.trackerPlates - before) plates")
        before = RenderBodyCount.trackerPlates
        store.apply(try line(1) { row, _ in narration(&row, 1) })
        settle(trackerWindow)
        try require(RenderBodyCount.trackerPlates == before, "an update that changes no row should draw no plate, drew \(RenderBodyCount.trackerPlates - before)")

        let feed = WorkerLogFeed(workers: 10)
        feed.deliver(60)
        let logWindow = showWorkerLog(feed.store)
        defer { close(logWindow) }
        let shown = feed.store.lines.count
        before = RenderBodyCount.workerLogLines
        feed.deliver(1)
        settle(logWindow)
        try require(feed.store.lines.count == shown + 1, "the entry should add one line to the \(shown) shown, shows \(feed.store.lines.count)")
        try require(RenderBodyCount.workerLogLines - before == 1, "an arriving entry should draw its own line alone, drew \(RenderBodyCount.workerLogLines - before) lines")

        // The store drops lines from the head at its caps; the rows that stay keep their views. The feed here starts
        // between two cuts, as it does but for one head line in `blockLines`: a first block that loses the line it was
        // named for is built again, once in its life.
        let size = WorkerChatMetrics.blockLines
        guard let first = (0..<100).first(where: { !WorkerChatBlock.isCut("e\($0)", size: size) && !WorkerChatBlock.isCut("e\($0 + 1)", size: size) }) else {
            throw RenderCostFailure("no two neighbouring ids without a cut in the first 100")
        }
        let lines = (first..<(first + 120)).map { WorkerChatLine(id: "e\($0)", time: "10:00", agent: "claude", segments: [WorkerChatSegment("Line \($0)", .normal)]) }
        let rows = NSHostingView(rootView: WorkerChatRows(lines: lines))
        let rowsWindow = show(rows, size: dockSize)
        defer { close(rowsWindow) }
        before = RenderBodyCount.workerLogLines
        rows.rootView = WorkerChatRows(lines: Array(lines.dropFirst()))
        settle(rowsWindow)
        try require(RenderBodyCount.workerLogLines == before, "a line leaving the head should draw no other line, drew \(RenderBodyCount.workerLogLines - before)")
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        guard condition else { throw RenderCostFailure(message) }
    }

    // MARK: timing

    private static func show(_ view: NSView, size: CGSize) -> HeadlessWindow {
        let window = HeadlessWindow(size: size, scale: 2)
        view.frame = NSRect(origin: .zero, size: size)
        let container = NSView(frame: view.frame)
        container.addSubview(view)
        window.contentView = container
        window.show()
        // Appearance, the first layout and the art's loads settle before anything is timed.
        for _ in 0..<10 { settle(window) }
        return window
    }

    /// Takes the views off the window before it closes, so they disappear and let go of what they share (the duration
    /// clock, which a later self-test expects stopped).
    private static func close(_ window: HeadlessWindow) {
        window.contentView = nil
        settle(window)
        window.close()
    }

    /// Runs what the app's run loop would after an event: layout, display, and the turn that flushes SwiftUI's own updates.
    private static func settle(_ window: NSWindow) {
        for _ in 0..<2 {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
            RunLoop.current.run(until: Date().addingTimeInterval(0.004))
        }
    }

    /// This thread's CPU milliseconds and the process's retired instructions, in millions, over `body`.
    private static func cost(_ body: () -> Void) -> (milliseconds: Double, instructions: Double) {
        let startInstructions = retiredInstructions()
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        body()
        let nanoseconds = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start
        return (Double(nanoseconds) / 1_000_000, Double(retiredInstructions() - startInstructions) / 1_000_000)
    }

    private static func retiredInstructions() -> UInt64 {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return status == 0 ? info.ri_instructions : 0
    }

    /// Each event is timed with the settle after it; a settle with no event before it is the floor (timers, animations).
    private static func report(_ name: String, window: NSWindow, events: [() -> Void]) {
        var costs: [(milliseconds: Double, instructions: Double)] = []
        var floors: [(milliseconds: Double, instructions: Double)] = []
        for (index, event) in events.enumerated() {
            let eventCost = cost {
                event()
                settle(window)
            }
            let floor = cost { settle(window) }
            if index >= warmups {
                costs.append(eventCost)
                floors.append(floor)
            }
        }
        let label = name.padding(toLength: 50, withPad: " ", startingAt: 0)
        print(String(
            format: "RENDER %@ event %6.2f / %6.2f ms %6.1f Mi   idle floor %5.2f / %5.2f ms %5.1f Mi", label,
            quantile(costs.map(\.milliseconds), 0.5), quantile(costs.map(\.milliseconds), 0.9), quantile(costs.map(\.instructions), 0.5),
            quantile(floors.map(\.milliseconds), 0.5), quantile(floors.map(\.milliseconds), 0.9), quantile(floors.map(\.instructions), 0.5)
        ))
    }

    private static func quantile(_ values: [Double], _ q: Double) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * q))]
    }
}

/// How many tracker plate and Worker Log line bodies have run, for `RenderCostBenchmark.testUpdatesDrawOnlyWhatChanged`.
@MainActor
enum RenderBodyCount {
    static var trackerPlates = 0
    static var workerLogLines = 0
}

private struct RenderCostFailure: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}
#endif
