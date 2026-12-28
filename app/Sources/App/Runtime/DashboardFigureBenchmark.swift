#if DEBUG
import AppKit
import Darwin
import Foundation
import Observation
import QuestmasterCore
import SwiftUI

/// What the Battle Report's figure costs: a selection change (cold, the first visit to each class, and warm, a class whose frames
/// are cached), one idle minute with the page shown and hidden, and one minute with the selected session working (its tool, and so its pose,
/// changing every few seconds, the rows fed to the store as the tracker's pushes would be). The figure in the message field is hosted
/// alone in an off-screen window with the page's visibility injected, so each number is the process's retired instructions (millions) over
/// the step.
/// Run: `QUESTMASTER_DASHBOARD_FIGURE_BENCHMARK=1 swift run -c release -Xswiftc -DDEBUG --package-path app Questmaster --run-benchmarks`
/// (`QUESTMASTER_DASHBOARD_FIGURE_SECONDS` sets the span, 60 by default). Prints a table and asserts nothing.
@MainActor
enum DashboardFigureBenchmark {
    @Observable
    final class Selection {
        var sessionID: String
        init(_ sessionID: String) { self.sessionID = sessionID }
    }

    private struct Host: View {
        let selection: Selection
        let store: DashboardStore
        let page: PageVisibility
        let binding: DashboardComposeBinding

        /// `QUESTMASTER_DASHBOARD_FIGURE_REKEY=1` keys the figure by session as the message field does, so a selection makes it again; without it
        /// the figure stays alive across selections, as the compose row's did before the field held it in its box.
        private static let rekeys = ProcessInfo.processInfo.environment["QUESTMASTER_DASHBOARD_FIGURE_REKEY"] == "1"

        var body: some View {
            let figure = DashboardFigure(
                store: store, sessionID: selection.sessionID,
                slot: DashboardFigureLibrary.slot(
                    for: TrackerAvatarLibrary.catalog.art(for: store.figureSessions.first { $0.id == selection.sessionID }), displayScale: 2
                )
            )
            Group {
                if Self.rekeys {
                    figure.id(selection.sessionID)
                } else {
                    figure
                }
            }
            .padding(DashboardLayout.paneInset)
            .environment(\.pageVisibility, page)
        }
    }

