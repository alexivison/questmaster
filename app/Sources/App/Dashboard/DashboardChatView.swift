import AppKit
import MarkdownUI
import QuestmasterCore
import SwiftUI

/// One entry of a master's chat in the pane's Log (the v8 design), cut into the children the Log's layout places (`DashboardLogFloatLayout`): the user's
/// words are a bubble across the content width, and under it, right-aligned, the time, behind the receipt mark when there is one (sending, sent,
/// queued; a taken message has none: `DashboardReceipt.showsMark`; a refused send's bubble and mark take the Blocked colour), then the Questmaster Q
/// avatar; the agent's reply is upright text across the content width (its mid-turn message, the one live entry, italic and dimmer), and under it,
/// left-aligned, the master's class portrait then the time. In both the time is centred on the avatar. Each entry's text is Markdown, parsed once per
/// text (`DashboardChatSegments`). The reply is one child per block (and per item of a tight list), so the figure sets in the blocks level with it
/// and not the ones above its top, and a plain paragraph is two children, whole and cut (`DashboardParagraphMeasure`), of which the layout draws one.
struct DashboardChatChild: Identifiable, Equatable {
    enum Kind: Equatable {
        case userBubble
        case userLine
        case block(MarkdownContent)
        /// A plain paragraph drawn whole, and the same paragraph drawn cut at the line the figure's top falls on.
        case paragraph(DashboardChatParagraph)
        case paragraphCut(DashboardChatParagraph)
        case agentLine
    }

    let id: String
    let item: DashboardChatItem
    let kind: Kind
    /// The gap above the child, between it and the one before.
    let gapBefore: CGFloat

    /// The children of an entry, oldest first, the first with the gap between entries above it.
    static func children(of item: DashboardChatItem) -> [DashboardChatChild] {
        switch item.role {
        case .user:
            return [
                DashboardChatChild(id: "\(item.id)-bubble", item: item, kind: .userBubble, gapBefore: DashboardLayout.chatEntrySpacing),
                DashboardChatChild(id: "\(item.id)-line", item: item, kind: .userLine, gapBefore: DashboardLayout.chatLineGap),
            ]
        case .agent:
            var children: [DashboardChatChild] = []
            for (index, part) in DashboardChatSegments.parts(of: item.text).enumerated() {
                let gap = children.isEmpty ? DashboardLayout.chatEntrySpacing : (part.continuesList ? 0 : DashboardChatDesign.blockGap)
                switch part.block {
                case .markdown(let content):
                    children.append(DashboardChatChild(id: "\(item.id)-\(index)", item: item, kind: .block(content), gapBefore: gap))
                case .paragraph(let paragraph):
                    children.append(DashboardChatChild(id: "\(item.id)-\(index)", item: item, kind: .paragraph(paragraph), gapBefore: gap))
                    children.append(DashboardChatChild(id: "\(item.id)-\(index)-cut", item: item, kind: .paragraphCut(paragraph), gapBefore: gap))
                }
            }
            children.append(DashboardChatChild(id: "\(item.id)-line", item: item, kind: .agentLine, gapBefore: DashboardLayout.chatLineGap))
            return children
        }
    }
}

extension DashboardChatParagraph: Equatable {
    static func == (lhs: DashboardChatParagraph, rhs: DashboardChatParagraph) -> Bool {
        lhs === rhs
    }
}

/// One child of a chat entry. `cutInset` is how far the figure sets the text in, for a paragraph drawn cut.
struct DashboardChatChildView: View, Equatable {
    let child: DashboardChatChild
    let portrait: SessionPortrait?
    var cutInset: CGFloat = 0

    private var item: DashboardChatItem { child.item }

