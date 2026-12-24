import AppKit
import QuestmasterCore
import SwiftUI

/// One master's group as the list draws it, a card (the v2 designs, 2026-12-23): the master's row over the card's whole width, then under it the workers at the left
/// and the group's pull requests and artifacts in a column at the right (`DashboardGroupColumns` decides what stands), one column for the whole group, no owner mark
/// on its lines, the pull requests first. **Expanded** (`DashboardCardForm`) draws each worker as a row with its log lines, **collapsed** as compact items, as many to
/// a row as fit (`DashboardCollapsedItems`); the column stands at one x in both (`DashboardSideColumn`), with or without workers beside it. A list too narrow for
/// the column drops it (the rows count the pull requests as chips instead).
///
/// A master's hover and cursor outline wrap the whole card, in the row outline's stroke and colour at the panel's radius. The pointer lights it over the master's
/// own part and the card's free room, not over a worker's frame or a line of the column (those keep their own hover and click). A worker's outline stays on its row.
///
/// The card is a plain stack of rows and the column, so a row's frame, its hover outline and its cursor outline are the row's own, and the group's
/// panel is one background under all of it, lit while the pane shows a session of the group. The card's height is the taller of the workers and the column: the
/// column grows the card when it is taller than the workers beside it. The lines of the right column are no stops of the cursor (j/k walk the sessions
/// only), and a click on one opens its pull request or artifact.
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
    var onRowMenu: (DashboardRowMenuAction, String) -> Void = { _, _ in }
    var onOpenPullRequest: (URL) -> Void = { _ in }
    var onPullRequestMenu: (PullRequestMenuAction, String, URL?) -> Void = { _, _, _ in }
    /// A click on an artifact line: the right column's Artifacts panel opens it, as for the pane's lines.
    var onOpenArtifact: (String) -> Void = { _ in }
    var onArtifactMenu: (ArtifactMenuAction, String) -> Void = { _, _ in }
    /// A click on the card's `+N` (its last cell or line), with the card's master: the right column's Artifacts panel opens on the group's artifacts, the master shown.
    var onShowArtifacts: (String) -> Void = { _ in }
    /// The `+N` drawn with the pointer over it, for the renders.
    var hoveredMore = false

    /// The pointer is over the card, over the workers' frames, or over the right column's lines; the master's outline lights over the card alone.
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
            group: group, columnShown: DashboardPageGeometry.groupColumnShown(listWidth: Double(listWidth)), shown: cardContent
        )
        let entries = group.entries
        VStack(alignment: .leading, spacing: 0) {
            rowView(entries[0], flushBottom: !columns.hasLower)
            if columns.hasLower {
                lower(columns, entries: entries)
                    .padding(.top, DashboardLayout.masterToLower)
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

    private func rowView(_ entry: DashboardRowEntry, flushBottom: Bool, itemWidth: CGFloat = 0) -> some View {
        DashboardRowView(
            entry: entry,
            isCursor: entry.id == cursorRow && entry.id != group.id,
            isShown: entry.id == shownRow,
            areaFocused: areaFocused,
            listWidth: listWidth,
            cardContent: cardContent,
            form: cardForm,
            itemWidth: itemWidth,
            flushBottom: flushBottom,
            surface: surface,
            previewHovered: entry.id == hoveredRow,
            scroller: scroller,
            onClick: onClick,
            onRowMenu: onRowMenu
        )
        .equatable()
    }

    /// Under the master: the workers, then the right column. The workers stop where the column starts; on a card with nothing for it they take the card's width.
    private func lower(_ columns: DashboardGroupColumns, entries: [DashboardRowEntry]) -> some View {
        HStack(alignment: .top, spacing: 0) {
            workers(Array(entries.dropFirst()), columns: columns)
                .frame(width: columns.hasRight ? CGFloat(DashboardSideColumn.x(listWidth: Double(listWidth))) : nil, alignment: .topLeading)
            if columns.hasRight {
                right(columns)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    /// The workers' rows, `workerIndent` in from the card's edge and with `workerInset` under the last; or, collapsed, their items.
    @ViewBuilder
    private func workers(_ workers: [DashboardRowEntry], columns: DashboardGroupColumns) -> some View {
        if workers.isEmpty {
            Color.clear.frame(height: 0)
        } else if cardForm.isCollapsed {
            collapsedItems(workers, columns: columns)
                .onHover { overWorkers = $0 }
                .padding(.leading, DashboardLayout.itemsInset)
                .padding(.bottom, DashboardLayout.collapsedBottomInset)
        } else {
            expandedRows(workers, columns: columns)
            .onHover { overWorkers = $0 }
            .padding(.leading, DashboardLayout.workerIndent)
            .padding(.trailing, columns.hasRight ? DashboardLayout.groupColumnGap : DashboardLayout.workerInset)
            .padding(.bottom, DashboardLayout.workerInset)
        }
    }

    /// The expanded workers' rows, side by side in as many columns as fit (`DashboardExpandedWorkers`), filled row by row.
    private func expandedRows(_ workers: [DashboardRowEntry], columns: DashboardGroupColumns) -> some View {
        let perRow = DashboardExpandedWorkers.columns(listWidth: Double(listWidth), besideColumn: columns.hasRight, count: workers.count)
        let width = CGFloat(DashboardExpandedWorkers.rowWidth(listWidth: Double(listWidth), besideColumn: columns.hasRight, count: workers.count))
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(DashboardCollapsedItems.rows(count: workers.count, columns: perRow), id: \.self) { indexes in
                HStack(alignment: .top, spacing: DashboardLayout.expandedWorkerGap) {
                    ForEach(indexes, id: \.self) { index in
                        rowView(workers[index], flushBottom: false)
                            .frame(width: width, alignment: .topLeading)
                            .transition(.opacity)
                    }
                }
            }
        }
    }

    /// The items' rows, sharing the room (`DashboardCollapsedItems.frameWidth`) and filled row by row, `collapsedItemGap` apart across and `collapsedItemRowGap` down.
    private func collapsedItems(_ workers: [DashboardRowEntry], columns: DashboardGroupColumns) -> some View {
        let perRow = DashboardCollapsedItems.columns(listWidth: Double(listWidth), besideColumn: columns.hasRight)
        let width = CGFloat(DashboardCollapsedItems.frameWidth(listWidth: Double(listWidth), besideColumn: columns.hasRight))
        return VStack(alignment: .leading, spacing: DashboardLayout.collapsedItemRowGap) {
            ForEach(DashboardCollapsedItems.rows(count: workers.count, columns: perRow), id: \.self) { indexes in
                HStack(alignment: .top, spacing: DashboardLayout.collapsedItemGap) {
                    ForEach(indexes, id: \.self) { index in
                        rowView(workers[index], flushBottom: false, itemWidth: width)
                            .transition(.opacity)
                    }
                }
            }
        }
    }

    /// The pull requests, then the artifacts, to the card's right edge. Its artifact lines drop the project and date where the title would lose its floor.
    private func right(_ columns: DashboardGroupColumns) -> some View {
        let width = DashboardSideColumn.width(listWidth: Double(listWidth))
        let shown = Array(group.artifacts.prefix(columns.shownArtifacts))
        let side = DashboardGroupSide(
            group: group, columns: columns, width: CGFloat(width),
            showsArtifactMeta: DashboardArtifactLine.showsMeta(lineWidth: width, metaWidth: Double(Self.metaWidth(of: shown))),
            hoveredMore: hoveredMore, onOpenPullRequest: onOpenPullRequest, onPullRequestMenu: onPullRequestMenu, onOpenArtifact: onOpenArtifact,
            onArtifactMenu: onArtifactMenu, onShowArtifacts: onShowArtifacts, onHover: { overColumn = $0 }
        )
        return DashboardGroupRightColumn(side: side)
            .padding(.top, cardForm.isCollapsed ? DashboardLayout.collapsedSideColumnTop : 0)
            .padding(.bottom, DashboardLayout.rowPadding)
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
