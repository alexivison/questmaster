import AppKit
import QuestmasterCore
import SwiftUI

enum DashboardTerminalMetrics {
    /// The frame's line to the terminal inside it.
    static let frameInset = Space.item
}

/// The Battle Report's terminal column: a hairline frame around the terminal, with no header. Plainer than a dock on purpose.
struct DashboardTerminalColumn: View {
    let terminal: NSView
    let hasKeys: Bool
    let width: CGFloat

    var body: some View {
        DashboardTerminalSurface(terminal: terminal)
            .padding(DashboardTerminalMetrics.frameInset)
            .overlay {
                RoundedRectangle(cornerRadius: DashboardLayout.groupRadius)
                    .strokeBorder(OutlineLook.frame(focused: hasKeys).border.color.swiftUI, lineWidth: Token.Size.divider)
            }
            .frame(width: width)
            .frame(maxHeight: .infinity)
            // It slides over the right column where the page has room for only one of them.
            .background(AppPalette.window.swiftUI)
    }
}

/// Shows the controller's terminal container. It hands SwiftUI a wrapper of its own and moves the container in and out, so SwiftUI never owns the terminal's view.
private struct DashboardTerminalSurface: NSViewRepresentable {
    let terminal: NSView

    func makeNSView(context: Context) -> NSView {
        let wrapper = NSView()
        adopt(terminal, into: wrapper)
        return wrapper
    }

    func updateNSView(_ wrapper: NSView, context: Context) {
        if terminal.superview !== wrapper {
            adopt(terminal, into: wrapper)
        }
    }

    static func dismantleNSView(_ wrapper: NSView, coordinator: ()) {
        wrapper.subviews.forEach { $0.removeFromSuperview() }
    }

    private func adopt(_ terminal: NSView, into wrapper: NSView) {
        terminal.removeFromSuperview()
        terminal.frame = wrapper.bounds
        terminal.autoresizingMask = [.width, .height]
        wrapper.addSubview(terminal)
    }
}