    private static func row(_ id: String, class classID: String, worker: Bool, state: String = "idle", tool: String? = nil) -> TrackerSession {
        var payload: [String: Any] = [
            "id": id, "title": id, "status": "active", "state": state, "agent": "claude", "elapsed_ms": 0, "worker_count": 0,
            "session_type": worker ? "worker" : "master", "class": classID,
        ]
        if worker { payload["parent_id"] = "qm-m-\(classID)" }
        if let tool { payload["cast"] = ["tool": tool, "started_at": "2026-01-01T00:00:00Z", "typical_ms": 0] }
        return try! JSONDecoder().decode(TrackerSession.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    static func run() {
        let seconds = ProcessInfo.processInfo.environment["QUESTMASTER_DASHBOARD_FIGURE_SECONDS"].flatMap(Double.init) ?? 60
        let classes = SessionClass.allCases.map(\.rawValue)
        func rows(working: String? = nil) -> [TrackerSession] {
            classes.flatMap { classID -> [TrackerSession] in
                let isWorking = classID == classes[0] && working != nil
                return [
                    row("qm-m-\(classID)", class: classID, worker: false, state: isWorking ? "working" : "idle", tool: isWorking ? working : nil),
                    row("qm-w-\(classID)", class: classID, worker: true),
                ]
            }
        }
        let store = DashboardStore()
        let page = PageVisibility(isShowing: true)
        func feed(working: String? = nil) {
            _ = store.sync(repos: [TrackerRepo(id: "bench", name: "bench", sessions: rows(working: working))], isVisible: page.isShowing)
        }
        let selection = Selection("qm-m-\(classes[0])")
        let compose = DashboardCompose()
        let binding = DashboardComposeBinding(
            compose: compose, focused: false, onKey: { _, _ in .type }, onSend: {}, onPause: { _ in }, onLeave: {}, onFocusChanged: { _ in false }
        )
        feed()
        let size = CGSize(width: DashboardLayout.paneWidth, height: 400)
        let window = HeadlessWindow(size: size, scale: 2)
        let hosting = NSHostingView(rootView: Host(selection: selection, store: store, page: page, binding: binding))
        hosting.frame = NSRect(origin: .zero, size: size)
        let container = NSView(frame: hosting.frame)
        container.addSubview(hosting)
        window.contentView = container
        window.show()
        for _ in 0..<10 { settle(window) }
        print("DASHBOARD_FIGURE idle span \(Int(seconds)) s; process instructions in millions, off-screen window")

        func change(to id: String) -> Double {
            cost {
                selection.sessionID = id
                settle(window)
                settle(window)
            }
        }
        // Each class's first visit decodes its idle frames; the second finds them in the shared cache.
        let cold = classes.dropFirst().map { change(to: "qm-m-\($0)") }
        let warm = classes.map { change(to: "qm-m-\($0)") }
        let worker = classes.map { change(to: "qm-w-\($0)") }
        let workerWarm = classes.map { change(to: "qm-w-\($0)") }
        report("selection change, master, cold (first visit)", cold)
        report("selection change, master, warm", warm)
        report("selection change, worker familiar, first visit (or cached)", worker)
        report("selection change, worker familiar, warm", workerWarm)

        selection.sessionID = "qm-m-\(classes[0])"
        for _ in 0..<10 { settle(window) }
        let shown = idle(window, seconds: seconds)
        page.setShowing(false)
        feed()
        for _ in 0..<5 { settle(window) }
        let hidden = idle(window, seconds: seconds)
        // The floor: the page shows a session with no art, so the span is the window, the field and this loop alone.
        page.setShowing(true)
        feed()
        selection.sessionID = "qm-none"
        for _ in 0..<5 { settle(window) }
        let floor = idle(window, seconds: seconds)
        // The selected master works: its tool changes every 3 s, so its pose does (the tracker's pushes arrive as these feeds).
        selection.sessionID = "qm-m-\(classes[0])"
        for _ in 0..<5 { settle(window) }
        // The tool's pose changes every push; each pose's frames decode on first use, so the first minute is the cold one and the second is warm.
        let tools = ["Read", "Edit", "Bash", "WebSearch"]
        func working() -> (cost: Double, pushes: Int) {
            var step = 0
            let total = cost {
                let end = Date().addingTimeInterval(seconds)
                var next = Date()
                while Date() < end {
                    if Date() >= next {
                        feed(working: tools[step % tools.count])
                        step += 1
                        next = Date().addingTimeInterval(3)
                    }
                    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
                }
            }
            return (total, step)
        }
        let busyCold = working()
        let busy = working()
        // The same pushes with a selection that has no art: the rows' own cost (the store's rebuild) and the harness.
        selection.sessionID = "qm-none"
        for _ in 0..<5 { settle(window) }
        let busyFloor = working()
        print(String(format: "idle %d s, no figure (floor): %.1f Mi", Int(seconds), floor))
        print(String(format: "idle %d s, page shown : %.1f Mi", Int(seconds), shown))
        print(String(format: "idle %d s, page hidden: %.1f Mi", Int(seconds), hidden))
        print(String(format: "working %d s, page shown, first minute (%d pose pushes, poses decode): %.1f Mi", Int(seconds), busyCold.pushes, busyCold.cost))
        print(String(format: "working %d s, page shown, frames cached (%d pose pushes): %.1f Mi", Int(seconds), busy.pushes, busy.cost))
        print(String(format: "working %d s, no figure (the same pushes, floor): %.1f Mi", Int(seconds), busyFloor.cost))
        window.contentView = nil
        settle(window)
        window.close()
    }

    /// The run loop for `seconds` in 50 ms turns, as the app's would run it: the animations, timers and display turns that come.
    private static func idle(_ window: NSWindow, seconds: Double) -> Double {
        cost {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            }
        }
    }

    private static func report(_ name: String, _ samples: [Double]) {
        let sorted = samples.sorted()
        let median = sorted[sorted.count / 2]
        print(String(format: "%@: median %.1f Mi, max %.1f Mi, n=%d", name, median, sorted.last ?? 0, sorted.count))
    }

    private static func settle(_ window: NSWindow) {
        for _ in 0..<2 {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
            RunLoop.current.run(until: Date().addingTimeInterval(0.004))
        }
    }

    private static func cost(_ body: () -> Void) -> Double {
        let start = retiredInstructions()
        body()
        return Double(retiredInstructions() - start) / 1_000_000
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
