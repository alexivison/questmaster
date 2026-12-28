import AppKit
import QuestmasterCore
import SwiftUI

/// The detail pane: the session under the keyboard cursor. Its plate (portrait, project, id, title with the turn's time, health bar) and a line
/// with the age and the model pill (a worker's also its state) stay at the top; under them the pull requests (a master's: every one of its group,
/// each tagged with its session) and then a master's chat or a worker's Worker Log scroll together. The pane follows the cursor, never the pointer, and scrolls under its keys (`scroll`).
struct DashboardPaneView: View {
    let pane: DashboardPane?
    /// The figure in the message field reads the tracker's rows from it, and nothing else of the pane does.
    let store: DashboardStore
    /// The pane has the keys: its frame lifts one step, as a focused dock panel's does.
    let hasKeys: Bool
    /// The scroll the pane's keys last asked for (`DashboardNavigator.paneScroll`), the Log's own (`logScroll`), and the stop the cursor last moved onto
    /// (`paneReveal`).
    var scroll: DashboardPaneScroll?
    var logScroll: DashboardPaneScroll?
    var reveal: DashboardPaneReveal?
    /// The pane's cursor (`DashboardNavigator.paneCursor`), drawn while the pane has the keys (`hasKeys`).
    var cursor: DashboardPaneStop?
    /// The message field at the pane's foot.
    let compose: DashboardComposeBinding
    let onOpenPullRequest: (URL) -> Void
    /// An item of a pull request row's context menu, with its key and page.
    var onPullRequestMenu: (PullRequestMenuAction, String, URL?) -> Void = { _, _, _ in }
    /// A click on an artifact of the Artifacts section: the right column's Artifacts panel opens it in its viewer.
    var onOpenArtifact: (String) -> Void = { _ in }
    /// An item of an artifact row's context menu.
    var onArtifactMenu: (ArtifactMenuAction, String) -> Void = { _, _ in }
    /// A click on the Artifacts section's `+N`: the Artifacts panel opens on the list of the shown session's artifacts.
    var onShowArtifacts: (String) -> Void = { _ in }
    /// The right column's width (`DashboardPagePlan.columnWidth`).
    var width = DashboardLayout.paneWidth
    @Environment(\.displayScale) private var displayScale
    /// Where the stops stand in the scrolling column, for bringing the cursor's into view.
    @State private var stopFrames = DashboardPaneStopFrames()

    /// The cursor is on `stop` and the pane has the keys.
    private func isCursor(_ stop: DashboardPaneStop) -> Bool {
        hasKeys && cursor == stop
    }

