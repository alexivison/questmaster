import AppKit
import QuestmasterCore
import SwiftUI

enum DashboardTerminalMetrics {
    /// The frame's line to the terminal inside it.
    static let frameInset = Space.item
    /// The header line to the frame.
    static let headerGap = Space.row
}

/// The Battle Report's terminal column: a section header line over a hairline frame around the terminal. Plainer than a dock on purpose.
struct DashboardTerminalColumn: View {
    let terminal: NSView
    let hasKeys: Bool
    let width: CGFloat
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DashboardTerminalMetrics.headerGap) {
            DashboardSectionHeader(title: "Terminal", titleColor: AppPalette.textBody) {
                ChromeIconButton(glyph: .icon(.dockCloseCross), accessibilityLabel: "Close Terminal", tooltip: "Close Terminal", action: onClose)
            }
            DashboardTerminalSurface(terminal: terminal)
                .padding(DashboardTerminalMetrics.frameInset)
                .overlay {
                    RoundedRectangle(cornerRadius: DashboardLayout.groupRadius)
                        .strokeBorder(OutlineLook.frame(focused: hasKeys).border.color.swiftUI, lineWidth: Token.Size.divider)
                }
        }
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .top)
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
