import AppKit
import QuestmasterCore
import SwiftUI

/// The watcher rows' geometry, from `pr-item-v2.png`: 45 tall, 5 in from the row's edges, two 15pt lines 5 apart, and
/// 5 under the second. Text is centred on its line, so its baseline is 11.8 below the line's top.
enum WatcherMetrics {
    static let inset = PanelMetrics.contentInset
    static let rowHeight = ControlHeight.bar + Space.row
    static let rowInset = Space.row
    static let lineHeight = ControlHeight.chip
    static let lineGap = Space.row
    static let cornerRadius = Token.Radius.segment
    static let lineBaseline: CGFloat = 11.8
    /// A watcher stack's logos overlap by one row step, so each sits `PullRequestIcon.side - Space.row` past the one before,
    /// and the later logo draws over the earlier one.
    static let stackSpacing: CGFloat = -Space.row
    /// A row still waiting for its first status: ghost bars where the number, the title and the CI and diff counters go.
    static let skeletonNumberWidth: CGFloat = 45
    static let skeletonTitleWidth: CGFloat = 200
    static let skeletonDetailWidth: CGFloat = 60
    static let skeletonBarHeight = Space.item
    static let skeletonPulseFrom = 0.5
    static let skeletonPulseTo = 0.7
}

/// The pull requests the selected session watches, a master's with its workers', newest open first.
struct WatcherDockView: View {
    let store: PullRequestStore
    /// Whether the panel has keyboard focus: an unfocused panel shows its cursor one step dimmer.
    let areaFocused: Bool
    let onOpenRow: (String) -> Void

    var body: some View {
        WatcherList(
            rows: store.displayRows,
            cursorKey: store.cursorKey,
            isUnwatched: store.isUnwatched,
            readNotice: store.readNotice,
            areaFocused: areaFocused,
            onOpenRow: onOpenRow
        )
    }
}

/// The panel's content for the rows it is given: the list, scrolling inside the panel, ending 20 above its bottom edge,
/// or the empty state, with a muted notice under either. The list starts `contentGap` under the title (`bodyTopInset`
/// under the bar).
struct WatcherList: View {
    let rows: [PullRequestDisplayRow]
    let cursorKey: String?
    let isUnwatched: Bool
    let readNotice: String?
    let areaFocused: Bool
    let onOpenRow: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
            notice
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var content: some View {
        if isUnwatched {
            EmptyState()
        } else {
            SectionedList(selectedID: cursorKey, scrollOnAppear: true, indicators: .never) {
                ForEach(rows, id: \.pullRequest.key) { row in
                    WatcherRow(
                        row: row,
                        look: row.look(isCursor: row.pullRequest.key == cursorKey, areaFocused: areaFocused),
                        action: { onOpenRow(row.pullRequest.key) }
                    )
                    .id(row.pullRequest.key)
                }
            }
            .padding(.top, PanelHeaderMetrics.bodyTopInset)
            .padding(.bottom, WatcherMetrics.inset)
            .accessibilityLabel("Pull request list")
        }
    }

    @ViewBuilder
    private var notice: some View {
        if let readNotice {
            Text(readNotice)
                .font(AppFonts.monoSmall.swiftUI)
                .foregroundStyle(AppPalette.textMeta.swiftUI)
                .lineLimit(2)
                .padding(.horizontal, WatcherMetrics.inset)
                .padding(.bottom, WatcherMetrics.inset)
        }
    }
}

private extension PullRequestGitLook {
    /// A conflicting PR takes the changes-requested ring (red X) in the git glyph's place, as GitHub marks merge conflicts,
    /// so it can't be mistaken for the closed glyph.
    func icon(for state: PullRequestGitState) -> (icon: PullRequestIcon, color: NSColor)? {
        guard let glyph = state.icon else { return nil }
        switch self {
        case .normal: return glyph
        case .conflicting: return (.ringChanges, AppPalette.gitRed)
        }
    }
}

private extension ReviewLook {
    /// No review yet and a review still required both wait: an empty amber ring. A commented review is no verdict, so
    /// it takes the neutral bubble instead of a ring.
    var glyph: (icon: PullRequestIcon, color: NSColor) {
        switch self {
        case .approved: (.ringApproved, AppPalette.gitGreen)
        case .changesRequested: (.ringChanges, AppPalette.gitRed)
        case .commented: (.comment, AppPalette.controlBorder)
        case .reviewRequired, .none: (.ringWaiting, AppPalette.gitAmber)
        }
    }
}

private extension CILook {
    /// Anything but a result or a running check (none, unknown) is the dim grey.
    var color: NSColor {
        switch self {
        case .success: AppPalette.gitGreen
        case .failure: AppPalette.gitRed
        case .pending: AppPalette.gitAmber
        case .none: AppPalette.line
        }
    }
}

