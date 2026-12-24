import AppKit
import SwiftUI

private enum ModalSheetMetrics {
    static let errorHeight: CGFloat = 45
}

struct ModalSheetScaffold<Content: View>: View {
    let title: String
    let errorMessage: String?
    /// The one departure from the shared gold chrome: a destructive sheet's
    /// title stays semantic red so its danger signal survives the theme.
    var titleColor: NSColor = AppPalette.accent
    var cancelLabel: String?
    var onCancel: (() -> Void)?
    var primaryLabel: String?
    var onPrimary: (() -> Void)?
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            ModalSheetHeader(title: title, titleColor: titleColor)
            content()
            errorRow
            if hasFooter {
                footer
            }
        }
    }

    /// A sheet with no buttons (Settings) ends without the footer's rule.
    private var hasFooter: Bool {
        (cancelLabel != nil && onCancel != nil) || (primaryLabel != nil && onPrimary != nil)
    }

    private var errorRow: some View {
        let error = errorMessage ?? ""
        return Text(error)
            .font(AppFonts.monoSmall.swiftUI)
            .foregroundStyle(AppPalette.deleted.swiftUI)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, PanelMetrics.contentInset)
            .padding(.vertical, Space.row)
            .frame(height: error.isEmpty ? 0 : ModalSheetMetrics.errorHeight, alignment: .topLeading)
            .clipped()
    }

    private var footer: some View {
        FlankedRule {
            HStack(spacing: Space.item) {
                if let cancelLabel, let onCancel {
                    Button(cancelLabel, action: onCancel)
                        .buttonStyle(OutlineButtonStyle())
                }
                if let primaryLabel, let onPrimary {
                    Button(primaryLabel, action: onPrimary)
                        .buttonStyle(DangerButtonStyle())
                }
            }
        }
        .padding(.horizontal, PanelMetrics.contentInset)
        .padding(.top, Space.item)
        .padding(.bottom, Space.section)
    }
}

/// Every modal's header (`PanelHeaderMetrics`): the shared `PanelTitle`, `elementGap` above the chapter rule's band, and the
/// panel's content `contentGap` under the band. The title sits where a dock's does.
struct ModalSheetHeader: View {
    /// The title's text frame, the gap, and the rule's band: where the header's own elements end.
    static let height = PanelHeaderMetrics.titleRowHeight + PanelHeaderMetrics.elementGap + ModalChapterRuleMetrics.band

    let title: String
    var titleColor: NSColor = AppPalette.accent

    var body: some View {
        VStack(spacing: PanelHeaderMetrics.elementGap) {
            PanelTitle(text: title, color: titleColor)
                .frame(height: PanelHeaderMetrics.titleRowHeight)
            ModalChapterRule()
        }
        .padding(.horizontal, PanelMetrics.contentInset)
        .frame(height: Self.height)
        .padding(.bottom, PanelHeaderMetrics.contentGap)
    }
}
