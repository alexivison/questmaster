import QuestmasterCore
import SwiftUI

/// What a group's right column draws and what its clicks do: the group, how `DashboardGroupColumns` laid it out, how wide it is, and the callbacks.
struct DashboardGroupSide {
    let group: DashboardGroup
    let columns: DashboardGroupColumns
    /// What the workers' columns leave (`DashboardSideColumn.width`).
    let width: CGFloat
    /// Whether the artifact lines show their project and date: a narrow column drops them to keep the title (`DashboardArtifactLine.showsMeta`).
    let showsArtifactMeta: Bool
    var hoveredMore = false
    var onOpenPullRequest: (URL) -> Void = { _ in }
    var onPullRequestMenu: (PullRequestMenuAction, String, URL?) -> Void = { _, _, _ in }
    var onOpenArtifact: (String) -> Void = { _ in }
    var onArtifactMenu: (ArtifactMenuAction, String) -> Void = { _, _ in }
    var onShowArtifacts: (String) -> Void = { _ in }
    /// The pointer is over the column: the master's card outline stays off it (`DashboardGroupView`).
    var onHover: (Bool) -> Void = { _ in }
}

/// The group's right column (`DashboardGroupView`): its pull requests, then its artifacts as lines (the newest `shownArtifacts`, then the `+N` as the last line when there are
/// more), `groupColumnSectionGap` apart, `DashboardGroupSide.width` wide. The lines are no stops of the cursor and take their own clicks.
struct DashboardGroupRightColumn: View {
    let side: DashboardGroupSide

    var body: some View {
        VStack(alignment: .leading, spacing: DashboardLayout.groupColumnSectionGap) {
            if side.columns.rightPullRequests {
                DashboardPullRequestColumnView(
                    column: side.group.pullRequestColumn, width: side.width, onOpen: side.onOpenPullRequest, onMenu: side.onPullRequestMenu
                )
            }
            if side.columns.rightArtifacts {
                artifactColumn
                    .frame(width: side.width, alignment: .topLeading)
            }
        }
        .frame(width: side.width, alignment: .topLeading)
        .onHover(perform: side.onHover)
    }

    /// The artifact lines in one column, the `+N` the last.
    private var artifactColumn: some View {
        let shown = Array(side.group.artifacts.prefix(side.columns.shownArtifacts))
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(shown) { artifact in
                DashboardArtifactRow(row: artifact, onOpen: side.onOpenArtifact, onMenu: side.onArtifactMenu, shape: .group, showsMeta: side.showsArtifactMeta)
                    .transition(.opacity)
            }
            DashboardGroupMoreCell(side: side)
        }
    }
}

/// The `+N`, with the look of an artifact line, when the group has more artifacts than the card holds.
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
