import QuestmasterCore
import SwiftUI

/// What a group's right column draws and what its clicks do: the group, how `DashboardGroupColumns` laid it out, and the callbacks. `Equatable` for the master's row, which draws
/// the column beside its message in a collapsed card (`DashboardRowView.side`): it compares what the column draws (`DashboardGroup.drawsSameAs`, the layout and the `+N`'s preview
/// hover) and never the callbacks.
struct DashboardGroupSide: Equatable {
    let group: DashboardGroup
    let columns: DashboardGroupColumns
    var hoveredMore = false
    var onOpenPullRequest: (URL) -> Void = { _ in }
    var onOpenArtifact: (String) -> Void = { _ in }
    var onShowArtifacts: (String) -> Void = { _ in }
    /// The pointer is over the column: the master's card outline stays off it (`DashboardGroupView`).
    var onHover: (Bool) -> Void = { _ in }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.group.drawsSameAs(rhs.group) && lhs.columns == rhs.columns && lhs.hoveredMore == rhs.hoveredMore
    }
}

/// The group's right column (`DashboardGroupView`, and the master's row of a collapsed card): its pull requests, then its artifacts as lines (the newest `shownArtifacts`, then
/// the `+N` as the last line when there are more), `groupColumnSectionGap` apart, `groupColumnWidth` wide. The lines are no stops of the cursor and take their own clicks.
struct DashboardGroupRightColumn: View {
    let side: DashboardGroupSide

    var body: some View {
        VStack(alignment: .leading, spacing: DashboardLayout.groupColumnSectionGap) {
            if side.columns.rightPullRequests {
                DashboardPullRequestColumnView(column: side.group.pullRequestColumn, onOpen: side.onOpenPullRequest)
            }
            if side.columns.rightArtifacts {
                artifactColumn
                    .frame(width: DashboardLayout.groupColumnWidth, alignment: .topLeading)
            }
        }
        .frame(width: DashboardLayout.groupColumnWidth, alignment: .topLeading)
        .onHover(perform: side.onHover)
    }

    /// The artifact lines in one column, the `+N` the last.
    private var artifactColumn: some View {
        let shown = Array(side.group.artifacts.prefix(side.columns.shownArtifacts))
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(shown) { artifact in
                DashboardArtifactRow(row: artifact, onOpen: side.onOpenArtifact, shape: .group)
                    .transition(.opacity)
            }
            DashboardGroupMoreCell(side: side)
        }
    }
}

/// The `+N`, with the look of an artifact cell or line, when the group has more artifacts than the card holds.
struct DashboardGroupMoreCell: View {
    let side: DashboardGroupSide

    var body: some View {
        if side.columns.hiddenArtifacts > 0 {
            DashboardMoreArtifacts(
                hidden: side.columns.hiddenArtifacts, onShow: { side.onShowArtifacts(side.group.id) }, shape: .line, previewHovered: side.hoveredMore
            )
            .transition(.opacity)
        }
    }
}
