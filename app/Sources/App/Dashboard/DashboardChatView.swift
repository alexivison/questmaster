import AppKit
import MarkdownUI
import QuestmasterCore
import SwiftUI

/// One entry of a master's chat in the pane's Log (the v8 design): the user's words are a bubble across the content width, and under it, right-aligned,
/// the time, behind the receipt mark when there is one (sending, sent, queued; a taken message has none: `DashboardReceipt.showsMark`; a refused send's bubble and mark take the Blocked
/// colour), then the Questmaster Q avatar; the agent's reply is upright text across the content width (its mid-turn message, the one live entry, italic and dimmer), and under it, left-aligned, the master's
/// class portrait then the time. In both the time is centred on the avatar. Each entry's text is Markdown, parsed once per text
/// (`DashboardChatMarkdown`). The pane lays the entries out (`DashboardPaneColumn`, `DashboardLogArea`).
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
        VStack(alignment: .trailing, spacing: DashboardLayout.chatLineGap) {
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
            userLine
        }
    }

    private var agentEntry: some View {
        VStack(alignment: .leading, spacing: DashboardLayout.chatLineGap) {
            DashboardChatMarkdown(text: item.text, role: .agent, thinking: item.isThinking)
                .padding(.horizontal, DashboardLayout.chatTextInset)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(alignment: .center, spacing: DashboardLayout.chatAgentTimeGap) {
                avatar
                time
            }
        }
    }

    @ViewBuilder
    private var avatar: some View {
        if let portrait {
            SessionPortraitDisc(portrait: portrait, diameter: DashboardLayout.chatAvatarDiameter, ring: AppPalette.lineSoftSubtle)
        } else {
            Color.clear.frame(width: DashboardLayout.chatAvatarDiameter, height: DashboardLayout.chatAvatarDiameter)
        }
    }

    /// The user's line under the bubble, right-aligned: the receipt, the time, then the avatar, all centred on the avatar. A refusal's reason
    /// may wrap, so the mark takes the room the time and the avatar leave.
    private var userLine: some View {
        HStack(alignment: .center, spacing: DashboardLayout.chatMetaGap) {
            if let receipt = item.receipt, receipt.showsMark {
                Text(receipt.text)
                    .font(AppFonts.chatTime.swiftUI)
                    .foregroundStyle(receipt.statusKind.map { TrackerRenderer.color(for: $0).swiftUI } ?? AppPalette.line.swiftUI)
                    .lineLimit(DashboardLayout.chatReceiptLines)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            time
            DashboardChatUserAvatar()
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var time: some View {
        Text(item.time)
            .font(AppFonts.chatTime.swiftUI)
            .foregroundStyle(AppPalette.line.swiftUI)
            .lineLimit(1)
    }
}

/// The user's avatar: the Questmaster Q on the pane's own colour with the soft hairline ring the agent's portrait has.
struct DashboardChatUserAvatar: View {
    var body: some View {
        ZStack {
            Circle().fill(AppPalette.panel.swiftUI)
            Circle().strokeBorder(AppPalette.lineSoftSubtle.swiftUI, lineWidth: Token.Size.divider)
            QuestmasterEmblem(side: DashboardLayout.chatAvatarDiameter, margin: DashboardLayout.chatEmblemMargin)
        }
        .frame(width: DashboardLayout.chatAvatarDiameter, height: DashboardLayout.chatAvatarDiameter)
        .accessibilityHidden(true)
    }
}

/// One entry's text as Markdown, in the dock's own text style: upright, except the master's mid-turn message, which is italic and dimmer. The parse happens once per text
/// and role, not per frame.
struct DashboardChatMarkdown: View {
    let text: String
    let role: ConversationRole
    /// A user message not yet sent: the meta step of the text greys instead of the body step (`DashboardReceipt.dimsText`).
    var dimmed = false
    /// The master's mid-turn message: italic and in the dimmer grey, where a turn-end reply is upright.
    var thinking = false

    var body: some View {
        Markdown(DashboardChatMarkdownCache.content(for: text))
            .markdownTheme(DashboardChatDesign.theme(for: role, dimmed: dimmed, thinking: thinking))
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

/// The chat's Markdown theme: the design's 11pt text, headings scaled down to it, code on the `well` fill.
enum DashboardChatDesign {
    /// The chat's own text size, and the gap between blocks as a fraction of it.
    static let textSize = AppFonts.dashboardChat.pointSize
    static var blockGap: RelativeSize { .em(0.8) }
    /// A line is 14 at 11pt; the design sets 15 (the user's bubble measures 43 for two lines, text pitch 15).
    static var lineSpacing: RelativeSize { .em(0.09) }
    static let codePadding = Space.row
    static let codeRadius = Token.Radius.hairline

    static func theme(for role: ConversationRole, dimmed: Bool = false, thinking: Bool = false) -> Theme {
        if thinking {
            return agentThinking
        }
        return role == .user && dimmed ? userDimmed : upright
    }

    /// A turn-end reply and the user's words: upright, in the body grey.
    private static let upright = theme(italic: false, color: AppPalette.muted.swiftUI)
    private static let agentThinking = theme(italic: true, color: AppPalette.dim.swiftUI)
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
                    .relativeLineSpacing(lineSpacing)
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

/// A master's chat in the Log, filled in two steps (`DashboardChatFill`). The Log opens pinned to its bottom, so the first step builds the
/// newest entries that fill its room, and the older ones follow on the next run-loop turn, above them. The stack stays a plain one, so the
/// heights are exact; the follower is told the older entries are content added above the bottom, so it pins to the bottom without a glide and
/// the entries on screen do not move. A pane for another session is another view (`DashboardPaneView` keys its column by session), so a step
/// that was still to come for a session the cursor has left is dropped with it.
struct DashboardChatLogArea: View {
    let items: [DashboardChatItem]
    let portrait: SessionPortrait?
    /// Runs the second step: the next run-loop turn; a self-test holds it to look at the first.
    var scheduleSecondStep: (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }
    @State private var showsAll = false

    var body: some View {
        DashboardLogArea(revision: showsAll ? 1 : 0, trimCount: showsAll ? 1 : 0) { room in
            let count = showsAll ? items.count : DashboardChatFill.firstStepCount(of: items, room: Double(room))
            VStack(alignment: .leading, spacing: DashboardLayout.chatEntrySpacing) {
                ForEach(items.suffix(count)) { item in
                    DashboardChatEntryView(item: item, portrait: portrait)
                        .equatable()
                }
            }
            .onAppear {
                if count < items.count {
                    scheduleSecondStep { showsAll = true }
                }
            }
        }
    }
}

/// The Log's ghost while it cannot show yet: a master's chat as the entries it will hold, a worker's as lines with a time column, each bar a
/// `SkeletonBar`, standing at the Log's foot where its entries will, breathing together (`SkeletonPulse`). It builds nothing of the real Log, so
/// a held key pays for these few bars and not for the entries.
struct DashboardLogSkeleton: View {
    let isChat: Bool

    var body: some View {
        SkeletonPulse(from: DashboardLayout.logSkeletonPulseFrom, to: DashboardLayout.logSkeletonPulseTo) {
            Group {
                if isChat {
                    chatGhost
                } else {
                    workerGhost
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
    }

    private func bars(_ widths: [CGFloat]) -> some View {
        VStack(alignment: .leading, spacing: DashboardLayout.logSkeletonLineGap) {
            ForEach(Array(widths.enumerated()), id: \.offset) { _, width in
                SkeletonBar(width: width, height: DashboardLayout.logSkeletonBarHeight)
            }
        }
    }

    private var avatar: some View {
        Circle()
            .fill(AppPalette.item.swiftUI)
            .overlay(Circle().strokeBorder(AppPalette.line.swiftUI, lineWidth: Token.Size.divider))
            .frame(width: DashboardLayout.chatAvatarDiameter, height: DashboardLayout.chatAvatarDiameter)
    }

    private var timeLine: some View {
        HStack(spacing: DashboardLayout.chatAgentTimeGap) {
            avatar
            SkeletonBar(width: DashboardLayout.logSkeletonTimeWidth, height: DashboardLayout.logSkeletonBarHeight)
        }
    }

    private var agentEntry: some View {
        VStack(alignment: .leading, spacing: DashboardLayout.chatLineGap) {
            bars(DashboardLayout.logSkeletonAgentLines)
                .padding(.horizontal, DashboardLayout.chatTextInset)
            timeLine
        }
    }

    private var userEntry: some View {
        VStack(alignment: .trailing, spacing: DashboardLayout.chatLineGap) {
            bars(DashboardLayout.logSkeletonUserLines)
                .padding(DashboardLayout.chatBubblePadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: DashboardLayout.chatBubbleRadius, style: .continuous)
                        .fill(AppPalette.item.swiftUI)
                )
            HStack(spacing: DashboardLayout.chatMetaGap) {
                SkeletonBar(width: DashboardLayout.logSkeletonTimeWidth, height: DashboardLayout.logSkeletonBarHeight)
                avatar
            }
        }
    }

    private var chatGhost: some View {
        VStack(alignment: .leading, spacing: DashboardLayout.chatEntrySpacing) {
            agentEntry
            userEntry
            agentEntry
        }
    }

    private var workerGhost: some View {
        VStack(alignment: .leading, spacing: DashboardLayout.logSkeletonLineGap) {
            ForEach(Array(DashboardLayout.logSkeletonWorkerLines.enumerated()), id: \.offset) { _, width in
                HStack(spacing: DashboardLayout.chatMetaGap) {
                    SkeletonBar(width: DashboardLayout.logSkeletonTimeWidth, height: DashboardLayout.logSkeletonBarHeight)
                    SkeletonBar(width: width, height: DashboardLayout.logSkeletonBarHeight)
                }
            }
        }
    }
}

/// The pull requests' ghost while the cursor has not rested: one ghost row per pull request, as tall as a row (`WatcherRowStyle.dashboard`) with
/// its title line (git glyph, number, title) and its detail line (review glyph, counters), on one shared pulse. The Watcher's own loading row
/// breathes bar by bar, which is a hosting view per bar; the whole column here is one, so a held key pays for next to nothing.
struct DashboardPullRequestSkeleton: View {
    let count: Int
    private let style = WatcherRowStyle.dashboard

    var body: some View {
        SkeletonPulse(from: WatcherMetrics.skeletonPulseFrom, to: WatcherMetrics.skeletonPulseTo) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(0..<count, id: \.self) { _ in
                    ghostRow
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(height: CGFloat(count) * style.rowHeight)
    }

    private var ghostRow: some View {
        VStack(alignment: .leading, spacing: style.lineGap) {
            HStack(alignment: .center, spacing: style.itemGap) {
                SkeletonBar(width: style.iconSide, height: style.iconSide)
                SkeletonBar(width: WatcherMetrics.skeletonNumberWidth, height: WatcherMetrics.skeletonBarHeight)
                SkeletonBar(width: WatcherMetrics.skeletonTitleWidth, height: WatcherMetrics.skeletonBarHeight)
            }
            .frame(height: style.lineHeight)
            HStack(alignment: .center, spacing: style.itemGap) {
                SkeletonBar(width: style.iconSide, height: style.iconSide)
                SkeletonBar(width: WatcherMetrics.skeletonDetailWidth, height: WatcherMetrics.skeletonBarHeight)
            }
            .frame(height: style.lineHeight)
        }
        .padding(.horizontal, WatcherMetrics.rowInset)
        .padding(.top, style.topInset)
        .frame(height: style.rowHeight, alignment: .top)
    }
}
