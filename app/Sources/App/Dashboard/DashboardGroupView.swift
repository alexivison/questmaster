import AppKit
import QuestmasterCore
import SwiftUI

/// One master's group as the list draws it, a card (the design `List Item`, 2026-12-14): the master's row over the card's whole width, then under it two
/// columns, a left one and a right one (`DashboardGroupColumns` decides what each holds). The workers' rows stand in the left column, each a frame that
/// keeps its own padding, and the group's pull requests and artifacts in the right one: one column for the whole group, no owner mark on its
/// lines, the pull requests first. With no workers the artifacts take the left column. A column with nothing in it is not there, so what is left takes
/// the card's width, and a list too narrow for the right column drops it (the rows' headers count the pull requests as chips instead).
///
/// A master's hover and cursor outline wrap the whole card, in the row outline's stroke and colour at the panel's radius. The pointer lights it over the master's
/// own part and the card's free room, not over a worker's frame or a line of the column (those keep their own hover and click). A worker's outline stays on its row.
///
/// The card is a plain stack of rows and the two columns, so a row's frame, its hover outline and its cursor outline are the row's own, and the group's
/// panel is one background under all of it, lit while the pane shows a session of the group. The card's height is the taller of the two columns: the
/// column grows the card when it is taller than the workers beside it. The lines of the right column are no stops of the cursor (j/k walk the sessions
/// only), and a click on one opens its pull request or artifact.
///
/// **Collapsed** (`DashboardCardForm`; the v2 design, 2026-12-23): under the master's row (its block and message bubble) the workers are compact items in up to three columns
/// (`DashboardCollapsedItems`), and the right column stands after the worker columns' room, with or without workers in them.
struct DashboardGroupView: View, Equatable {
    let group: DashboardGroup
    /// The cursor's row and the pane's shown one, each only when it is in this group, so a key move redraws the two groups it leaves and lands on.
    let cursorRow: String?
    let shownRow: String?
    /// The group takes the panel surface (`DashboardLook.groupIsLit`): the session the pane shows is in it.
    let groupLit: Bool
    let areaFocused: Bool
    let listWidth: CGFloat
    /// The kinds of content the card draws (`DashboardCardContent`): a hidden kind lays the card out as if the group had none.
    var cardContent: Set<DashboardCardContent> = DashboardCardContent.all
    /// The form the card takes, expanded or collapsed (`DashboardCardForms.form(of:)`).
    var cardForm: DashboardCardForm = .expanded
    /// The pointer drawn over a row, for the renders.
    var hoveredRow: String?
    /// The empty gap above the card when it opens a group after the first (`DashboardLayout.groupGap`).
    var topGap: CGFloat = 0
    var scroller: DashboardListScroller?
    let onClick: (String, Int) -> Void
    var onEditSession: (String) -> Void = { _ in }
    var onOpenPullRequest: (URL) -> Void = { _ in }
    /// A click on an artifact line: the right column's Artifacts panel opens it, as for the pane's lines.
    var onOpenArtifact: (String) -> Void = { _ in }
    /// A click on the card's `+N` (its last cell or line), with the card's master: the right column's Artifacts panel opens on the group's artifacts, the master shown.
    var onShowArtifacts: (String) -> Void = { _ in }
    /// The `+N` drawn with the pointer over it, for the renders.
    var hoveredMore = false

    /// The pointer is over the card, over the workers' frames (or the artifacts' grid), or over the right column's lines; the master's outline lights over the card alone.
    @State private var overCard = false
    @State private var overWorkers = false
    @State private var overColumn = false

    /// The surface the card draws on: the panel while it is lit, the window otherwise. The fills of its content (the rows' pills, portrait discs and badges, health
    /// bar wells) take their greys from it, so they keep their step above the raised background.
    private var surface: SurfaceLevel { DashboardLook.groupSurface(isLit: groupLit) }

