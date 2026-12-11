import AppKit
import QuestmasterCore
import SwiftUI

/// A hairline that fills the room a header line or a cell leaves, in the border grey.
struct DashboardHeaderRule: View {
    var body: some View {
        Rectangle()
            .fill(AppPalette.lineSoftSubtle.swiftUI)
            .frame(height: Token.Size.divider)
            .accessibilityHidden(true)
    }
}

/// The Item Section at the right edge of every row's header line (`Dashboard Item Section.svg`): three cells of `DashboardGrid`, 10 apart, in one
/// width on every row so each column stands at one x down the list. The **state** cell holds the state tag with the turn's time and then a
/// rule that fills the rest of the cell; the **age** cell the clock and the age, then its rule; the **health** cell the bar. A rule starts 10 after
/// its content and ends at its cell's end, so the line always reaches the next item, whatever the tag's length. A tag longer than its cell
/// (`stopped - continue`) clips at the cell's end.
struct DashboardItemSection: View {
    let drawn: DashboardRow.Drawn

    var body: some View {
        HStack(spacing: DashboardLayout.gridGap) {
            HStack(spacing: DashboardLayout.gridGap) {
                DashboardStateTag(clock: drawn.clock, status: drawn.statusStyle, timeColor: AppPalette.muted)
                    .layoutPriority(1)
                DashboardHeaderRule()
            }
            .frame(width: DashboardLayout.gridWidth(of: .state), alignment: .leading)
            .clipped()
            HStack(spacing: DashboardLayout.gridGap) {
                if let created = drawn.createdAt {
                    DashboardAgeClock(createdAt: created)
                        .layoutPriority(1)
                }
                DashboardHeaderRule()
            }
            .frame(width: DashboardLayout.gridWidth(of: .age), alignment: .leading)
            .clipped()
            DashboardHeaderHealthBar(score: drawn.healthScore)
                .equatable()
        }
        .fixedSize()
    }
}

extension DashboardPullRequestLine.Kind {
    /// The Watcher's git state icon and colour.
    var icon: (icon: PullRequestIcon, color: NSColor) {
        switch self {
        case .open: (.gitOpen, AppPalette.gitGreen)
        case .draft: (.gitDraft, AppPalette.controlBorder)
        case .conflicting: (.ringChanges, AppPalette.gitRed)
        case .merged: (.gitMerged, AppPalette.gitMerged)
        }
    }

    var noun: String {
        switch self {
        case .open: "open"
        case .draft: "draft"
        case .conflicting: "has merge conflicts"
        case .merged: "merged"
        }
    }
}

extension DashboardPullRequestLine.Checks {
    /// The mark: a passing check, a failing cross, or a running check's empty ring, in the Watcher's CI colours.
    var icon: (icon: PullRequestIcon, color: NSColor) {
        switch self {
        case .passing: (.ringApproved, AppPalette.gitGreen)
        case .failing: (.ringChanges, AppPalette.gitRed)
        case .pending: (.ringWaiting, AppPalette.gitAmber)
        }
    }

    var noun: String {
        switch self {
        case .passing: "CI passing"
        case .failing: "CI failing"
        case .pending: "CI running"
        }
    }
}

/// A row's pull requests, one line each under the Item Section: its width, whether or not the row has any, so the text column beside it ends at one
/// x on every row. Past `DashboardPullRequestColumn.lineLimit` the last line reads `+n more`. The lines take their own clicks (they open the pull
/// request in the browser); the blank room around them is the row's.
struct DashboardPullRequestColumnView: View {
    let column: DashboardPullRequestColumn
    let onOpen: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(column.lines) { line in
                DashboardPullRequestLineView(line: line, onOpen: onOpen)
            }
            if let more = column.moreLabel {
                Text(more)
                    .font(AppFonts.dashboardChat.swiftUI)
                    .foregroundStyle(AppPalette.muted.swiftUI)
                    .lineLimit(1)
                    // Under the titles: past the padding, the icon and its gap.
                    .padding(.leading, DashboardLayout.pullRequestPadding + DashboardLayout.pullRequestIconSide + DashboardLayout.pullRequestIconGap)
                    .frame(height: DashboardLayout.pullRequestLineHeight, alignment: .leading)
            }
        }
        .frame(width: DashboardLayout.pullRequestColumnWidth, alignment: .topLeading)
    }
}

/// One pull request: its git state icon, `#number title` (cut at its tail), and at the right the CI mark and `CI`. A pull request with no CI keeps the
/// mark's room, so the titles of a column all end at one x. Hover is the standard look; a click opens the pull request. It is no stop of the cursor.
struct DashboardPullRequestLineView: View {
    let line: DashboardPullRequestLine
    let onOpen: (URL) -> Void

