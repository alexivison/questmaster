import AppKit
import MarkdownUI
import QuestmasterCore
import SwiftUI

/// One entry of a master's chat in the pane's Log (the v6 chat design): the user's words are a bubble, short of the right edge, with the
/// Questmaster Q avatar to its right and the time under the bubble, right-aligned to it, behind the receipt mark when there is one
/// (sending, sent, queued, taken; a refused send's bubble and mark take the Blocked colour); the agent's reply is italic text with the master's
/// class portrait at its bottom left and the time under the text. In both the avatar's bottom is level with the time's baseline. Each
/// entry's text is Markdown, parsed once per text (`DashboardChatMarkdown`). The pane lays the entries out (`DashboardFitColumn`).
struct DashboardChatEntryView: View, Equatable {
    let item: DashboardChatItem
    let portrait: SessionPortrait?

    var body: some View {
        switch item.role {
        case .user: userEntry
        case .agent: agentEntry
        }
    }

    private var userEntry: some View {
        HStack(alignment: .lastTextBaseline, spacing: DashboardLayout.chatAvatarGap) {
            VStack(alignment: .trailing, spacing: 0) {
                DashboardChatMarkdown(text: item.text, role: .user, dimmed: item.receipt?.dimsText ?? false)
                    .padding(DashboardLayout.chatBubblePadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: DashboardLayout.chatBubbleRadius, style: .continuous)
                            .fill(AppPalette.item.swiftUI)
                    )
                    .overlay {
                        if let kind = item.receipt?.statusKind {
                            RoundedRectangle(cornerRadius: DashboardLayout.chatBubbleRadius, style: .continuous)
                                .strokeBorder(TrackerRenderer.color(for: kind).swiftUI, lineWidth: Token.Size.divider)
                        }
                    }
                userMeta
            }
            DashboardChatUserAvatar()
        }
    }

    private var agentEntry: some View {
        HStack(alignment: .lastTextBaseline, spacing: DashboardLayout.chatAvatarGap) {
            avatar
            VStack(alignment: .leading, spacing: 0) {
                DashboardChatMarkdown(text: item.text, role: .agent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                time
            }
        }
    }

    @ViewBuilder
    private var avatar: some View {
        if let portrait {
            SessionPortraitDisc(portrait: portrait, diameter: DashboardLayout.chatAvatarDiameter)
        } else {
            Color.clear.frame(width: DashboardLayout.chatAvatarDiameter, height: DashboardLayout.chatAvatarDiameter)
        }
    }

    /// The time, with the receipt before it: `queued  12:04`. A refusal's reason may wrap, so the mark takes the room the time leaves.
    private var userMeta: some View {
        HStack(alignment: .firstTextBaseline, spacing: DashboardLayout.chatMetaGap) {
            if let receipt = item.receipt {
                Text(receipt.text)
                    .font(AppFonts.chatTime.swiftUI)
                    .foregroundStyle(receipt.statusKind.map { TrackerRenderer.color(for: $0).swiftUI } ?? AppPalette.line.swiftUI)
                    .lineLimit(DashboardLayout.chatReceiptLines)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            time
        }
    }

    private var time: some View {
        Text(item.time)
            .font(AppFonts.chatTime.swiftUI)
            .foregroundStyle(AppPalette.line.swiftUI)
            .lineLimit(1)
    }
}

/// The user's avatar: the Questmaster Q on a dark disc with the hairline border the portraits have.
struct DashboardChatUserAvatar: View {
    var body: some View {
        ZStack {
            Circle().fill(AppPalette.well.swiftUI)
            Circle().strokeBorder(AppPalette.line.swiftUI, lineWidth: Token.Size.divider)
            QuestmasterEmblem(side: DashboardLayout.chatAvatarDiameter, margin: DashboardLayout.chatEmblemMargin)
        }
        .frame(width: DashboardLayout.chatAvatarDiameter, height: DashboardLayout.chatAvatarDiameter)
        .accessibilityHidden(true)
    }
}

/// One entry's text as Markdown, in the dock's own text style: the agent's italic, the user's upright. The parse happens once per text
/// and role, not per frame.
struct DashboardChatMarkdown: View {
    let text: String
    let role: ConversationRole
    /// A user message not yet sent: the meta step of the text greys instead of the body step (`DashboardReceipt.dimsText`).
    var dimmed = false

    var body: some View {
        Markdown(DashboardChatMarkdownCache.content(for: text))
            .markdownTheme(DashboardChatDesign.theme(for: role, dimmed: dimmed))
            .textSelection(.enabled)
    }
}

enum DashboardChatMarkdownCache {
    private final class Box {
        let content: MarkdownContent
        init(_ content: MarkdownContent) { self.content = content }
    }

    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 100
        return cache
    }()

    static func content(for text: String) -> MarkdownContent {
        let key = text as NSString
        if let box = cache.object(forKey: key) {
            return box.content
        }
        let box = Box(MarkdownContent(text))
        cache.setObject(box, forKey: key)
        return box.content
    }
}

/// The chat's Markdown theme: the dock's 12pt text, headings scaled down to it, code on the `well` fill.
enum DashboardChatDesign {
    /// The dock's own text size (the Worker Log's), and the gap between blocks as a fraction of it.
    static let textSize = AppFonts.chat.pointSize
    static var blockGap: RelativeSize { .em(0.8) }
    static let codePadding = Space.row
    static let codeRadius = Token.Radius.hairline

    static func theme(for role: ConversationRole, dimmed: Bool = false) -> Theme {
        role == .agent ? agent : (dimmed ? userDimmed : user)
    }

    private static let agent = theme(italic: true, color: AppPalette.muted.swiftUI)
    private static let user = theme(italic: false, color: AppPalette.muted.swiftUI)
    private static let userDimmed = theme(italic: false, color: AppPalette.dim.swiftUI)

    private static func theme(italic: Bool, color: Color) -> Theme {
        Theme()
            .text {
                FontFamily(GhosttyFontFamily.markdownFamily)
                FontSize(textSize)
                ForegroundColor(color)
                BackgroundColor(Color.clear)
                if italic {
                    FontStyle(.italic)
                }
            }
            .strong { FontWeight(.bold) }
            .code {
                FontFamilyVariant(.monospaced)
                BackgroundColor(AppPalette.well.swiftUI)
            }
            .link { ForegroundColor(AppPalette.accent.swiftUI) }
            .heading1 { heading($0, scale: 1.25) }
            .heading2 { heading($0, scale: 1.15) }
            .heading3 { heading($0, scale: 1.05) }
            .heading4 { heading($0, scale: 1) }
            .heading5 { heading($0, scale: 1) }
            .heading6 { heading($0, scale: 1) }
            .paragraph { configuration in
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .markdownMargin(top: .zero, bottom: blockGap)
            }
            .listItem { $0.label.markdownMargin(top: .zero, bottom: .em(0.2)) }
            .codeBlock { configuration in
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .markdownTextStyle {
                        FontFamilyVariant(.monospaced)
                        FontStyle(.normal)
                    }
                    .padding(codePadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AppPalette.well.swiftUI, in: RoundedRectangle(cornerRadius: codeRadius, style: .continuous))
                    .markdownMargin(top: .zero, bottom: blockGap)
            }
    }

    private static func heading(_ configuration: BlockConfiguration, scale: Double) -> some View {
        configuration.label
            .markdownMargin(top: .zero, bottom: blockGap)
            .markdownTextStyle {
                FontWeight(.bold)
                FontSize(.em(scale))
            }
    }
}