    var body: some View {
        switch child.kind {
        case .userBubble: bubble
        case .userLine: userLine
        case .block(let content):
            DashboardChatMarkdown(content: content, role: .agent, thinking: item.isThinking)
                .padding(.horizontal, DashboardLayout.chatTextInset)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .paragraph(let paragraph):
            DashboardParagraphWholeView(paragraph: paragraph, thinking: item.isThinking)
        case .paragraphCut(let paragraph):
            DashboardParagraphCutView(paragraph: paragraph, thinking: item.isThinking, inset: cutInset)
        case .agentLine:
            HStack(alignment: .center, spacing: DashboardLayout.chatAgentTimeGap) {
                avatar
                time
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var bubble: some View {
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

/// A plain paragraph drawn whole in the size the layout gives it (its height is TextKit's, `DashboardParagraphMeasure`), or nothing when the
/// layout draws the cut one instead and gives it no size.
struct DashboardParagraphWholeView: View {
    let paragraph: DashboardChatParagraph
    let thinking: Bool

    var body: some View {
        GeometryReader { proxy in
            if proxy.size.width > 0 {
                DashboardChatMarkdown(content: paragraph.content, role: .agent, thinking: thinking)
                    .padding(.horizontal, DashboardLayout.chatTextInset)
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            }
        }
    }
}

/// A plain paragraph cut at the line the figure's top falls on: the first lines at the whole width, the rest set in by `inset`. The layout gives
/// this view the whole width and the paragraph's cut height (and nothing when the paragraph is not cut); the height says where it is cut
/// (`DashboardParagraphMeasure.pieces`), so the view needs nothing else from the layout.
struct DashboardParagraphCutView: View {
    let paragraph: DashboardChatParagraph
    let thinking: Bool
    let inset: CGFloat

    var body: some View {
        GeometryReader { proxy in
            if proxy.size.height > 0 {
                let pieces = paragraph.measure.pieces(width: proxy.size.width, narrow: proxy.size.width - inset, height: proxy.size.height)
                ZStack(alignment: .topLeading) {
                    if let head = pieces.head {
                        DashboardChatMarkdown(content: head, role: .agent, thinking: thinking)
                            .padding(.horizontal, DashboardLayout.chatTextInset)
                            .frame(width: proxy.size.width, alignment: .topLeading)
                    }
                    DashboardChatMarkdown(content: pieces.tail, role: .agent, thinking: thinking)
                        .padding(.horizontal, DashboardLayout.chatTextInset)
                        .frame(width: proxy.size.width - inset, alignment: .topLeading)
                        .offset(x: inset, y: pieces.headHeight)
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            }
        }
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
    let content: MarkdownContent
    let role: ConversationRole
    /// A user message not yet sent: the meta step of the text greys instead of the body step (`DashboardReceipt.dimsText`).
    var dimmed = false
    /// The master's mid-turn message: italic and in the dimmer grey, where a turn-end reply is upright.
    var thinking = false

    init(text: String, role: ConversationRole, dimmed: Bool = false, thinking: Bool = false) {
        self.init(content: DashboardChatMarkdownCache.content(for: text), role: role, dimmed: dimmed, thinking: thinking)
    }

    init(content: MarkdownContent, role: ConversationRole, dimmed: Bool = false, thinking: Bool = false) {
        self.content = content
        self.role = role
        self.dimmed = dimmed
        self.thinking = thinking
    }

    var body: some View {
        Markdown(content)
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
    static let blockGapEm = 0.8
    static var blockGapSize: RelativeSize { .em(blockGapEm) }
    /// The gap between blocks in points, for the Log's layout, which places the blocks itself.
    static var blockGap: CGFloat { textSize * blockGapEm }
    /// A line is 14 at 11pt; the design sets 15 (the user's bubble measures 43 for two lines, text pitch 15).
    static let lineSpacingEm = 0.09
    static var lineSpacing: RelativeSize { .em(lineSpacingEm) }
    /// The spacing between lines in points, as TextKit sets it when it breaks the lines (`DashboardParagraphMeasure`).
    static var lineSpacingPoints: CGFloat { textSize * lineSpacingEm }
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
                    .markdownMargin(top: .zero, bottom: blockGapSize)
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
                    .markdownMargin(top: .zero, bottom: blockGapSize)
            }
    }

    private static func heading(_ configuration: BlockConfiguration, scale: Double) -> some View {
        configuration.label
            .markdownMargin(top: .zero, bottom: blockGapSize)
            .markdownTextStyle {
                FontWeight(.bold)
                FontSize(.em(scale))
            }
    }
}

/// The Log's ghost while it cannot show yet: a master's chat as the entries it will hold, a worker's as lines with a time column, each bar a
/// `SkeletonBar`, standing at the Log's foot where its entries will, breathing together (`SkeletonPulse`). It builds nothing of the real Log, so
/// a held key pays for these few bars and not for the entries. It is one child of the Log's layout (`DashboardLogFloatLayout`) with the height
/// its bars add up to, so the figure stands beside it as it does beside the entries. `barLimit` is the width a bar may reach when the figure
/// takes some of the Log's (a bar that would pass it is cut to it).
struct DashboardLogSkeleton: View {
    let isChat: Bool
    var barLimit: CGFloat?

    /// What the ghost adds up to: the bars' heights and gaps, the entries' lines under them and the gaps between entries.
    static func height(isChat: Bool) -> CGFloat {
        func bars(_ count: Int) -> CGFloat {
            CGFloat(count) * DashboardLayout.logSkeletonBarHeight + CGFloat(count - 1) * DashboardLayout.logSkeletonLineGap
        }
        guard isChat else {
            return bars(DashboardLayout.logSkeletonWorkerLines.count)
        }
        let line = DashboardLayout.chatLineGap + DashboardLayout.chatAvatarDiameter
        let agent = bars(DashboardLayout.logSkeletonAgentLines.count) + line
        let user = bars(DashboardLayout.logSkeletonUserLines.count) + DashboardLayout.chatBubblePadding.top + DashboardLayout.chatBubblePadding.bottom + line
        return 2 * agent + user + 2 * DashboardLayout.chatEntrySpacing
    }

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
        .frame(maxWidth: .infinity)
        .frame(height: Self.height(isChat: isChat))
    }

    /// A bar's width, cut to what the figure leaves, less the room round it.
    private func bar(_ width: CGFloat, inset: CGFloat = 0) -> some View {
        SkeletonBar(width: min(width, (barLimit ?? width) - inset), height: DashboardLayout.logSkeletonBarHeight)
    }

    private func bars(_ widths: [CGFloat], inset: CGFloat = 0) -> some View {
        VStack(alignment: .leading, spacing: DashboardLayout.logSkeletonLineGap) {
            ForEach(Array(widths.enumerated()), id: \.offset) { _, width in
                bar(width, inset: inset)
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
            bars(DashboardLayout.logSkeletonAgentLines, inset: 2 * DashboardLayout.chatTextInset)
                .padding(.horizontal, DashboardLayout.chatTextInset)
            timeLine
        }
    }

    private var userEntry: some View {
        VStack(alignment: .trailing, spacing: DashboardLayout.chatLineGap) {
            bars(DashboardLayout.logSkeletonUserLines, inset: DashboardLayout.chatBubblePadding.leading + DashboardLayout.chatBubblePadding.trailing)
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
                    bar(width, inset: DashboardLayout.logSkeletonTimeWidth + DashboardLayout.chatMetaGap)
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
