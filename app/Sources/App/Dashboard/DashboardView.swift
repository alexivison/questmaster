import AppKit
import QuestmasterCore
import SwiftUI

/// One session's row: its plate with the model pill under it, the state line over its text, and the pull requests it watches. A click
/// anywhere on it but a pull request jumps to the session.
struct DashboardRowView: View, Equatable {
    let row: DashboardRow
    let projectName: String
    let rendered: TrackerRenderedSession
    let onJump: (String) -> Void
    let onOpenPullRequest: (URL) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row == rhs.row
            && lhs.projectName == rhs.projectName
            && lhs.rendered.status.kind == rhs.rendered.status.kind
            && lhs.rendered.groupColor == rhs.rendered.groupColor
    }

    private var isMaster: Bool { row.kind == .master }

    var body: some View {
        HStack(alignment: .top, spacing: DashboardLayout.columnSpacing) {
            plateColumn
            textColumn
                .frame(maxWidth: .infinity, alignment: .topLeading)
            pullRequestColumn
                .frame(width: DashboardLayout.pullRequestColumnWidth, alignment: .topLeading)
        }
        .padding(DashboardLayout.rowPadding)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .stateRow(RowLook.pick(highlighted: false, areaFocused: true), cornerRadius: DashboardLayout.rowRadius)
        .onTapGesture { onJump(row.id) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(row.session.title.isEmpty ? row.id : row.session.title), \(rendered.status.classification.label)")
        .accessibilityHint("Open session")
        .accessibilityAddTraits(.isButton)
    }

    private var plateColumn: some View {
        VStack(alignment: .center, spacing: DashboardLayout.partSpacing) {
            if isMaster {
                DashboardMasterPlate(rendered: rendered, projectName: projectName)
                    .padding(.leading, DashboardLayout.plateLead)
                    .frame(width: DashboardLayout.plateColumnWidth, alignment: .leading)
            } else {
                WorkerItemView(worker: row.session, title: workerTitle, strip: "", showsTime: false, showsID: false)
                    .frame(width: DashboardLayout.workerPlateWidth)
                    .padding(.leading, DashboardLayout.plateLead + DashboardLayout.workerIndent)
                    .frame(width: DashboardLayout.plateColumnWidth, alignment: .leading)
            }
            if !row.runtimeLabel.isEmpty {
                DashboardModelPill(agent: row.session.agent, label: row.runtimeLabel)
                    .frame(width: DashboardLayout.plateColumnWidth, alignment: .trailing)
            }
        }
        .frame(width: DashboardLayout.plateColumnWidth, alignment: .topLeading)
    }

    private var workerTitle: String {
        row.session.title.isEmpty ? row.id : row.session.title
    }

    private var textColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            DashboardStateLine(session: row.session, status: rendered.status)
            ForEach(row.lines) { entry in
                WorkerChatLineView(line: entry.line, lineLimit: entry.lineLimit)
            }
        }
    }

    private var pullRequestColumn: some View {
        VStack(alignment: .leading, spacing: DashboardLayout.partSpacing) {
            ForEach(row.pullRequests, id: \.pullRequest.key) { pull in
                WatcherRow(
                    row: pull,
                    look: pull.look(isCursor: false, areaFocused: true),
                    horizontalInset: 0,
                    action: {
                        if let url = pull.url {
                            onOpenPullRequest(url)
                        }
                    }
                )
            }
        }
    }
}

/// A master's group: its row, then its workers' rows under it, a hairline between them. A group with workers sits on a panel.
struct DashboardGroupView: View {
    let group: DashboardGroup
    let rendered: [String: TrackerRenderedSession]
    let onJump: (String) -> Void
    let onOpenPullRequest: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(group.rows.enumerated()), id: \.element.id) { index, row in
                if index > 0 {
                    Rectangle()
                        .fill(AppPalette.lineSoftSubtle.swiftUI)
                        .frame(height: Token.Size.divider)
                }
                if let rendered = rendered[row.id] {
                    DashboardRowView(
                        row: row,
                        projectName: group.projectName,
                        rendered: rendered,
                        onJump: onJump,
                        onOpenPullRequest: onOpenPullRequest
                    )
                    .equatable()
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: DashboardLayout.groupRadius)
                .fill(group.workers.isEmpty ? Color.clear : AppPalette.panel.swiftUI)
        )
    }
}