    /// The master's look: the fill belongs to its row (`DashboardLook.masterRow`), the outline (the cursor's, or the pointer's over the card's own part) to the card.
    private var masterLook: RowLook {
        DashboardLook.row(isCursor: cursorRow == group.id, isShown: shownRow == group.id, areaFocused: areaFocused)
            .underPointer(hoveredRow == group.id || (overCard && !overWorkers && !overColumn))
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.group.drawsSameAs(rhs.group)
            && lhs.cursorRow == rhs.cursorRow
            && lhs.shownRow == rhs.shownRow
            && lhs.groupLit == rhs.groupLit
            && lhs.areaFocused == rhs.areaFocused
            && lhs.listWidth == rhs.listWidth
            && lhs.cardContent == rhs.cardContent
            && lhs.cardForm == rhs.cardForm
            && lhs.hoveredRow == rhs.hoveredRow
            && lhs.topGap == rhs.topGap
    }

    var body: some View {
        let columns = DashboardGroupColumns(
            group: group, columnShown: DashboardPageGeometry.groupColumnShown(listWidth: Double(listWidth)), shown: cardContent, form: cardForm
        )
        let entries = group.entries
        VStack(alignment: .leading, spacing: 0) {
            rowView(entries[0], columns: columns, flushBottom: !columns.hasLower)
            if columns.hasLower {
                lower(columns, entries: entries)
            }
        }
        .environment(\.surfaceLevel, surface)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .onHover { overCard = $0 }
        .background { DashboardGroupPanel(isLit: groupLit) }
        .overlay {
            if let outline = masterLook.outline {
                RoundedRectangle(cornerRadius: DashboardLayout.groupRadius)
                    .strokeBorder(outline.color.swiftUI, lineWidth: Token.Size.divider)
                    .allowsHitTesting(false)
            }
        }
        .background {
            if let scroller {
                DashboardRowProbe(rowID: group.id, scroller: scroller, isGroup: true)
            }
        }
        .padding(.top, topGap)
    }

    /// The right column's data.
    private func side(_ columns: DashboardGroupColumns) -> DashboardGroupSide {
        DashboardGroupSide(
            group: group, columns: columns, hoveredMore: hoveredMore, onOpenPullRequest: onOpenPullRequest, onOpenArtifact: onOpenArtifact,
            onShowArtifacts: onShowArtifacts, onHover: { overColumn = $0 }
        )
    }

    private func rowView(_ entry: DashboardRowEntry, columns: DashboardGroupColumns, flushBottom: Bool) -> some View {
        DashboardRowView(
            entry: entry,
            isCursor: entry.id == cursorRow && entry.id != group.id,
            isShown: entry.id == shownRow,
            areaFocused: areaFocused,
            listWidth: listWidth,
            cardContent: cardContent,
            form: cardForm,
            flushBottom: flushBottom,
            surface: surface,
            previewHovered: entry.id == hoveredRow,
            scroller: scroller,
            onClick: onClick,
            onEditSession: onEditSession
        )
        .equatable()
    }

    /// Under the master: the left column, then the right one.
    @ViewBuilder
    private func lower(_ columns: DashboardGroupColumns, entries: [DashboardRowEntry]) -> some View {
        if cardForm.isCollapsed {
            collapsedLower(columns, entries: entries)
        } else {
            expandedLower(columns, entries: entries)
        }
    }

    private func expandedLower(_ columns: DashboardGroupColumns, entries: [DashboardRowEntry]) -> some View {
        HStack(alignment: .top, spacing: DashboardLayout.groupColumnGap) {
            left(columns, entries: entries)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            if columns.hasRight {
                right(columns)
            } else if columns.reservesColumnRoom {
                // Nothing to list, but the workers' rows still stop where they do beside a column: the room stays empty.
                Color.clear.frame(width: DashboardLayout.groupColumnWidth, height: 0)
            }
        }
        .padding(.trailing, columns.hasColumnRoom ? DashboardLayout.rowPadding : 0)
    }

