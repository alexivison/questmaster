import AppKit
import QuestmasterCore
import SwiftUI

/// A hairline that fills the room a header line or a cell leaves, in the border grey.
struct DashboardHeaderRule: View {
    @Environment(\.surfaceLevel) private var surface

    var body: some View {
        Rectangle()
            .fill(surface.lineSoftSubtle.swiftUI)
            .frame(height: Token.Size.divider)
            .accessibilityHidden(true)
    }
}

/// The Item Section at the right edge of a master's header line (`Dashboard Item Section.svg`): three cells of `DashboardGrid`, 10 apart, in one
/// width on every master row so each column stands at one x down the list. The **project** cell holds the project's pill and then a rule that fills
/// the rest of the cell; the **age** cell the age's pill, then its rule; the **health** cell the bar. A rule starts 5 after its pill and ends at its
/// cell's end, so the line always reaches the next item. A name longer than its cell is cut at its tail inside the pill. A master's state shows
/// through its portrait, not here.
struct DashboardItemSection: View {
    let drawn: DashboardRow.Drawn
    let projectName: String
    let projectColor: Color

    var body: some View {
        HStack(spacing: DashboardLayout.gridGap) {
            cell(.project) {
                if !projectName.isEmpty {
                    DashboardProjectPill(name: projectName, color: projectColor)
                }
            }
            cell(.age) {
                if let created = drawn.createdAt {
                    DashboardAgePill(createdAt: created)
                }
            }
            DashboardHeaderHealthBar(score: drawn.healthScore)
        }
        .fixedSize()
    }

    /// A cell: its pill (when it has one), then a rule filling the rest of the cell's width.
    private func cell<Pill: View>(_ cell: DashboardGrid.Cell, @ViewBuilder pill: () -> Pill) -> some View {
        HStack(spacing: DashboardLayout.gridRuleGap) {
            pill()
                .layoutPriority(1)
            DashboardHeaderRule()
        }
        .frame(width: DashboardLayout.gridWidth(of: cell), alignment: .leading)
        .clipped()
    }
}

/// The group's pull requests, one line each, in the group's right column (`DashboardGroupView`). The lines take their own clicks (they open the pull
/// request in the browser); they are no stops of the cursor and carry no owner mark.
struct DashboardPullRequestColumnView: View {
    let column: DashboardPullRequestColumn
    let width: CGFloat
    let onOpen: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(column.lines) { line in
                DashboardPullRequestLineView(line: line, onOpen: onOpen)
                    .transition(.opacity)
            }
        }
        .frame(width: width, alignment: .topLeading)
    }
}

/// One pull request, the compact form of the Watcher's row: its git state icon, the review icon and `CI` in the CI colour, then `#number title` (cut
/// at its tail). The marks are the Watcher's (`PullRequestDisplayRow`), so the line, the pane's rows and the Watcher show one fact one way; the line
/// leaves out the diff counter, the author and the watchers for room. Hover is the standard look; a click opens the pull request. It is no stop of
/// the cursor.
struct DashboardPullRequestLineView: View {
    let line: DashboardPullRequestLine
    let onOpen: (URL) -> Void

    var body: some View {
        HStack(spacing: 0) {
            icon(line.git)
            icon(line.review)
                .padding(.leading, DashboardLayout.pullRequestChecksGap)
            // A row with no marks (inaccessible, not polled yet) keeps the slots, so its title stands where the others' do.
            Text("CI")
                .font(AppFonts.dashboardItem.swiftUI)
                .foregroundStyle((line.ci?.color(rowIcon: rowIconColor) ?? rowIconColor).swiftUI)
                .opacity(line.ci == nil ? 0 : 1)
                .fixedSize()
                .padding(.leading, DashboardLayout.pullRequestChecksLabelGap)
            Text(line.label)
                .font(AppFonts.dashboardItem.swiftUI)
                .foregroundStyle((line.dimsLabel ? rowIconColor : AppPalette.textBody).swiftUI)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, DashboardLayout.pullRequestTitleGap)
        }
        .padding(.horizontal, DashboardLayout.pullRequestPadding)
        .frame(height: DashboardLayout.pullRequestLineHeight)
        .stateRow(RowLook.cursor(highlighted: false, areaFocused: false), cornerRadius: DashboardLayout.rowRadius)
        .help(line.summary)
        .onTapGesture {
            if let url = line.url {
                onOpen(url)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(line.label), \(line.summary)")
        .accessibilityHint("Open pull request")
        .accessibilityAddTraits(.isLink)
    }

    /// The colour of a stale row's marks: the resting row look's icon colour, as the Watcher's row draws it.
    private var rowIconColor: NSColor {
        RowLook.cursor(highlighted: false, areaFocused: false).dimmed.icon.color
    }

    @ViewBuilder
    private func icon(_ mark: PullRequestMark?) -> some View {
        if let mark {
            let drawn = mark.drawn(rowIcon: rowIconColor)
            PullRequestIconView(icon: drawn.icon, color: drawn.color, side: DashboardLayout.pullRequestIconSide)
        } else {
            Color.clear.frame(width: DashboardLayout.pullRequestIconSide, height: DashboardLayout.pullRequestIconSide)
        }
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

/// A worker's `model · effort` in a header line: plain body text, a small diamond between the parts, 10 apart as the title's. Every part is whole: a
/// header too short for them shows fewer parts (`DashboardHeaderFacts`), never a cut one.
struct DashboardRuntimeLine: View {
    let parts: [String]

    var body: some View {
        HStack(spacing: DashboardLayout.headerSpacing) {
            ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                if index > 0 {
                    DashboardHeaderDot()
                }
                Text(part)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .font(AppFonts.dashboardChat.swiftUI)
        .foregroundStyle(AppPalette.textBody.swiftUI)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(parts.joined(separator: ", "))
    }
}

/// A collapsed card's `model • effort` line (the design's): the parts in the meta grey, 11pt in a worker's item and 12pt in the master's block, with the header's small diamond
/// between them, `itemDotGap` each side. The model gives way first when the column is short: it is cut at its tail, and the effort stays whole.
struct DashboardItemRuntimeLine: View {
    let parts: [String]
    var font = AppFonts.dashboardChat

    var body: some View {
        HStack(spacing: DashboardLayout.itemDotGap) {
            ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                if index > 0 {
                    DashboardHeaderDot()
                }
                Text(part)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: index > 0, vertical: false)
                    .layoutPriority(index > 0 ? 1 : 0)
            }
        }
        .font(font.swiftUI)
        .foregroundStyle(AppPalette.textMeta.swiftUI)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(parts.joined(separator: ", "))
    }
}

/// The group's panel while the group is lit: the panel fill with a 1pt border in the highlighted-item border colour, rounded at `groupRadius`, the
/// border drawn inside the card's frame so the lit panel moves nothing. Nothing is drawn for a group that is not lit.
struct DashboardGroupPanel: View {
    let isLit: Bool

    var body: some View {
        if isLit {
            let shape = RoundedRectangle(cornerRadius: DashboardLayout.groupRadius)
            shape
                .fill(AppPalette.panel.swiftUI)
                .overlay { shape.strokeBorder(AppPalette.line.swiftUI, lineWidth: Token.Size.divider) }
        }
    }
}