    var body: some View {
        HStack(spacing: DashboardLayout.pullRequestIconGap) {
            icon(line.kind.icon)
                .help(line.kind.noun)
            Text(line.label)
                .font(AppFonts.dashboardChat.swiftUI)
                .foregroundStyle(AppPalette.textBody.swiftUI)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            checks
                .padding(.leading, DashboardLayout.pullRequestChecksGap - DashboardLayout.pullRequestIconGap)
        }
        .padding(.horizontal, DashboardLayout.pullRequestPadding)
        .frame(height: DashboardLayout.pullRequestLineHeight)
        .stateRow(RowLook.cursor(highlighted: false, areaFocused: false), cornerRadius: DashboardLayout.rowRadius)
        .onTapGesture {
            if let url = line.url {
                onOpen(url)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(line.label), \(line.kind.noun)\(line.checks.map { ", \($0.noun)" } ?? "")")
        .accessibilityHint("Open pull request")
        .accessibilityAddTraits(.isLink)
    }

    private func icon(_ glyph: (icon: PullRequestIcon, color: NSColor)) -> some View {
        PullRequestIconView(icon: glyph.icon, color: glyph.color, side: DashboardLayout.pullRequestIconSide)
    }

    /// The CI mark and the word, hidden (not removed) when the pull request has none.
    private var checks: some View {
        HStack(spacing: DashboardLayout.pullRequestChecksLabelGap) {
            icon((line.checks ?? .pending).icon)
            Text("CI")
                .font(AppFonts.dashboardChat.swiftUI)
                .foregroundStyle(AppPalette.line.swiftUI)
                .fixedSize()
        }
        .opacity(line.checks == nil ? 0 : 1)
        .help(line.checks?.noun ?? "")
    }
}

/// A row's pull request counts as chips, an icon and a number each, 10 apart: open, draft, conflicting, merged, and the pull requests whose CI is
/// failing. A count of zero draws no chip. A narrow list draws them in a row's header in place of its pull request column.
struct DashboardPullRequestChipsView: View {
    let chips: DashboardPullRequestChips

    var body: some View {
        HStack(spacing: Space.item) {
            chip(.gitOpen, AppPalette.gitGreen, chips.open, "open")
            chip(.gitDraft, AppPalette.controlBorder, chips.draft, "draft")
            chip(.ringChanges, AppPalette.gitRed, chips.conflicts, "with merge conflicts")
            chip(.gitMerged, AppPalette.gitMerged, chips.merged, "merged")
            if chips.ciFailing > 0 {
                HStack(spacing: Space.row) {
                    Text("CI")
                        .foregroundStyle(AppPalette.gitRed.swiftUI)
                    Text(DashboardPullRequestChips.label(chips.ciFailing))
                        .foregroundStyle(AppPalette.text.swiftUI)
                }
                .font(AppFonts.dashboardChat.swiftUI)
                .help("\(chips.ciFailing) with failing checks")
                .accessibilityLabel("\(chips.ciFailing) pull requests with failing checks")
            }
        }
        .fixedSize()
    }

    @ViewBuilder
    private func chip(_ icon: PullRequestIcon, _ color: NSColor, _ count: Int, _ noun: String) -> some View {
        if count > 0 {
            HStack(spacing: Space.row) {
                PullRequestIconView(icon: icon, color: color, side: DashboardLayout.chipIconSide)
                    .frame(width: DashboardLayout.chipIconSide, height: DashboardLayout.chipIconSide)
                Text(DashboardPullRequestChips.label(count))
                    .font(AppFonts.dashboardChat.swiftUI)
                    .foregroundStyle(AppPalette.text.swiftUI)
            }
            .help("\(count) \(noun)")
            .accessibilityLabel("\(count) pull requests \(noun)")
        }
    }
}

/// A folded worker's pull requests on its quiet chip: for each, the git state icon and the CI mark (when it has one), no titles.
struct DashboardPullRequestMarksView: View {
    let column: DashboardPullRequestColumn

    var body: some View {
        HStack(spacing: DashboardLayout.chipMarkSpacing) {
            ForEach(column.chipMarks) { line in
                HStack(spacing: DashboardLayout.pullRequestIconGap) {
                    PullRequestIconView(icon: line.kind.icon.icon, color: line.kind.icon.color, side: DashboardLayout.pullRequestIconSide)
                    if let checks = line.checks {
                        PullRequestIconView(icon: checks.icon.icon, color: checks.icon.color, side: DashboardLayout.pullRequestIconSide)
                    }
                }
                .help("\(line.label), \(line.kind.noun)\(line.checks.map { ", \($0.noun)" } ?? "")")
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(column.all.count) pull requests")
    }
}

/// A worker's `model · effort` in a header line: dimmer than the title, a small diamond between the parts. When it is short of room only the model
/// gives way, cut in its middle: the effort after it is never cut.
struct DashboardRuntimeLine: View {
    let parts: [String]

    var body: some View {
        HStack(spacing: Space.row) {
            if let model = parts.first {
                Text(model)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            ForEach(Array(parts.dropFirst().enumerated()), id: \.offset) { _, part in
                DashboardHeaderDot(color: AppPalette.line)
                Text(part)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .font(AppFonts.dashboardChat.swiftUI)
        .foregroundStyle(AppPalette.textMeta.swiftUI)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(parts.joined(separator: ", "))
    }
}

/// A row's slice of its group's panel while the group is lit: the panel fill with a 1pt border, rounded at the group's top and bottom only. A slice
/// that does not end the group draws its border's sides alone; the horizontal edges and corners of the whole shape lie outside the slice and are cut
/// by its clip, so slices stack into one panel with no seam. Nothing is drawn for a group that is not lit.
struct DashboardPanelSlice: View {
    let isFirst: Bool
    let isLast: Bool
    let isLit: Bool

    /// How far the border's shape reaches past the slice on an edge the group continues over: out of the clip, so no seam shows.
    private func openEdge(_ closed: Bool) -> CGFloat {
        closed ? .zero : -DashboardLayout.groupRadius
    }

    var body: some View {
        if isLit {
            let radius = DashboardLayout.groupRadius
            let shape = UnevenRoundedRectangle(
                topLeadingRadius: isFirst ? radius : .zero, bottomLeadingRadius: isLast ? radius : .zero,
                bottomTrailingRadius: isLast ? radius : .zero, topTrailingRadius: isFirst ? radius : .zero
            )
            shape
                .fill(AppPalette.panel.swiftUI)
                .overlay {
                    shape
                        .strokeBorder(AppPalette.lineSoftSubtle.swiftUI, lineWidth: Token.Size.divider)
                        .padding(.top, openEdge(isFirst))
                        .padding(.bottom, openEdge(isLast))
                }
                .clipped()
        }
    }
}
