#if DEBUG
import AppKit
import QuestmasterCore
import SwiftUI

/// Dev-only: renders a master's round portrait at the Battle Report's two sizes (the list row's 50 and the pane plate's 70) beside a worker's
/// at its list size (40), all in the same state at the same moment, as Core Animation shows them at several moments of the spinner's turn.
/// `RING_ONLY=portrait [RING_STATE=working] --render-ring-preview <dir>`; writes `portrait-ring-<scale>x-<n>.png` for 1x and 2x.
@MainActor
enum PortraitRingPreview {
    private static let moments = 4
    private static let cell = CGSize(width: 260, height: 100)
    private static let classes = ["paladin", "wizard", "druid"]
    private static let worker = DashboardLayout.workerPortraitDiameter

    static func run(to dir: String) {
        for scale: CGFloat in [1, 2] {
            let frames = capture(scale: scale)
            for (index, frame) in frames.enumerated() {
                RingPreview.write(frame, to: "\(dir)/portrait-ring-\(Int(scale))x-\(index).png")
            }
        }
    }

    private static func session(_ sessionClass: String, state: String) -> TrackerSession {
        TrackerSession(id: "qm-1", title: "Review PRs", repoName: "example-app", displayColor: "indigo", sessionClass: sessionClass, agent: "claude", role: "master", state: state)
    }

    private static func workerSession(_ sessionClass: String, state: String) -> TrackerSession {
        TrackerSession(id: "qm-2", title: "Fix the ring", repoName: "example-app", displayColor: "indigo", sessionClass: sessionClass, agent: "claude", role: "worker", state: state, parentID: "qm-1")
    }

    private static func portraits(state: String) -> some View {
        VStack(spacing: 0) {
            ForEach([AppPalette.panel, AppPalette.window], id: \.self) { background in
                ForEach(classes, id: \.self) { name in
                    let row = session(name, state: state)
                    let helper = workerSession(name, state: state)
                    HStack(spacing: Space.group) {
                        ForEach([50, 70] as [CGFloat], id: \.self) { diameter in
                            TrackerPortraitOnly(
                                portrait: SessionPortrait(session: row), agent: row.agent, status: TrackerRenderer.status(for: row),
                                isMaster: true, barColor: AppPalette.textMeta, diameter: diameter
                            )
                            .frame(width: diameter, height: diameter)
                        }
                        TrackerPortraitOnly(
                            portrait: SessionPortrait(session: helper), agent: helper.agent, status: TrackerRenderer.status(for: helper),
                            isMaster: false, barColor: AppPalette.textMeta, diameter: worker
                        )
                        .frame(width: worker, height: worker)
                    }
                    .frame(width: cell.width, height: cell.height)
                    .background(background.swiftUI)
                }
            }
        }
    }

    private static func capture(scale: CGFloat) -> [CGImage] {
        let size = CGSize(width: cell.width, height: cell.height * CGFloat(classes.count * 2))
        let hosting = NSHostingView(rootView: portraits(state: ProcessInfo.processInfo.environment["RING_STATE"] ?? "working").frame(width: size.width, height: size.height))
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = HeadlessWindow(size: size, scale: scale)
        window.contentView = hosting
        window.show()
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))
        var frames: [CGImage] = []
        for _ in 0..<moments {
            if let layer = hosting.layer,
               let context = CGContext(
                data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
               ) {
                context.scaleBy(x: scale, y: scale)
                context.translateBy(x: 0, y: size.height)
                context.scaleBy(x: 1, y: -1)
                (layer.presentation() ?? layer).render(in: context)
                if let image = context.makeImage() { frames.append(image) }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(WorkingSpinner.period / Double(moments)))
        }
        window.orderOut(nil)
        return frames
    }
}
#endif