/// What differs between the Watcher dock's rows and the Battle Report's: the text's size and colour, the rows' height and the
/// lines' pitch, and the size of the git and review icons. The dock's is the default.
struct WatcherRowStyle: Equatable {
    var font = AppFonts.artifactTitle
    var lineHeight = WatcherMetrics.lineHeight
    var lineBaseline = WatcherMetrics.lineBaseline
    var lineGap = WatcherMetrics.lineGap
    var rowHeight = WatcherMetrics.rowHeight
    /// Above the first line. The line is the text's own: an icon or a divider is centred on its height (`WatcherRow.onLine`).
    var topInset = WatcherMetrics.rowInset
    /// The gap after an icon and between the pieces of the detail line.
    var itemGap = Space.item
    var iconSide = PullRequestIcon.side
    var dividerHeight = WatcherMetrics.lineHeight
    /// A resting row's `#number title` colour; nil keeps the look's own.
    var restingTitleColor: NSColor?
    /// The number and the title are one text, a space apart, instead of two columns `itemGap` apart.
    var joinsNumber = false

    static let dock = WatcherRowStyle()
    /// The Battle Report's rows (the v8 design, scale 1; the text 12pt since 2026-12-15, the baseline 12.3 where a 12pt line is centred in its 16): regular text on a 16 pitch in rows 37 apart, the icons at two thirds of the
    /// Watcher's 15, the title in the body grey. The first line's box starts 3 down, so its baseline is 15 down and a 10 icon centred on the line
    /// stands 6 down, as the design draws both (the line's cap height centre, 10.5, is the icon's too).
    private static let svgTopInset: CGFloat = 3
    static let dashboard = WatcherRowStyle(
        font: AppFonts.dashboardItem, lineHeight: 16, lineBaseline: 12.3, lineGap: 0, rowHeight: 37, topInset: svgTopInset, itemGap: Space.row, iconSide: 10,
        dividerHeight: 10, restingTitleColor: AppPalette.textBody, joinsNumber: true
    )
}

/// `#number title` over the git state, the review ring, the `CI` label, the diff counter and, for a master, the worker's
/// tag at the right edge.
struct WatcherRow: View {
    let row: PullRequestDisplayRow
    let look: RowLook
    /// The row's margin to the edges of the space it is given: the dock's own inset, or none where the caller insets it (the Dashboard).
    var horizontalInset = WatcherMetrics.inset
    var style = WatcherRowStyle.dock
    let action: () -> Void

    private typealias Metrics = WatcherMetrics

