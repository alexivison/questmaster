#if DEBUG
import AppKit
import QuestmasterCore
import SwiftUI

/// Dev-only: renders a master's round portrait while it works, at the Battle Report's two sizes (the list row's 50 and the pane plate's 70),
/// as Core Animation shows it at several moments of the spinner's turn. `RING_ONLY=portrait --render-ring-preview <dir>`; writes
/// `portrait-ring-<scale>x-<n>.png` for the moments and one sheet, `portrait-ring-sheet.png`.
@MainActor
enum PortraitRingPreview {
    private static let moments = 4
    private static let cell = CGSize(width: 200, height: 100)
    private static let classes = ["paladin", "wizard", "druid"]

    static func run(to dir: String) {
        for scale: CGFloat in [2, 4] {
            let frames = capture(scale: scale)
            for (index, frame) in frames.enumerated() {
                RingPreview.write(frame, to: "\(dir)/portrait-ring-\(Int(scale))x-\(index).png")
            }
        }
    }

    private static func session(_ sessionClass: String, state: String) -> TrackerSession {
        TrackerSession(id: "qm-1", title: "Review PRs", repoName: "example-app", displayColor: "indigo", sessionClass: sessionClass, agent: "claude", role: "master", state: state)
    }

    private static func portraits(state: String) -> some View {
        VStack(spacing: 0) {
            ForEach([AppPalette.panel, AppPalette.window], id: \.self) { background in
                ForEach(classes, id: \.self) { name in
                    let row = session(name, state: state)
                    HStack(spacing: Space.group) {
                        ForEach([50, 70] as [CGFloat], id: \.self) { diameter in
                            TrackerPortraitOnly(
                                portrait: SessionPortrait(session: row), agent: row.agent, status: TrackerRenderer.status(for: row),
                                isMaster: true, barColor: AppPalette.textMeta, diameter: diameter
                            )
                            .frame(width: diameter, height: diameter)
                        }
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