    var body: some View {
        Group {
            if let pane {
                VStack(alignment: .leading, spacing: DashboardLayout.paneSpacing) {
                    plate(pane)
                    stateLine(pane)
                    DashboardPaneFoot {
                        // The scroll area's height is read once and handed to the column, which fits the chat to it.
                        GeometryReader { proxy in
                            ListScrollView(fadesTopWhileScrolled: true) {
                                column(pane, viewportHeight: proxy.size.height)
                                    .frame(maxWidth: .infinity, alignment: .topLeading)
                                    .paneStopSpace(stopFrames)
                                    .background(DashboardPaneScroller(request: scroll, reveal: reveal, frames: stopFrames))
                            }
                        }
                        // Another selection starts at the top.
                        .id(pane.entry.id)
                        DashboardComposeView(
                            sessionID: pane.entry.id, chatShowsOutcome: pane.showsChat, binding: compose,
                            figure: DashboardComposeFigure(
                                store: store,
                                slot: DashboardFigureLibrary.slot(for: TrackerAvatarLibrary.catalog.art(for: pane.row.drawn.portrait), displayScale: displayScale)
                            ),
                            fieldHeight: DashboardFigureLibrary.fieldHeight(displayScale: displayScale),
                            isCursor: isCursor(.compose)
                        )
                    }
                }
                .padding(DashboardLayout.paneInset)
            } else if store.connection.awaitsFirstTracker {
                // The frame alone while the sessions are still coming.
                Color.clear
            } else {
                EmptyState()
            }
        }
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .top)
        .scoopedPanel(border: OutlineLook.frame(focused: hasKeys).border.color)
    }

    @ViewBuilder
    private func plate(_ pane: DashboardPane) -> some View {
        if pane.isMaster {
            // The portrait stands on the content's left edge; the badge hangs outside it.
            DashboardMasterPlate(drawn: pane.row.drawn, projectName: pane.entry.projectName, width: DashboardLayout.paneContentWidth)
                .frame(width: DashboardLayout.paneContentWidth, alignment: .leading)
        } else {
            DashboardWorkerPlate(drawn: pane.row.drawn, width: DashboardLayout.paneContentWidth)
            .frame(width: DashboardLayout.paneContentWidth, alignment: .leading)
        }
    }

    /// The clock, the state (a worker's only: a master's state shows through its ring) and, at the right, the model pill. When model and effort do
    /// not fit beside the clock and state the pill drops to its own line under them, right-aligned; only there may the model's middle be cut.
    private func stateLine(_ pane: DashboardPane) -> some View {
        let clockAndState = HStack(spacing: Space.item) {
            if let created = pane.row.drawn.createdAt {
                DashboardAgePill(createdAt: created, font: AppFonts.dashboardItem)
            }
            if !pane.isMaster {
                DashboardStateTag(clock: pane.row.drawn.clock, status: pane.row.drawn.statusStyle, timeColor: AppPalette.muted, font: AppFonts.dashboardItem)
            }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.item) {
                clockAndState
                Spacer(minLength: 0)
                if !pane.row.runtimeLabel.isEmpty {
                    DashboardModelPill(parts: pane.row.runtime, font: AppFonts.dashboardItem).fixedSize()
                }
            }
            .frame(height: DashboardLayout.pillHeight)
            VStack(alignment: .leading, spacing: DashboardLayout.partSpacing) {
                clockAndState.frame(height: DashboardLayout.pillHeight)
                DashboardModelPill(parts: pane.row.runtime, font: AppFonts.dashboardItem)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    /// The scrolling column (`DashboardPaneColumn`): the Pull Requests and the Artifacts at the top, then the Log, which takes the rest of the
    /// scroll area down to the message field. The Log's body is one view for every phase (`DashboardPaneLog`): its entries stand at its foot.
    @ViewBuilder
    private func column(_ pane: DashboardPane, viewportHeight: CGFloat) -> some View {
        DashboardPaneColumn(viewportHeight: viewportHeight) {
            pullRequestSection(pane)
            artifactSection(pane)
            logHeader(pane)
            DashboardPaneLog(content: logContent(pane), scroll: logScroll)
                .columnRole(.logBody)
        }
    }

    /// A master with no conversation yet shows its latest message under that title, with its time; everything else is the Log.
    private func logHeader(_ pane: DashboardPane) -> some View {
        if pane.logPhase == .ready, case .message(let message?) = pane.body {
            return DashboardSectionHeader(title: "Latest Message", trailing: message.time.isEmpty ? nil : message.time).columnRole(.logHeader)
        }
        return DashboardSectionHeader(title: "Log").columnRole(.logHeader)
    }

    private func logContent(_ pane: DashboardPane) -> DashboardLogContent {
        guard pane.logPhase == .ready else {
            // The master's conversation is still on its way: the Log is a ghost, not built.
            return .skeleton(isChat: pane.isMaster)
        }
        switch pane.body {
        case .conversation(let chat): return .chat(items: chat.items, portrait: pane.row.drawn.portrait)
        case .workerLog(let lines): return lines.isEmpty ? .empty : .workerLines(lines)
        case .message(let message): return message.map(DashboardLogContent.message) ?? .empty
        }
    }

    @ViewBuilder
    private func artifactSection(_ pane: DashboardPane) -> some View {
        if !pane.artifacts.isEmpty {
            VStack(alignment: .leading, spacing: DashboardLayout.artifactHeaderGap) {
                DashboardSectionHeader(title: "Artifacts", trailing: "\(pane.artifacts.total)") {
                    if pane.artifacts.hidden > 0 {
                        DashboardMoreArtifacts(
                            hidden: pane.artifacts.hidden, onShow: { onShowArtifacts(pane.entry.id) },
                            isCursor: isCursor(.moreArtifacts)
                        )
                        .paneStop(.moreArtifacts)
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(pane.artifacts.rows) { row in
                        DashboardArtifactRow(row: row, onOpen: onOpenArtifact, onMenu: onArtifactMenu, isCursor: isCursor(.artifact(row.id)))
                            .paneStop(.artifact(row.id))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func pullRequestSection(_ pane: DashboardPane) -> some View {
        if pane.pullRequestCount > 0 {
            VStack(alignment: .leading, spacing: DashboardLayout.svgSectionHeaderGap) {
                DashboardSectionHeader(title: "Pull Requests", trailing: "\(pane.pullRequestCount)")
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(pane.pullRequests, id: \.pullRequest.key) { pull in
                        WatcherRow(
                            row: pull,
                            look: pull.look(base: DashboardLook.paneItem(isCursor: isCursor(.pullRequest(pull.pullRequest.key)), areaFocused: true)),
                            horizontalInset: 0,
                            action: {
                                if let url = pull.url {
                                    onOpenPullRequest(url)
                                }
                            }
                        )
                        .contextMenu {
                            RowMenuItems(.pullRequest(hasPage: pull.url != nil)) { onPullRequestMenu($0, pull.pullRequest.key, pull.url) }
                        }
                        .paneStop(.pullRequest(pull.pullRequest.key))
                    }
                }
            }
        }
    }
}

/// The Log over the message field or the prompt box: the field takes its height and the Log the rest, and a box the pane has no room for
/// shrinks as `DashboardPromptSizing.footHeight` says.
private struct DashboardPaneFoot: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        let (log, foot) = (subviews[0], subviews[1])
        func footHeight(_ offered: CGFloat?) -> CGFloat {
            foot.sizeThatFits(ProposedViewSize(width: bounds.width, height: offered)).height
        }
        let spacing = DashboardLayout.paneSpacing
        let height = DashboardPromptSizing.footHeight(
            available: bounds.height - spacing, ideal: footHeight(nil), floor: footHeight(0),
            textKeep: DashboardLayout.promptMinTextHeight, logFloor: DashboardLayout.promptLogFloor
        )
        foot.place(
            at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading, proposal: ProposedViewSize(width: bounds.width, height: height)
        )
        log.place(
            at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: max(0, bounds.height - spacing - height))
        )
    }
}