    private var showsSemanticColors: Bool { row.rowLook == .normal }
    /// `#number title`'s colour: the look's, or the style's own while the row rests.
    private var titleColor: NSColor { look.fill == nil ? (style.restingTitleColor ?? look.text.color) : look.text.color }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: style.lineGap) {
                if row.isLoading {
                    skeletonTitleLine
                    skeletonDetailLine
                } else {
                    titleLine
                    detailLine
                }
            }
            .padding(.horizontal, Metrics.rowInset)
            .padding(.top, style.topInset)
            .frame(height: style.rowHeight, alignment: .top)
            .stateRow(look, cornerRadius: Metrics.cornerRadius)
            .onTapGesture(perform: action)
        }
        .padding(.horizontal, horizontalInset)
        .help(row.repoLabel)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.numberLabel) \(row.title)")
        .accessibilityHint("Open pull request")
    }

    /// A row the daemon hasn't polled yet: ghosts of the git glyph, the number and the title. Nothing real shows until the
    /// first status lands, so the row doesn't fill in piece by piece.
    private var skeletonTitleLine: some View {
        HStack(alignment: .center, spacing: style.itemGap) {
            skeletonBar(width: style.iconSide, height: style.iconSide)
            skeletonBar(width: Metrics.skeletonNumberWidth)
            skeletonBar(width: Metrics.skeletonTitleWidth)
            Spacer(minLength: 0)
        }
        .frame(height: style.lineHeight, alignment: .top)
    }

    /// Ghosts of the review glyph and the CI and diff counters; the author and watchers wait for the status too.
    private var skeletonDetailLine: some View {
        HStack(alignment: .center, spacing: style.itemGap) {
            skeletonBar(width: style.iconSide, height: style.iconSide)
            skeletonBar(width: Metrics.skeletonDetailWidth)
            Spacer(minLength: 0)
        }
        .frame(height: style.lineHeight, alignment: .top)
    }

    private func skeletonBar(width: CGFloat, height: CGFloat = Metrics.skeletonBarHeight) -> some View {
        SkeletonPulse(from: Metrics.skeletonPulseFrom, to: Metrics.skeletonPulseTo) {
            SkeletonBar(width: width, height: height)
        }
        .frame(width: width, height: height)
    }

    /// The git state, then `#number` and the title, which truncates.
    private var titleLine: some View {
        HStack(alignment: .top, spacing: style.itemGap) {
            if let git = row.gitLook.icon(for: row.gitState) {
                slot(git)
                    .help(row.gitTooltip ?? row.repoLabel)
            } else {
                emptySlot
            }
            if style.joinsNumber {
                text("\(row.numberLabel) \(row.title)", color: titleColor)
            } else {
                text(row.numberLabel, color: titleColor)
                    .fixedSize()
                text(row.title, color: titleColor)
            }
        }
        .frame(height: style.lineHeight, alignment: .top)
    }

    /// The review glyph under the git icon, then the `CI` label under the number and the diff counter with a divider between
    /// them. At the right edge: the author, a divider when watchers show too, then the watchers. An inaccessible row's label
    /// sits under the number.
    private var detailLine: some View {
        HStack(alignment: .top, spacing: style.itemGap) {
            if let inaccessibleLabel = row.inaccessibleLabel {
                emptySlot
                text(inaccessibleLabel, color: look.icon.color)
            } else if let additions = row.additionsLabel, let deletions = row.deletionsLabel {
                slot(row.reviewLook.glyph)
                text("CI", color: tint(row.ciLook.color, dim: row.ciLook == .none))
                    .fixedSize()
                divider
                HStack(alignment: .top, spacing: Space.row) {
                    text(additions, color: tint(AppPalette.gitGreen))
                    text(deletions, color: tint(AppPalette.gitRed))
                }
                .fixedSize()
                .opacity(Token.Opacity.dimmed)
            }
            Spacer(minLength: 0)
            if let author = row.authorLabel {
                authorName(author)
            }
            if let tooltip = row.watcherTooltip {
                if row.authorLabel != nil {
                    divider
                }
                watchers
                    .help(tooltip)
            }
        }
        .frame(height: style.lineHeight, alignment: .top)
    }

    /// The author's login. It outranks the watcher titles when the row is squeezed, so a title truncates first.
    private func authorName(_ author: String) -> some View {
        text(author, color: look.meta.color)
            .layoutPriority(1)
    }

    @ViewBuilder
    private var watchers: some View {
        switch row.watcherLayout {
        case .none:
            EmptyView()
        case .titled(let tag):
            titledWatcher(tag)
        case .stacked(let logos, let overflow):
            stackedWatchers(logos, overflow: overflow)
        }
    }

    /// A hairline between the label and the counters, `dividerHeight` tall and centred on the line.
    private var divider: some View {
        onLine(
            Rectangle()
                .fill(AppPalette.lineSoftSubtle.swiftUI)
                .frame(width: Token.Size.divider, height: style.dividerHeight)
        )
    }

    private var emptySlot: some View {
        onLine(Color.clear.frame(width: style.iconSide, height: style.iconSide))
    }

    /// An icon or a divider on its text line: centred on the line's height, as the design centres them on the text's cap height. The dock's
    /// icons are as tall as its line, so they stand where they did.
    private func onLine(_ content: some View) -> some View {
        content.frame(height: style.lineHeight)
    }

    /// One watcher: its logo, then its title, which truncates.
    private func titledWatcher(_ tag: PullRequestWatcherTag) -> some View {
        HStack(alignment: .top, spacing: Space.row) {
            agentLogo(tag.agent)
            text(tag.title, color: look.meta.color)
        }
    }

    /// Two or more watchers: their logos overlapping (`WatcherMetrics.stackSpacing`), then the count of those past the stack.
    private func stackedWatchers(_ logos: [PullRequestWatcherTag], overflow: Int) -> some View {
        HStack(alignment: .top, spacing: Space.row) {
            HStack(alignment: .top, spacing: WatcherMetrics.stackSpacing) {
                ForEach(Array(logos.enumerated()), id: \.offset) { _, tag in
                    agentLogo(tag.agent)
                }
            }
            if overflow > 0 {
                text("+\(overflow)", color: look.meta.color)
                    .fixedSize()
            }
        }
    }

    /// The agent's logo in its icon box. An agent with no logo keeps the box, so a stack keeps its overlap.
    @ViewBuilder
    private func agentLogo(_ agent: String) -> some View {
        if let logo = TrackerAgentMark.image(for: agent, side: style.iconSide, tint: AppPalette.agentMarkTint) {
            onLine(
                Image(nsImage: logo)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: style.iconSide, height: style.iconSide)
            )
        } else {
            emptySlot
        }
    }

    private func text(_ value: String, color: NSColor) -> some View {
        BaselineText(value, font: style.font, color: color, baseline: style.lineBaseline)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    private func slot(_ glyph: (icon: PullRequestIcon, color: NSColor)) -> some View {
        onLine(PullRequestIconView(icon: glyph.icon, color: tint(glyph.color), side: style.iconSide))
    }

    /// The design's colour while the row's data is current; the look's icon colour once it isn't. `dim` colours are the
    /// design's own grey, which no state changes.
    private func tint(_ semantic: NSColor, dim: Bool = false) -> NSColor {
        guard showsSemanticColors || dim else {
            return look.icon.color
        }
        return semantic
    }
}