/// The Quest panel: the Quest Log's project tabs, its `@type @size text` filter and its list, in a panel of their own. A click on a quest
/// opens the Quest Log on it.
struct DashboardQuestPanel: View {
    let store: QuestLogStore
    let filter: QuestLogFilter
    let onOpenQuest: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DashboardLayout.questSpacing) {
            TextTabRow(titles: store.tabTitles, selectedIndex: store.selectedTabIndex, areaFocused: true, onSelect: store.selectTab)
            // Above the list: the filter's suggestion dropdown opens over it.
            FilterBar(
                tokens: filter.tokens,
                query: Binding(get: { filter.query }, set: { filter.setQuery($0) }),
                placeholder: "@type or @size or text...",
                focusNonce: filter.focusNonce,
                suggestions: filter.suggestions,
                highlightedSuggestionID: filter.selectedSuggestionID,
                accessibilityLabel: "Filter quests",
                onCommand: { filter.handleCommand($0) },
                onRemoveToken: { filter.removeToken($0) },
                onSelectSuggestion: { filter.acceptSuggestion($0) }
            )
            .zIndex(1)
            if store.visibleQuests.isEmpty {
                EmptyState(reason: store.emptyReason)
            } else {
                QuestLogList(store: store, onActivate: onOpenQuest)
            }
        }
        .padding(DashboardLayout.questInset)
        .frame(width: DashboardLayout.questPanelWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .scoopedPanel()
    }
}

/// The Dashboard page: every master's group in the tracker's order, scrolling, beside the Quest panel.
struct DashboardRootView: View {
    let runtime: RuntimeStore
    let store: DashboardStore
    let questStore: QuestLogStore
    let questFilter: QuestLogFilter
    let onJump: (String) -> Void
    let onOpenPullRequest: (URL) -> Void
    let onOpenQuest: (String) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: DashboardLayout.columnGap) {
            list
            DashboardQuestPanel(store: questStore, filter: questFilter, onOpenQuest: onOpenQuest)
        }
        .padding(DashboardLayout.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppPalette.window.swiftUI)
    }

    @ViewBuilder
    private var list: some View {
        let page = store.page
        if page.isEmpty {
            EmptyState()
        } else {
            let rendered = renderedSessions()
            ListScrollView(indicators: .never) {
                LazyVStack(alignment: .leading, spacing: DashboardLayout.groupSpacing) {
                    ForEach(page.groups) { group in
                        DashboardGroupView(group: group, rendered: rendered, onJump: onJump, onOpenPullRequest: onOpenPullRequest)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }

    /// Each plate session as the tracker renders it: its state, and its project's colour.
    private func renderedSessions() -> [String: TrackerRenderedSession] {
        var result: [String: TrackerRenderedSession] = [:]
        for repo in TrackerRenderer.tracker(runtime.snapshot).repos {
            for group in repo.groups {
                for session in [group.root] + group.workers {
                    result[session.session.id] = session
                }
            }
        }
        return result
    }
}

/// What the Dashboard page reads and what its clicks do, handed to the shell when it builds the window.
struct DashboardWiring {
    let store: DashboardStore
    let questStore: QuestLogStore
    let questFilter: QuestLogFilter
    let onJump: (String) -> Void
    let onOpenPullRequest: (URL) -> Void
    let onOpenQuest: (String) -> Void
}

/// Hosts the page. It takes the keys while it shows: Esc leaves, `/` goes to the Quest panel's filter, and the rest are swallowed
/// so they never reach the terminal beneath.
final class DashboardHostingView: NSHostingView<DashboardRootView> {
    var onLeave: (() -> Void)?
    var onFocusFilter: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func keyDown(with event: NSEvent) {
        let press = event.keymapPress
        if Keymap.matches(press, .cancel) {
            onLeave?()
            return
        }
        if press.character == "/", press.modifiers.isEmpty {
            onFocusFilter?()
            return
        }
    }

    func focus(in window: NSWindow?) {
        window?.makeFirstResponder(self)
    }
}
