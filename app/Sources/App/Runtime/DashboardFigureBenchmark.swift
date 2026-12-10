#if DEBUG
import AppKit
import Darwin
import Foundation
import Observation
import QuestmasterCore
import SwiftUI

/// What the Battle Report's figure costs: a selection change (cold, the first visit to each class, and warm, a class whose frames
/// are cached), and one idle minute with the page shown and hidden. The row beside the message field is hosted alone in an off-screen
/// window with the page's visibility injected, so each number is the process's retired instructions (millions) over the step.
/// Run: `QUESTMASTER_DASHBOARD_FIGURE_BENCHMARK=1 swift run -c release -Xswiftc -DDEBUG --package-path app Questmaster --run-logic-tests`
/// (`QUESTMASTER_DASHBOARD_FIGURE_SECONDS` sets the idle span, 60 by default). Prints a table and asserts nothing.
@MainActor
enum DashboardFigureBenchmark {
    @Observable
    final class Selection {
        var portrait: SessionPortrait?
        init(_ portrait: SessionPortrait?) { self.portrait = portrait }
    }

    private struct Host: View {
        let selection: Selection
        let page: PageVisibility
        let binding: DashboardComposeBinding

        var body: some View {
            DashboardComposeRow(portrait: selection.portrait, sessionID: "qm-bench", chatShowsOutcome: true, binding: binding)
                .padding(DashboardLayout.paneInset)
                .environment(\.pageVisibility, page)
        }
    }

    static func run() {
        let seconds = ProcessInfo.processInfo.environment["QUESTMASTER_DASHBOARD_FIGURE_SECONDS"].flatMap(Double.init) ?? 60
        let classes = SessionClass.allCases
        let selection = Selection(.master(classes[0]))
        let page = PageVisibility(isShowing: true)
        let compose = DashboardCompose()
        let binding = DashboardComposeBinding(
            compose: compose, focused: false, onKey: { _ in .type }, onSend: {}, onLeave: {}, onFocusChanged: { _ in false }
        )
        let size = CGSize(width: DashboardLayout.paneWidth, height: 400)
        let window = HeadlessWindow(size: size, scale: 2)
        let hosting = NSHostingView(rootView: Host(selection: selection, page: page, binding: binding))
        hosting.frame = NSRect(origin: .zero, size: size)
        let container = NSView(frame: hosting.frame)
        container.addSubview(hosting)
        window.contentView = container
        window.show()
        for _ in 0..<10 { settle(window) }
        print("DASHBOARD_FIGURE idle span \(Int(seconds)) s; process instructions in millions, off-screen window")

        func change(to portrait: SessionPortrait) -> Double {
            cost {
                selection.portrait = portrait
                settle(window)
                settle(window)
            }
        }
        // Each class's first visit decodes its idle frames; the second finds them in the shared cache.
        let cold = classes.dropFirst().map { change(to: .master($0)) }
        let warm = classes.map { change(to: .master($0)) }
        let worker = classes.map { change(to: .familiar($0)) }
        let workerWarm = classes.map { change(to: .familiar($0)) }
        report("selection change, master, cold (first visit)", cold)
        report("selection change, master, warm", warm)
        report("selection change, worker familiar, first visit (or cached)", worker)
        report("selection change, worker familiar, warm", workerWarm)

        selection.portrait = .master(classes[0])
        for _ in 0..<10 { settle(window) }
        let shown = idle(window, seconds: seconds)
        page.setShowing(false)
        for _ in 0..<5 { settle(window) }
        let hidden = idle(window, seconds: seconds)
        // The floor: the page shows a session with no art, so the span is the window, the field and this loop alone.
        page.setShowing(true)
        selection.portrait = nil
        for _ in 0..<5 { settle(window) }
        let floor = idle(window, seconds: seconds)
        print(String(format: "idle %d s, no figure (floor): %.1f Mi", Int(seconds), floor))
        print(String(format: "idle %d s, page shown : %.1f Mi", Int(seconds), shown))
        print(String(format: "idle %d s, page hidden: %.1f Mi", Int(seconds), hidden))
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
