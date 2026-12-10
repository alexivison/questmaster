import AppKit
import QuestmasterCore
import SwiftUI

/// A group's folded workers (done, idle, stopped) as one line under its last full row: a chip each, the portrait with its state ring, the name and
/// a small health bar, with the pull request count when the worker owns any. A chip is a stop of the cursor like a row: it shows the cursor's look
/// and the pointer's hover, a click selects it, a double click jumps, and the pane shows its worker. The line is the bottom of its group's panel.
struct DashboardQuietLineView: View, Equatable {
    let line: DashboardQuietLine
    /// The id of the chip the cursor is on, nil when it is elsewhere (so a cursor that moves between other rows leaves this line as it was).
    let cursorID: String?
    let groupLit: Bool
    let areaFocused: Bool
    let listWidth: CGFloat
    /// The chip the pointer is over, for the renders.
    var previewHoveredID: String?
    var scroller: DashboardListScroller?
    let onClick: (String, Int) -> Void
    /// A chip's context menu: "Edit Session…", as a row's.
    var onEditSession: (String) -> Void = { _ in }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.line.drawsSameAs(rhs.line)
            && lhs.cursorID == rhs.cursorID
            && lhs.groupLit == rhs.groupLit
            && lhs.areaFocused == rhs.areaFocused
            && lhs.listWidth == rhs.listWidth
            && lhs.previewHoveredID == rhs.previewHoveredID
    }

    #if DEBUG
    /// How many times a quiet line's body has run; the scroll self-test reads it with the rows'.
    @MainActor static var bodyEvaluations = 0
    #endif

    var body: some View {
        #if DEBUG
        let _ = { Self.bodyEvaluations += 1 }()
        #endif
        VStack(spacing: 0) {
            Rectangle()
                .fill(AppPalette.lineSoftSubtle.swiftUI)
                .frame(height: Token.Size.divider)
                .padding(.leading, DashboardLayout.rowPadding + DashboardLayout.workerRuleInset)
                .padding(.trailing, DashboardLayout.rowPadding)
            DashboardFlowLayout(spacing: DashboardLayout.quietChipSpacing, lineSpacing: DashboardLayout.quietLineSpacing) {
                ForEach(line.chips) { chip in
                    DashboardQuietChip(
                        row: chip.row, isCursor: chip.id == cursorID, areaFocused: areaFocused, previewHovered: chip.id == previewHoveredID,
                        scroller: scroller, onClick: onClick, onEditSession: onEditSession
                    )
                }
            }
            .padding(.leading, DashboardLayout.rowPadding + DashboardLayout.workerIndent - DashboardLayout.quietChipPadding)
            .padding(.trailing, DashboardLayout.rowPadding)
            .padding(.vertical, DashboardLayout.quietChipPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background {
            if groupLit {
                UnevenRoundedRectangle(bottomLeadingRadius: DashboardLayout.groupRadius, bottomTrailingRadius: DashboardLayout.groupRadius)
                    .fill(AppPalette.panel.swiftUI)
            }
        }
    }
}

/// One folded worker.
private struct DashboardQuietChip: View {
    let row: DashboardRow
    let isCursor: Bool
    let areaFocused: Bool
    let previewHovered: Bool
    let scroller: DashboardListScroller?
    let onClick: (String, Int) -> Void
    let onEditSession: (String) -> Void

    var body: some View {
        let drawn = row.drawn
        HStack(spacing: DashboardLayout.quietChipGap) {
            TrackerPortraitOnly(
                portrait: drawn.portrait, agent: drawn.agent, status: drawn.statusStyle, isMaster: false, barColor: drawn.barColor,
                diameter: DashboardLayout.quietPortraitDiameter, showsBadge: false
            )
            .frame(width: DashboardLayout.quietPortraitDiameter, height: DashboardLayout.quietPortraitDiameter)
            VStack(alignment: .leading, spacing: Space.row) {
                Text(drawn.displayTitle)
                    .font(AppFonts.dashboardChat.swiftUI)
                    .foregroundStyle(AppPalette.muted.swiftUI)
                    .lineLimit(1)
                DashboardMiniHealthBar(score: drawn.healthScore)
                    .equatable()
            }
            .fixedSize()
            if !drawn.pullRequestChips.isEmpty {
                DashboardPullRequestChipsView(chips: drawn.pullRequestChips)
            }
        }
        .padding(DashboardLayout.quietChipPadding)
        .background {
            Color.clear
                .stateRow(
                    DashboardLook.row(isCursor: isCursor, areaFocused: areaFocused).underPointer(previewHovered),
                    cornerRadius: DashboardLayout.rowRadius
                )
                .onTapGesture { onClick(row.id, 1) }
                .simultaneousGesture(TapGesture(count: 2).onEnded { onClick(row.id, 2) })
                .contextMenu {
                    Button("Edit Session…") {
                        onEditSession(row.id)
                    }
                }
        }
        .background {
            if let scroller {
                DashboardRowProbe(rowID: row.id, scroller: scroller)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(drawn.displayTitle), \(row.status.label)")
        .accessibilityHint("Select session; open it with a double click")
        .accessibilityAddTraits(.isButton)
    }
}

/// A health bar of the grid's look, small: the quiet chips' (an empty well while the session reports no health).
struct DashboardMiniHealthBar: View, Equatable {
    let score: Double?

    var body: some View {
        let size = CGSize(width: DashboardLayout.quietHealthWidth, height: DashboardLayout.quietHealthHeight)
        Canvas { context, _ in
            let bar = CGRect(origin: .zero, size: size)
            context.drawLayer { layer in
                layer.clip(to: Path(roundedRect: bar, cornerRadius: Token.Radius.segment))
                layer.fill(Path(bar), with: .color(AppPalette.well.swiftUI))
                if let score {
                    let frames = TrackerHealthPips.flushFrames(start: bar.minX, end: bar.maxX, minGap: TrackerHealthPipsMetrics.gap)
                    layer.drawHealthPips(frames, filled: TrackerHealthPips.filled(score: score), color: AppPalette.health.swiftUI, rowY: bar.minY, height: bar.height)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .accessibilityHidden(true)
    }
}

/// Left to right, wrapping at the proposed width: the quiet line's chips.
struct DashboardFlowLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    private struct Line {
        var items: [(index: Int, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = lines.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(lines.count - 1, 0))
        return CGSize(width: proposal.width ?? lines.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for item in line.items {
                subviews[item.index].place(at: CGPoint(x: x, y: y + (line.height - item.size.height) / 2), proposal: ProposedViewSize(item.size))
                x += item.size.width + spacing
            }
            y += line.height + lineSpacing
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Line] {
        var lines = [Line()]
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            var line = lines.removeLast()
            if !line.items.isEmpty, line.width + spacing + size.width > width {
                lines.append(line)
                line = Line()
            }
            line.width += (line.items.isEmpty ? 0 : spacing) + size.width
            line.height = max(line.height, size.height)
            line.items.append((index, size))
            lines.append(line)
        }
        return lines
    }
}
