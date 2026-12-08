import AppKit
import QuestmasterCore
import SwiftUI

/// One session's row: its plate with the model pill under it, the state line over its text, and the pull requests it watches. A click
/// anywhere on it but a pull request jumps to the session. The row is one stop of the cursor and one slice of its group's panel: the
/// group of the cursor row is lit (`DashboardLook.groupIsLit`) and the cursor row is one step lighter on top, while the list has the
/// keys. The pointer shows the standard hover outline on the row under it and moves no cursor.
struct DashboardRowView: View, Equatable {
    let entry: DashboardRowEntry
    let rendered: TrackerRenderedSession
    /// The cursor is on this row; `groupContainsCursor` says it is on one of this row's group. Whether either shows is
    /// `areaFocused`'s (the sessions list has the keys).
    let isCursor: Bool
    let groupContainsCursor: Bool
    let areaFocused: Bool
    /// Whether a group stands above this one: the gap between groups goes on top.
    let followsGroup: Bool
    /// The pointer drawn over the row, for the renders.
    var previewHovered = false
    let onJump: (String) -> Void
    let onOpenPullRequest: (URL) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entry == rhs.entry
            && lhs.isCursor == rhs.isCursor
            && lhs.groupContainsCursor == rhs.groupContainsCursor
            && lhs.areaFocused == rhs.areaFocused
            && lhs.followsGroup == rhs.followsGroup
            && lhs.previewHovered == rhs.previewHovered
            && lhs.rendered.status.kind == rhs.rendered.status.kind
            && lhs.rendered.groupColor == rhs.rendered.groupColor
    }

    private var row: DashboardRow { entry.row }
    private var isMaster: Bool { row.kind == .master }

    var body: some View {
        VStack(spacing: 0) {
            if !entry.isFirstInGroup {
                Rectangle()
                    .fill(AppPalette.lineSoftSubtle.swiftUI)
                    .frame(height: Token.Size.divider)
            }
            content
        }
        .background { panelSlice }
        .padding(.top, followsGroup ? DashboardLayout.groupSpacing : 0)
    }

    /// The group's panel, drawn a slice per row: rounded at the group's top and bottom only.
    @ViewBuilder
    private var panelSlice: some View {
        if DashboardLook.groupIsLit(containsCursor: groupContainsCursor, areaFocused: areaFocused) {
            let top = entry.isFirstInGroup ? DashboardLayout.groupRadius : 0
            let bottom = entry.isLastInGroup ? DashboardLayout.groupRadius : 0
            UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom, topTrailingRadius: top)
                .fill(AppPalette.panel.swiftUI)
        }
    }

    private var content: some View {
        HStack(alignment: .top, spacing: DashboardLayout.columnSpacing) {
            plateColumn
            textColumn
                .frame(maxWidth: .infinity, alignment: .topLeading)
            pullRequestColumn
                .frame(width: DashboardLayout.pullRequestColumnWidth, alignment: .topLeading)
        }
        .padding(DashboardLayout.rowPadding)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .stateRow(
            DashboardLook.row(isCursor: isCursor, areaFocused: areaFocused).underPointer(previewHovered),
            cornerRadius: DashboardLayout.rowRadius
        )
        // The whole row jumps: its empty space too. A pull request's own click (the Watcher row's) wins over this one.
        .contentShape(Rectangle())
        .onTapGesture { onJump(row.id) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(row.session.title.isEmpty ? row.id : row.session.title), \(rendered.status.classification.label)")
        .accessibilityHint("Open session")
        .accessibilityAddTraits(.isButton)
    }

    private var plateColumn: some View {
        VStack(alignment: .center, spacing: DashboardLayout.partSpacing) {
            if isMaster {
                DashboardMasterPlate(rendered: rendered, projectName: entry.projectName)
                    .padding(.leading, DashboardLayout.plateLead)
                    .frame(width: DashboardLayout.plateColumnWidth, alignment: .leading)
            } else {
                WorkerItemView(worker: row.session, title: workerTitle, strip: "", showsTime: false, showsID: false)
                    .frame(width: DashboardLayout.workerPlateWidth)
                    .padding(.leading, DashboardLayout.plateLead + DashboardLayout.workerIndent)
                    .frame(width: DashboardLayout.plateColumnWidth, alignment: .leading)
            }
            if !row.runtimeLabel.isEmpty {
                DashboardModelPill(parts: row.runtime)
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
                // A line has a click of its own (it opens a cut line in the Worker Log); here the row's click is the one.
                WorkerChatLineView(line: entry.line, lineLimit: entry.lineLimit)
                    .allowsHitTesting(false)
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

/// The Quest panel: the Quest Log's project tabs, its `@type @size text` filter and its list, in a panel of their own. A click on a quest
/// opens the Quest Log on it.
struct DashboardQuestPanel: View {
    let store: QuestLogStore
    let filter: QuestLogFilter
    /// The panel has the keys: its frame lifts one step, as a focused dock panel's does.
    let hasKeys: Bool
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
        .scoopedPanel(border: OutlineLook.frame(focused: hasKeys).border.color)
    }
}

/// The Worker Log's Action filter on the page: its chip when something is ticked and its funnel, which opens the dropdown. The ticks are
/// the Worker Log's own, app-wide.
struct DashboardFilterBar: View {
    let store: DashboardStore

    var body: some View {
        HStack(spacing: DashboardLayout.filterBarSpacing) {
            Spacer(minLength: 0)
            if let summary = store.actionSummary {
                WorkerLogChip(summary: summary, onClear: store.clearActions)
            }
            ChromeIconButton(
                glyph: .icon(.dockFilterFunnel),
                accessibilityLabel: "Filter Worker Log",
                tooltip: "Filter Worker Log",
                action: store.toggleFilterMenu
            )
        }
        .padding(.trailing, DashboardLayout.rowPadding)
        .frame(height: DashboardLayout.filterBarHeight)
    }
}

/// The Dashboard page: a filter bar over every master's group in the tracker's order, scrolling, beside the Quest panel.
struct DashboardRootView: View {
    let runtime: RuntimeStore
    let navigation: NavigationStore
    let store: DashboardStore
    let questStore: QuestLogStore
    let questFilter: QuestLogFilter
    let onJump: (String) -> Void
    let onOpenPullRequest: (URL) -> Void
    let onOpenQuest: (String) -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            HStack(alignment: .top, spacing: DashboardLayout.columnGap) {
                VStack(alignment: .leading, spacing: DashboardLayout.filterBarGap) {
                    DashboardFilterBar(store: store)
                    list
                }
                DashboardQuestPanel(
                    store: questStore,
                    filter: questFilter,
                    hasKeys: store.navigator.hasKeys(.quests, modalDrawn: navigation.isModalDrawn),
                    onOpenQuest: onOpenQuest
                )
            }
            .padding(DashboardLayout.inset)
            filterMenu
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppPalette.window.swiftUI)
    }

    /// The Action dropdown under the funnel, at the list column's right end, and a click anywhere else closes it. The column beside it
    /// stands in for the Quest panel, so the dropdown's column is as wide as the list's.
    @ViewBuilder
    private var filterMenu: some View {
        if store.filterMenu.isOpen {
            ZStack(alignment: .topLeading) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { store.closeFilterMenu() }
                HStack(alignment: .top, spacing: DashboardLayout.columnGap) {
                    WorkerLogFilterPanel(
                        filter: store.filter,
                        cursor: store.filterMenu.cursor,
                        onToggle: store.toggleAction
                    )
                    .padding(.top, DashboardLayout.filterBarHeight + DashboardLayout.filterBarGap)
                    .padding(.trailing, DashboardLayout.rowPadding)
                    .frame(maxWidth: .infinity, alignment: .topTrailing)
                    Color.clear.frame(width: DashboardLayout.questPanelWidth)
                }
                .padding(DashboardLayout.inset)
            }
        }
    }

    @ViewBuilder
    private var list: some View {
        let page = store.page
        if page.isEmpty {
            EmptyState()
        } else {
            let rendered = renderedSessions()
            let navigator = store.navigator
            let areaFocused = navigator.hasKeys(.sessions, modalDrawn: navigation.isModalDrawn)
            let cursorGroupID = page.entries.first { $0.id == navigator.cursorID }?.groupID
            ScrollViewReader { proxy in
                ListScrollView(indicators: .never) {
                    // The rows are the stack's own children, so the cursor's can be scrolled to.
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(page.entries.enumerated()), id: \.element.id) { index, entry in
                            if let session = rendered[entry.id] {
                                DashboardRowView(
                                    entry: entry,
                                    rendered: session,
                                    isCursor: entry.id == navigator.cursorID,
                                    groupContainsCursor: entry.groupID == cursorGroupID,
                                    areaFocused: areaFocused,
                                    followsGroup: index > 0 && entry.isFirstInGroup,
                                    onJump: onJump,
                                    onOpenPullRequest: onOpenPullRequest
                                )
                                .equatable()
                                .id(entry.id)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .onChange(of: navigator.cursorID) { _, id in scroll(proxy, to: id) }
                .onChange(of: navigator.openCount) { _, _ in scroll(proxy, to: navigator.cursorID) }
            }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, to id: String?) {
        guard let id else {
            return
        }
        proxy.scrollTo(id)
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
    let navigation: NavigationStore
    let store: DashboardStore
    let questStore: QuestLogStore
    let questFilter: QuestLogFilter
    let onJump: (String) -> Void
    let onOpenPullRequest: (URL) -> Void
    let onOpenQuest: (String) -> Void
}

/// Hosts the page. It takes the keys while it shows and hands each plain press to `onPress` (the navigator decides what it means); the
/// press is always taken, so none reaches the terminal beneath. ⌘ chords are the menu's and the key monitor's.
final class DashboardHostingView: NSHostingView<DashboardRootView> {
    var onPress: ((Keymap.KeyPress) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func keyDown(with event: NSEvent) {
        onPress?(event.keymapPress)
    }

    func focus(in window: NSWindow?) {
        window?.makeFirstResponder(self)
    }
}
