import QuestmasterCore
import SwiftUI

/// What a group's section draws and what its clicks do: the group, how `DashboardGroupSection` laid it out, how wide its columns are, and the callbacks.
struct DashboardGroupSectionContent {
    let group: DashboardGroup
    let section: DashboardGroupSection
    /// Each of the two columns' width (`DashboardPageGeometry.groupSectionColumnWidth`).
    let columnWidth: CGFloat
    /// Whether the artifact lines show their project and date: a narrow column drops them to keep the title (`DashboardArtifactLine.showsMeta`).
    let showsArtifactMeta: Bool
    var onOpenPullRequest: (URL) -> Void = { _ in }
    var onPullRequestMenu: (PullRequestMenuAction, String, URL?) -> Void = { _, _, _ in }
    var onOpenArtifact: (String) -> Void = { _ in }
    var onArtifactMenu: (ArtifactMenuAction, String) -> Void = { _, _ in }
    var onShowArtifacts: (String) -> Void = { _ in }
}

/// One of the two columns of a group's section (`DashboardGroupView`): its lines, one height each, so the two columns' rows line up. The lines are no stops
/// of the cursor and take their own clicks.
struct DashboardGroupSectionColumn: View {
    let content: DashboardGroupSectionContent
    let lines: [DashboardGroupSection.Line]
    let isLeft: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(content.section.items(lines, of: content.group)) { item in
                line(item)
                    .transition(.opacity)
            }
        }
        .frame(width: content.columnWidth, alignment: .topLeading)
    }

    @ViewBuilder
    private func line(_ item: DashboardSectionItem) -> some View {
        switch item {
        case .pullRequest(let pullRequest):
            DashboardPullRequestLineView(line: pullRequest, onOpen: content.onOpenPullRequest, onMenu: content.onPullRequestMenu)
        case .artifact(let artifact):
            DashboardArtifactRow(
                row: artifact, onOpen: content.onOpenArtifact, onMenu: content.onArtifactMenu,
                shape: .group(leadingPadding: CGFloat(DashboardGroupSection.artifactLeadingPadding(inLeftColumn: isLeft))),
                showsProject: content.group.namesProject(of: artifact), showsMeta: content.showsArtifactMeta
            )
        case .moreArtifacts(let hidden):
            DashboardMoreArtifacts(hidden: hidden, onShow: { content.onShowArtifacts(content.group.id) }, shape: .line)
        }
    }
}
