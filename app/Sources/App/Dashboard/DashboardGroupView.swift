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
struct DashboardGroupView: View, Equatable {
    let group: DashboardGroup
    /// The cursor's row and the pane's shown one, each only when it is in this group, so a key move redraws the two groups it leaves and lands on.
    let cursorRow: String?
    let shownRow: String?
    /// The group takes the panel surface (`DashboardLook.groupIsLit`): the session the pane shows is in it.
    let groupLit: Bool
    let areaFocused: Bool
    let listWidth: CGFloat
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

    /// The pointer is over the card, over the workers' frames, or over the right column's lines; the master's outline lights over the card alone.
    @State private var overCard = false
    @State private var overWorkers = false
    @State private var overColumn = false

    /// The master's look: the fill belongs to its row, the outline (the cursor's, or the pointer's over the card's own part) to the card.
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
            && lhs.hoveredRow == rhs.hoveredRow
            && lhs.topGap == rhs.topGap
    }

    var body: some View {
        let columns = DashboardGroupColumns(group: group, columnShown: DashboardPageGeometry.groupColumnShown(listWidth: Double(listWidth)))
        let entries = group.entries
        VStack(alignment: .leading, spacing: 0) {
            rowView(entries[0], columns: columns, flushBottom: !columns.hasLower)
            if columns.hasLower {
                lower(columns, entries: entries)
            }
        }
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

    private func rowView(_ entry: DashboardRowEntry, columns: DashboardGroupColumns, flushBottom: Bool) -> some View {
        DashboardRowView(
            entry: entry,
            isCursor: entry.id == cursorRow && entry.id != group.id,
            isShown: entry.id == shownRow,
            areaFocused: areaFocused,
            listWidth: listWidth,
            columnPresent: columns.hasRight,
            flushBottom: flushBottom,
            previewHovered: entry.id == hoveredRow,
            scroller: scroller,
            onClick: onClick,
            onEditSession: onEditSession
        )
        .equatable()
    }

    /// Under the master: the left column, then the right one at the card's right edge, `groupColumnGap` apart.
    private func lower(_ columns: DashboardGroupColumns, entries: [DashboardRowEntry]) -> some View {
        HStack(alignment: .top, spacing: DashboardLayout.groupColumnGap) {
            left(columns, entries: entries)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            if columns.hasRight {
                right(columns)
            }
        }
        .padding(.trailing, columns.hasRight ? DashboardLayout.rowPadding : 0)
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
            .padding(.trailing, columns.hasRight ? 0 : DashboardLayout.workerInset)
            .padding(.bottom, DashboardLayout.workerInset)
        case .artifacts:
            artifactLines
                .onHover { overWorkers = $0 }
                .padding(.leading, DashboardLayout.rowPadding)
                .padding(.trailing, columns.hasRight ? 0 : DashboardLayout.rowPadding)
                .padding(.bottom, DashboardLayout.rowPadding)
        case .nothing:
            Color.clear.frame(height: 0)
        }
    }

    /// The pull requests, then the artifacts under them when the workers hold the left column.
    private func right(_ columns: DashboardGroupColumns) -> some View {
        VStack(alignment: .leading, spacing: DashboardLayout.groupColumnSectionGap) {
            if columns.rightPullRequests {
                DashboardPullRequestColumnView(column: group.pullRequestColumn, onOpen: onOpenPullRequest)
            }
            if columns.rightArtifacts {
                artifactLines
                    .frame(width: DashboardLayout.groupColumnWidth, alignment: .topLeading)
            }
        }
        .frame(width: DashboardLayout.groupColumnWidth, alignment: .topLeading)
        .onHover { overColumn = $0 }
        .padding(.bottom, DashboardLayout.rowPadding)
    }

    private var artifactLines: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(group.artifacts) { artifact in
                DashboardArtifactRow(row: artifact, onOpen: onOpenArtifact, shape: .group)
                    .transition(.opacity)
            }
        }
    }
}