    /// The workers' frames, `workerInset` in from the card's edge (and the room under the last), or the artifacts when there are no workers. The side that
    /// meets the right column has no padding: the column gap is the room between them.
    @ViewBuilder
    private func left(_ columns: DashboardGroupColumns, entries: [DashboardRowEntry]) -> some View {
        switch columns.left {
        case .workers:
            VStack(alignment: .leading, spacing: 0) {
                ForEach(entries.dropFirst()) { entry in
                    rowView(entry, columns: columns, flushBottom: false)
                        .transition(.opacity)
                }
            }
            .onHover { overWorkers = $0 }
            .padding(.leading, DashboardLayout.workerInset)
            .padding(.trailing, columns.hasColumnRoom ? 0 : DashboardLayout.workerInset)
            .padding(.bottom, DashboardLayout.workerInset)
        case .artifacts:
            artifactGrid(Array(group.artifacts.prefix(columns.shownArtifacts)), columns: columns)
                .onHover { overWorkers = $0 }
                .padding(.leading, DashboardLayout.rowPadding)
                .padding(.trailing, columns.hasRight ? 0 : DashboardLayout.rowPadding)
                .padding(.bottom, DashboardLayout.rowPadding)
        case .pullRequests:
            pullRequestGrid
                .onHover { overWorkers = $0 }
                .padding(.horizontal, DashboardLayout.rowPadding)
                .padding(.bottom, DashboardLayout.rowPadding)
        case .nothing:
            Color.clear.frame(height: 0)
        }
    }

