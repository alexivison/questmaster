import AppKit
import MarkdownUI
import QuestmasterCore
import SwiftUI

/// One entry of a master's chat in the pane's Log (the v6 update of the design): the user's words are a bubble across the content width, one step darker than the pane (`well`), and under it, right-aligned,
/// the time, behind the receipt mark when there is one (sending, sent, queued; a taken message has none: `DashboardReceipt.showsMark`; a refused send's bubble and mark take the Blocked
/// colour), then the Questmaster Q avatar; the agent's reply is a bubble across the content width too, one step lighter than the pane (`item`), and under it, left-aligned, the master's
/// class portrait then the time. Each bubble's corner nearest its avatar is square (`DashboardChatDesign.bubbleShape`). The master's mid-turn message, the one live entry, is italic dimmer text with no bubble.
/// In both the time is centred on the avatar. Each entry's text is Markdown, parsed once per text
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
                .chatBubble(role: .user, outline: item.receipt?.statusKind.map { TrackerRenderer.color(for: $0).swiftUI })
            userLine
        }
    }

    private var agentEntry: some View {
        VStack(alignment: .leading, spacing: DashboardLayout.chatLineGap) {
            agentText
            HStack(alignment: .center, spacing: DashboardLayout.chatAgentTimeGap) {
                avatar
                time
            }
        }
    }

    /// A reply is a bubble; the mid-turn message is plain italic text, inset as the bubble's text is so both start at one x.
    @ViewBuilder
    private var agentText: some View {
        let markdown = DashboardChatMarkdown(text: item.text, role: .agent, thinking: item.isThinking)
        if item.isThinking {
            markdown
                .padding(.horizontal, DashboardLayout.chatTextInset)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            markdown.chatBubble(role: .agent)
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

    @ViewBuilder
    private var time: some View {
        if item.isThinking {
            DashboardThinkingLine()
        } else {
            timeText
        }
    }

    private var timeText: some View {
        Text(item.time)
            .font(AppFonts.chatTime.swiftUI)
            .foregroundStyle(AppPalette.line.swiftUI)
            .lineLimit(1)
    }
}

extension View {
    /// The chat's bubble around a view: the bubble's padding, the full content width, the role's fill and shape (`DashboardChatDesign`), and an
    /// outline in `outline` along the same shape (the user's receipt colour) when one is given.
    func chatBubble(role: ConversationRole, outline: Color? = nil) -> some View {
        padding(DashboardLayout.chatBubblePadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DashboardChatDesign.bubbleShape(for: role).fill(DashboardChatDesign.bubbleFill(for: role)))
            .overlay {
                if let outline {
                    DashboardChatDesign.bubbleShape(for: role).strokeBorder(outline, lineWidth: Token.Size.divider)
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

/// The chat's Markdown theme: 12pt text (the master Log's size, a step over the design's 11 so it reads at a glance), headings scaled down to it,
/// code on its own darker fill, a table across the entry with a gap above and below. And the bubbles' fills and shape.
enum DashboardChatDesign {
    /// The bubbles (v6 update: the agent's a step lighter than the pane, the user's a step darker). The pane is `panel`; `item` is the step above it
    /// and `well` the step below. Code and inline code sit on `well` in the agent's bubble and its plain thinking text, as before, and on `panel`
    /// in the user's, where `well` would vanish into the bubble. The table's grid is `line` in both: `lineSoftSubtle` is nearly the agent bubble's own fill.
    static func bubbleFill(for role: ConversationRole) -> Color {
        (role == .user ? AppPalette.well : AppPalette.item).swiftUI
    }

    /// Rounded at every corner but the one nearest the avatar under the bubble, which is square: the user's bottom right, the agent's bottom left.
    static func bubbleShape(for role: ConversationRole) -> UnevenRoundedRectangle {
        let radius = DashboardLayout.chatBubbleRadius
        return UnevenRoundedRectangle(
            topLeadingRadius: radius,
            bottomLeadingRadius: role == .agent ? 0 : radius,
            bottomTrailingRadius: role == .user ? 0 : radius,
            topTrailingRadius: radius,
            style: .continuous
        )
    }

    /// The chat's own text size, and the gap between blocks as a fraction of it.
    static let textSize = AppFonts.dashboardLog.pointSize
    static var blockGap: RelativeSize { .em(0.8) }
    /// SwiftUI sets a 12pt line of this font 15 apart; the Worker Log dock's pitch is 16, so one more.
    static var lineSpacing: RelativeSize { .em(0.09) }
    static let tableCellPadding = EdgeInsets(top: Space.row, leading: Space.item, bottom: Space.row, trailing: Space.item)
    static let codePadding = Space.row
    static let codeRadius = Token.Radius.hairline

    static func theme(for role: ConversationRole, dimmed: Bool = false, thinking: Bool = false) -> Theme {
        if thinking {
            return agentThinking
        }
        if role == .user {
            return dimmed ? userDimmed : user
        }
        return agent
    }

    /// A turn-end reply and the user's words: upright, in the body grey.
    private static let agent = theme(italic: false, color: AppPalette.muted.swiftUI, codeFill: AppPalette.well.swiftUI)
    private static let agentThinking = theme(italic: true, color: AppPalette.dim.swiftUI, codeFill: AppPalette.well.swiftUI)
    private static let user = theme(italic: false, color: AppPalette.muted.swiftUI, codeFill: AppPalette.panel.swiftUI)
    private static let userDimmed = theme(italic: false, color: AppPalette.dim.swiftUI, codeFill: AppPalette.panel.swiftUI)

    private static func theme(italic: Bool, color: Color, codeFill: Color) -> Theme {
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
                BackgroundColor(codeFill)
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
            .table { configuration in
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .markdownTableBorderStyle(.init(color: AppPalette.line.swiftUI))
                    .markdownMargin(top: blockGap, bottom: blockGap)
            }
            .tableCell { configuration in
                configuration.label
                    .markdownTextStyle {
                        if configuration.row == 0 {
                            FontWeight(.bold)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(tableCellPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .codeBlock { configuration in
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .markdownTextStyle {
                        FontFamilyVariant(.monospaced)
                        FontStyle(.normal)
                    }
                    .padding(codePadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(codeFill, in: RoundedRectangle(cornerRadius: codeRadius, style: .continuous))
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
                .chatBubble(role: .agent)
            timeLine
        }
    }

    private var userEntry: some View {
        VStack(alignment: .trailing, spacing: DashboardLayout.chatLineGap) {
            bars(DashboardLayout.logSkeletonUserLines)
                .chatBubble(role: .user)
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

/// The line under the live entry: "Pondering" and its three dots, which come on one at a time and clear while the line shows
/// (`DashboardThinkingDots`). It draws as the time does (`chatTime`, `line`). It animates only while the Battle Report shows.
struct DashboardThinkingLine: View {
    @Environment(\.pageVisibility) private var page

    var body: some View {
        DashboardThinkingLineRepresentable(isAnimating: page.isShowing)
            .accessibilityElement()
            .accessibilityLabel(DashboardThinkingDots.label)
    }
}

private struct DashboardThinkingLineRepresentable: NSViewRepresentable {
    let isAnimating: Bool

    func makeNSView(context: Context) -> DashboardThinkingLineView {
        DashboardThinkingLineView()
    }

    func updateNSView(_ view: DashboardThinkingLineView, context: Context) {
        view.configure(isAnimating: isAnimating, reduceMotion: Motion.reducesMotion())
    }

    /// The line is exactly its labels' size, whatever room it is offered. Left to its own devices SwiftUI offers an AppKit view the whole Log's
    /// height, and the entry's centred avatar row then stood that tall, the portrait at its foot far from the word.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DashboardThinkingLineView, context: Context) -> CGSize? {
        nsView.contentSize
    }
}

/// The word is one label and each dot a label of its own, laid out once at their final places, so the line's width is the whole label's from the
/// first draw and never changes; a dot's opacity steps through a lap in Core Animation (`Motion.cycle`), which the render server runs, so SwiftUI
/// draws nothing while it does. The animation runs only while the line is in a window, the page shows and Reduce Motion is off; otherwise the
/// dots rest on, as the label reads. It takes no clicks.
final class DashboardThinkingLineView: NSView {
    static let animationKey = "thinking-dots"
    /// What a label's cell leaves free at each end of its text.
    private static let glyphCellInset: CGFloat = 2
    private let word = DashboardThinkingLineView.label(DashboardThinkingDots.word)
    private let dots = (0..<DashboardThinkingDots.dotCount).map { _ in DashboardThinkingLineView.label(".") }
    private var isAnimating = false
    private var reduceMotion = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        ([word] + dots).forEach(addSubview)
        rebuild()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func label(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = AppFonts.chatTime
        field.textColor = AppPalette.line
        field.isSelectable = false
        field.wantsLayer = true
        return field
    }

    /// The dot's animation while it runs, nil when it does not. Tests read it.
    func dotAnimation(_ index: Int) -> CAKeyframeAnimation? {
        dots[index].layer?.animation(forKey: Self.animationKey) as? CAKeyframeAnimation
    }

    func dotOpacity(_ index: Int) -> Float {
        dots[index].layer?.opacity ?? 0
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The word and the dots side by side, each label at its own whole size (rounded up, so no glyph is cut at an edge).
    var contentSize: NSSize {
        let sizes = ([word] + dots).map { $0.intrinsicContentSize }
        return NSSize(width: ceil(sizes.reduce(0) { $0 + $1.width }), height: ceil(sizes.map(\.height).max() ?? 0))
    }

    override var intrinsicContentSize: NSSize { contentSize }

    override func layout() {
        super.layout()
        var x: CGFloat = 0
        for label in [word] + dots {
            let size = label.intrinsicContentSize
            // A label's cell draws its text `glyphCellInset` in from its left edge, so the frame starts that far before the glyphs and ends that far after
            // them: a frame as wide as the text alone cut the last glyph's right side ("Ponderinc").
            label.frame = NSRect(x: x - Self.glyphCellInset, y: ((bounds.height - size.height) / 2).rounded(), width: size.width + 2 * Self.glyphCellInset, height: size.height)
            x += size.width
        }
    }

    func configure(isAnimating: Bool, reduceMotion: Bool) {
        guard self.isAnimating != isAnimating || self.reduceMotion != reduceMotion else {
            return
        }
        self.isAnimating = isAnimating
        self.reduceMotion = reduceMotion
        rebuild()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        rebuild()
    }

    private func rebuild() {
        let runs = isAnimating && !reduceMotion && window != nil
        for (index, dot) in dots.enumerated() {
            guard let layer = dot.layer else {
                continue
            }
            layer.removeAnimation(forKey: Self.animationKey)
            layer.opacity = Float(DashboardThinkingDots.restingOpacity)
            if runs {
                layer.add(
                    Motion.cycle(values: DashboardThinkingDots.opacities(dot: index), period: DashboardThinkingDots.period),
                    forKey: Self.animationKey
                )
            }
        }
    }
}
