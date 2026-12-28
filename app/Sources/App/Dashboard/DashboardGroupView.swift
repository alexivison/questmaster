import AppKit
import QuestmasterCore
import SwiftUI

/// One master's group as the list draws it, a card (the v2 designs, 2026-12-23): the master's row over the card's whole width, under it the section of the
/// group's pull requests and artifacts across the card (decided 2026-12-28; `DashboardGroupSection` decides what stands in its two columns), one section for the
/// whole group, no owner mark on its lines, then the workers at the card's width. **Expanded** (`DashboardCardForm`) draws each worker as a row with its log
/// lines, **collapsed** as compact items, as many to a row as fit (`DashboardCollapsedItems`). A list too narrow for the section drops it (the rows count the
/// pull requests as chips instead).
///
/// A master's hover and cursor outline wrap the whole card, in the row outline's stroke and colour at the panel's radius. The pointer lights it over the master's
/// own part and the card's free room, not over a worker's frame or a line of the section (those keep their own hover and click). A worker's outline stays on its row.
///
/// The card is a plain stack of the master's row, the section and the workers' rows, so a row's frame, its hover outline and its cursor outline are the row's
/// own, and the group's panel is one background under all of it, lit while the pane shows a session of the group. The lines of the section are no stops of the
/// cursor (j/k walk the sessions only), and a click on one opens its pull request or artifact.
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
    /// A click on the card's `+N` (the last cell of its artifacts), with the card's master: the right column's Artifacts panel opens on the group's artifacts, the master shown.
    var onShowArtifacts: (String) -> Void = { _ in }

    /// The pointer is over the card, over the workers' frames, or over the lines of either column of the section; the master's outline lights over the card alone.
    @State private var overCard = false
    @State private var overWorkers = false
    @State private var overLeftLines = false
    @State private var overRightLines = false

    /// The surface the card draws on: the panel while it is lit, the window otherwise. The fills of its content (the rows' pills, portrait discs and badges, health
    /// bar wells) take their greys from it, so they keep their step above the raised background.
    private var surface: SurfaceLevel { DashboardLook.groupSurface(isLit: groupLit) }

    /// The master's look: the fill belongs to its row (`DashboardLook.masterRow`), the outline (the cursor's, or the pointer's over the card's own part) to the card.
    private var masterLook: RowLook {
        DashboardLook.row(isCursor: cursorRow == group.id, isShown: shownRow == group.id, areaFocused: areaFocused)
            .underPointer(overCard && !overWorkers && !overLeftLines && !overRightLines)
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
            && lhs.topGap == rhs.topGap
    }

    var body: some View {
        let section = DashboardGroupSection(
            group: group, sectionShown: DashboardPageGeometry.groupSectionShown(listWidth: Double(listWidth)), shown: cardContent
        )
        let entries = group.entries
        VStack(alignment: .leading, spacing: 0) {
            rowView(entries[0], flushBottom: !section.hasLower)
            if section.hasLower {
                lower(section, workers: Array(entries.dropFirst()))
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
            pause: group.pauseOptions(for: entry.id),
            scroller: scroller,
            onClick: onClick,
            onRowMenu: onRowMenu
        )
        .equatable()
    }

    /// Under the master: the section, then the workers at the card's width.
    private func lower(_ section: DashboardGroupSection, workers entries: [DashboardRowEntry]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if section.hasLines {
                columns(section)
            }
            if !entries.isEmpty {
                workers(entries)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    /// The section: the pull requests and artifacts in two equal columns inside the card's padding. Its artifact lines drop the project and date where the
    /// title would lose its floor.
    private func columns(_ section: DashboardGroupSection) -> some View {
        let lineWidth = section.artifactLineWidth(listWidth: Double(listWidth))
        let listed = Array(group.artifacts.prefix(section.shownArtifacts))
        let content = DashboardGroupSectionContent(
            group: group, section: section, columnWidth: CGFloat(DashboardPageGeometry.groupSectionColumnWidth(listWidth: Double(listWidth))),
            showsArtifactMeta: DashboardArtifactLine.showsMeta(lineWidth: lineWidth, metaWidth: Double(metaWidth(of: listed))),
            onOpenPullRequest: onOpenPullRequest, onPullRequestMenu: onPullRequestMenu, onOpenArtifact: onOpenArtifact,
            onArtifactMenu: onArtifactMenu, onShowArtifacts: onShowArtifacts
        )
        return HStack(alignment: .top, spacing: DashboardLayout.sectionColumnGap) {
            DashboardGroupSectionColumn(content: content, lines: section.left, isLeft: true)
                .onHover { overLeftLines = $0 }
            DashboardGroupSectionColumn(content: content, lines: section.right, isLeft: false)
                .onHover { overRightLines = $0 }
        }
        .padding(.top, cardForm.isCollapsed ? DashboardLayout.collapsedSectionTop : 0)
        .padding(.horizontal, DashboardLayout.rowPadding)
        .padding(.bottom, DashboardLayout.rowPadding)
    }

    /// The workers' rows, `workerIndent` in from the card's edge and with `workerInset` at the right and under the last; or, collapsed, their items.
    @ViewBuilder
    private func workers(_ workers: [DashboardRowEntry]) -> some View {
        if cardForm.isCollapsed {
            collapsedItems(workers)
                .onHover { overWorkers = $0 }
                .padding(.leading, DashboardLayout.itemsInset)
                .padding(.bottom, DashboardLayout.collapsedBottomInset)
        } else {
            expandedRows(workers)
                .onHover { overWorkers = $0 }
                .padding(.leading, DashboardLayout.workerIndent)
                .padding(.trailing, DashboardLayout.workerInset)
                .padding(.bottom, DashboardLayout.workerInset)
        }
    }

    /// The expanded workers' rows, side by side in as many columns as fit (`DashboardExpandedWorkers`), filled row by row.
    private func expandedRows(_ workers: [DashboardRowEntry]) -> some View {
        let perRow = DashboardExpandedWorkers.columns(listWidth: Double(listWidth), count: workers.count)
        let width = CGFloat(DashboardExpandedWorkers.rowWidth(listWidth: Double(listWidth), count: workers.count))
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
    private func collapsedItems(_ workers: [DashboardRowEntry]) -> some View {
        let perRow = DashboardCollapsedItems.columns(listWidth: Double(listWidth))
        let width = CGFloat(DashboardCollapsedItems.frameWidth(listWidth: Double(listWidth)))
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

    /// The widest of the artifacts' metas as a line draws them: the date, after the project and the gap for a line that names its project.
    private func metaWidth(of artifacts: [DashboardPaneArtifact]) -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [.font: WatcherRowStyle.dashboard.font]
        return artifacts.map { artifact in
            let project = group.namesProject(of: artifact)
                ? (artifact.projectName as NSString).size(withAttributes: attributes).width + CGFloat(DashboardPageGeometry.groupLineItemGap)
                : 0
            return project + (artifact.date as NSString).size(withAttributes: attributes).width
        }.max() ?? 0
    }
}