    /// The pull requests of a card with no workers and no artifacts: up to two equal columns across the card's width (one per line, so a single one spans it), filled row by row (the artifacts' grid).
    private var pullRequestGrid: some View {
        let area = DashboardPageGeometry.pullRequestGridWidth(listWidth: Double(listWidth))
        let lines = group.pullRequestColumn.lines
        let gridColumns = DashboardArtifactGrid.columns(count: lines.count, maxColumns: DashboardArtifactGrid.pullRequestColumns)
        let cellWidth = CGFloat(DashboardArtifactGrid.cellWidth(areaWidth: area, columns: gridColumns))
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(DashboardArtifactGrid.rows(count: lines.count, columns: gridColumns), id: \.self) { indexes in
                HStack(alignment: .top, spacing: DashboardLayout.groupArtifactCellGap) {
                    ForEach(indexes, id: \.self) { index in
                        DashboardPullRequestLineView(line: lines[index], onOpen: onOpenPullRequest)
                            .frame(width: cellWidth)
                            .transition(.opacity)
                    }
                }
            }
        }
        .frame(width: CGFloat(area), alignment: .topLeading)
    }

    /// The pull requests, then the artifacts under them when the workers hold the left column.
    private func right(_ columns: DashboardGroupColumns) -> some View {
        DashboardGroupRightColumn(side: side(columns))
            .padding(.bottom, DashboardLayout.rowPadding)
    }

    /// A collapsed card under its master: the workers as items in up to three columns, filled row by row, and after their room the right column, to the card's right edge. The
    /// column's left edge is the same with one worker or none.
    private func collapsedLower(_ columns: DashboardGroupColumns, entries: [DashboardRowEntry]) -> some View {
        let workers = Array(entries.dropFirst())
        // The list's answer, not the card's: a card with nothing for the column keeps the same workers' columns as its neighbours.
        let perRow = DashboardCollapsedItems.columns(
            listWidth: Double(listWidth),
            besideColumn: DashboardPageGeometry.groupColumnShown(listWidth: Double(listWidth))
                && (cardContent.contains(.pullRequests) || cardContent.contains(.artifacts))
        )
        return HStack(alignment: .top, spacing: 0) {
            collapsedItems(workers, perRow: perRow, columns: columns)
                .onHover { overWorkers = $0 }
                .padding(.leading, DashboardLayout.itemsInset)
                .padding(.bottom, workers.isEmpty ? 0 : DashboardLayout.workerInset)
                .frame(width: columns.hasRight ? CGFloat(DashboardCollapsedItems.sideColumnX(columns: perRow)) : nil, alignment: .topLeading)
            if columns.hasRight {
                collapsedRight(columns, width: CGFloat(DashboardCollapsedItems.sideColumnWidth(listWidth: Double(listWidth), columns: perRow)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    /// The items' rows, `perRow` to a row, with no room between two across or down.
    private func collapsedItems(_ workers: [DashboardRowEntry], perRow: Int, columns: DashboardGroupColumns) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(DashboardCollapsedItems.rows(count: workers.count, columns: perRow), id: \.self) { indexes in
                HStack(alignment: .top, spacing: 0) {
                    ForEach(indexes, id: \.self) { index in
                        rowView(workers[index], columns: columns, flushBottom: false)
                            .transition(.opacity)
                    }
                }
            }
        }
    }

    /// The right column of a collapsed card, its first line centred where the design centres it beside the first workers. Its artifact lines drop the project and date where the title would lose its floor.
    private func collapsedRight(_ columns: DashboardGroupColumns, width: CGFloat) -> some View {
        var side = side(columns)
        side.width = width
        let shown = Array(group.artifacts.prefix(columns.shownArtifacts))
        side.showsArtifactMeta = DashboardArtifactGrid.showsMeta(cellWidth: Double(width), metaWidth: Double(Self.metaWidth(of: shown)))
        return DashboardGroupRightColumn(side: side)
            .padding(.top, DashboardLayout.svgSideColumnTop)
            .padding(.bottom, DashboardLayout.rowPadding)
    }

    /// The `+N`, with the look of an artifact cell or line, when the group has more artifacts than the card holds.
    private func moreCell(_ columns: DashboardGroupColumns) -> some View {
        DashboardGroupMoreCell(side: side(columns))
    }

    /// The card's artifacts when no workers stand in the left column: the newest `shownArtifacts`, then the `+N` as the last cell when there are more (`DashboardGroupColumns`). Up to four cells to a row (two beside the pull request column; one per cell when there are fewer), the `+N` the last. Every artifact cell of the card shows its project and date, or none does: whether the widest pair fits a cell
    /// beside the title's floor.
    private func artifactGrid(_ shown: [DashboardPaneArtifact], columns: DashboardGroupColumns) -> some View {
        let area = DashboardPageGeometry.artifactGridWidth(listWidth: Double(listWidth), hasRightColumn: columns.hasRight)
        let cellWidth = CGFloat(DashboardArtifactGrid.cellWidth(areaWidth: area, columns: columns.artifactGridColumns))
        let showsMeta = DashboardArtifactGrid.showsMeta(cellWidth: Double(cellWidth), metaWidth: Double(Self.metaWidth(of: shown)))
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(DashboardArtifactGrid.rows(count: columns.artifactCells, columns: columns.artifactGridColumns), id: \.self) { indexes in
                HStack(alignment: .top, spacing: DashboardLayout.groupArtifactCellGap) {
                    ForEach(indexes, id: \.self) { index in
                        Group {
                            if index < shown.count {
                                DashboardArtifactRow(row: shown[index], onOpen: onOpenArtifact, shape: .group, showsMeta: showsMeta)
                            } else {
                                moreCell(columns)
                            }
                        }
                        .frame(width: cellWidth)
                        // `BaselineText` moves its view's `.top` guide to the text's baseline; the row aligns its cells by their real tops.
                        .alignmentGuide(.top) { _ in 0 }
                        .transition(.opacity)
                    }
                }
            }
        }
        .frame(width: CGFloat(area), alignment: .topLeading)
    }

    /// The widest of the artifacts' project and date pairs as a line draws them: the project, the gap and the date.
    private static func metaWidth(of artifacts: [DashboardPaneArtifact]) -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [.font: WatcherRowStyle.dashboard.font]
        return artifacts.map { artifact in
            (artifact.projectName as NSString).size(withAttributes: attributes).width + CGFloat(DashboardPageGeometry.groupLineItemGap)
                + (artifact.date as NSString).size(withAttributes: attributes).width
        }.max() ?? 0
    }
}
