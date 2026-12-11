import AppKit
import QuestmasterCore
import SwiftUI

/// One session's row. A master: its round portrait with the header line (title, project, a rule, then the grid) over its latest message beside
/// it. A worker (one that is working, blocked or errored; the others fold into the group's quiet line): its small plate (portrait with its ring
/// and title, the model pill under it), its newest feed lines and the grid. The grid (`DashboardGrid`) stands at the right edge of every row so its
/// columns line up: the pull request chips, the state with the turn's time, a master's worker count, the age clock and the health bar last. The row draws the same whether or not
/// its group is selected. A click selects the row at once and a double click jumps to the session. The row is one stop of the cursor and one slice of its group's panel: the
/// group of the cursor row is lit (`DashboardLook.groupIsLit`) while the page has the keys, wherever they are, and the cursor row is one step
/// lighter on top only while the list has them. The pointer shows the standard hover outline on the row under it and moves no cursor. What the row draws never moves with the lit panel.
struct DashboardRowView: View, Equatable {
    let entry: DashboardRowEntry
    /// The cursor is on this row; it shows only while `areaFocused` (the sessions list has the keys).
    let isCursor: Bool
    /// This row's group takes the panel surface (`DashboardLook.groupIsLit`): the session the dock shows is in it. A row of another group
    /// is unlit before and after the keys move, so it does not draw again.
    let groupLit: Bool
    let areaFocused: Bool
    /// The sessions list's width: a worker's log column wraps and cuts at the width the row leaves (`DashboardLayout.workerTextWidth`).
    let listWidth: CGFloat
    /// Whether a group stands above this one: the gap between groups goes on top.
    let followsGroup: Bool
    /// The pointer drawn over the row, for the renders.
    var previewHovered = false
    /// Tells the list where the row stands, so it can bring the cursor's into view or show a group; nil in a render.
    var scroller: DashboardListScroller?
    /// A click on the row with its count (1, or 2 on the second click of a double click).
    let onClick: (String, Int) -> Void
    /// The row's context menu: "Edit Session…", as the tracker's row and the Worker Log's tab give it.
    var onEditSession: (String) -> Void = { _ in }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entry.drawsSameAs(rhs.entry)
            && lhs.isCursor == rhs.isCursor
            && lhs.groupLit == rhs.groupLit
            && lhs.areaFocused == rhs.areaFocused
            && lhs.listWidth == rhs.listWidth
            && lhs.followsGroup == rhs.followsGroup
            && lhs.previewHovered == rhs.previewHovered
    }

    private var row: DashboardRow { entry.row }
    /// What the row draws. The views below read this alone, never the session, so a field that is not in it cannot be drawn.
    private var drawn: DashboardRow.Drawn { row.drawn }
    private var isMaster: Bool { row.kind == .master }
    private var title: String { drawn.displayTitle }
    private var status: TrackerStatusStyle { drawn.statusStyle }
    private var projectColor: Color { drawn.barColor.swiftUI }
    private var barColor: NSColor { drawn.barColor }

    #if DEBUG
    /// How many times a row's body has run; the scroll self-test reads it to see that scrolling draws no row again.
    @MainActor static var bodyEvaluations = 0
    #endif

    var body: some View {
        #if DEBUG
        let _ = { Self.bodyEvaluations += 1 }()
        #endif
        VStack(spacing: 0) {
            if showsHairline {
                // Under a master's portrait the hairline starts at its centre.
                Rectangle()
                    .fill(AppPalette.lineSoftSubtle.swiftUI)
                    .frame(height: Token.Size.divider)
                    .padding(.leading, DashboardLayout.rowPadding + DashboardLayout.workerRuleInset)
                    .padding(.trailing, DashboardLayout.rowPadding)
            }
            content
        }
        .background { panelSlice }
        .padding(.top, followsGroup ? DashboardLayout.groupSpacing : 0)
    }

    /// A hairline above every row of a group but the first.
    private var showsHairline: Bool {
        !entry.isFirstInGroup
    }

    /// The group's panel, drawn a slice per row: rounded at the group's top and bottom only.
    @ViewBuilder
    private var panelSlice: some View {
        if groupLit {
            let top = entry.isFirstInGroup ? DashboardLayout.groupRadius : 0
            let bottom = entry.isLastInGroup ? DashboardLayout.groupRadius : 0
            UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom, topTrailingRadius: top)
                .fill(AppPalette.panel.swiftUI)
        }
    }

    private var content: some View {
        Group {
            if isMaster {
                masterContent
            } else {
                workerContent
            }
        }
        .padding(.horizontal, DashboardLayout.rowPadding)
        .padding(.top, isMaster ? DashboardLayout.rowPadding : DashboardLayout.workerPlateTopInset)
        .padding(.bottom, DashboardLayout.rowPadding)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        // The click target is the row's own layer under its content, and it carries the row's look and hover too. The content over it takes
        // no hits except the pull requests, whose own click wins over it, so nothing in front hides it.
        .background { clickTarget }
        .background {
            if let scroller {
                DashboardRowProbe(rowID: row.id, scroller: scroller)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title), \(row.status.label)")
        .accessibilityHint("Select session; open it with a double click")
        .accessibilityAddTraits(.isButton)
    }

    /// The first click selects at once; the second click of a double click jumps. The two gestures run together, so selecting does not wait
    /// out the double-click interval.
    private var clickTarget: some View {
        Color.clear
            .stateRow(
                DashboardLook.row(isCursor: isCursor, areaFocused: areaFocused).underPointer(previewHovered),
                cornerRadius: DashboardLayout.rowRadius
            )
            .onTapGesture { onClick(row.id, 1) }
            .simultaneousGesture(TapGesture(count: 2).onEnded { onClick(row.id, 2) })
            .contextMenu {
                Button("Edit Session…") {
                    onEditSession(row.id)
                }
            }
    }

    private var masterContent: some View {
        HStack(alignment: .top, spacing: DashboardLayout.masterTextGap) {
            portrait
                .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: DashboardLayout.masterHeaderGap) {
                headerLine
                messageColumn
            }
            .allowsHitTesting(false)
        }
    }

    /// `Title · Project`, a rule out to the right, then the grid.
    private var headerLine: some View {
        HStack(spacing: Space.item) {
            Text(title)
                .font(AppFonts.dashboardTitle.swiftUI)
                .foregroundStyle(AppPalette.text.swiftUI)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(2)
            DashboardHeaderDot()
            Text(entry.projectName)
                .font(AppFonts.chat.swiftUI)
                .foregroundStyle(projectColor)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            // The rule runs on to the PR chips, or to the state when there are none: a master's header gives the chip cell's empty space to it.
            Rectangle()
                .fill(AppPalette.lineSoftSubtle.swiftUI)
                .frame(height: Token.Size.divider)
            if showsHeaderChips {
                DashboardPullRequestChipsView(chips: drawn.pullRequestChips)
                    .fixedSize()
                    .padding(.trailing, DashboardLayout.gridGap - Space.item)
            }
            grid(cells: gridCells.filter { $0 != .chips })
        }
        .frame(height: DashboardLayout.stateLineHeight)
    }

    private var gridCells: [DashboardGrid.Cell] { DashboardLayout.gridCells(listWidth: listWidth) }

    private var showsHeaderChips: Bool { gridCells.contains(.chips) && !drawn.pullRequestChips.isEmpty }

    /// The grid's cells in a fixed width each, empty or not, so a column stands at one x on every row: the chips, the state with the turn's
    /// time, a master's worker count, the age clock and the health bar last. A master's header draws its chips before the grid instead.
    private func grid(cells: [DashboardGrid.Cell]) -> some View {
        HStack(spacing: DashboardLayout.gridGap) {
            ForEach(cells, id: \.self) { cell in
                // The empty placeholder keeps the cell when it draws nothing (no worker count, no age yet): an absent view takes no room,
                // and every column right of it would stand off its x.
                ZStack(alignment: cell == .chips ? .trailing : .leading) {
                    Color.clear
                        .frame(width: 0, height: 0)
                    gridCell(cell)
                }
                .frame(width: DashboardLayout.gridWidth(of: cell), alignment: cell == .chips ? .trailing : .leading)
            }
        }
        .fixedSize()
    }

    @ViewBuilder
    private func gridCell(_ cell: DashboardGrid.Cell) -> some View {
        switch cell {
        case .chips:
            DashboardPullRequestChipsView(chips: drawn.pullRequestChips)
        case .state:
            // The longest labels (`stopped - continue`, a master's) clip at the cell rather than run into the next one.
            DashboardStateTag(clock: drawn.clock, status: status, timeColor: AppPalette.muted)
                .frame(width: DashboardLayout.gridWidth(of: .state), alignment: .leading)
                .clipped()
        case .workers:
            if isMaster, entry.workerCount > 0 {
                DashboardWorkerCount(count: entry.workerCount)
            }
        case .age:
            DashboardAgeClock(createdAt: drawn.createdAt)
        case .health:
            DashboardHeaderHealthBar(score: drawn.healthScore)
                .equatable()
        }
    }

    private var workerContent: some View {
        HStack(alignment: .top, spacing: 0) {
            plateColumn
                .allowsHitTesting(false)
                .padding(.leading, DashboardLayout.workerIndent)
            textColumn
                .padding(.leading, DashboardLayout.rowPlateToText)
                .padding(.top, DashboardLayout.workerTextTopInset)
            grid(cells: gridCells)
                .padding(.top, DashboardLayout.svgWorkerGridTopInset)
                .allowsHitTesting(false)
        }
    }

    /// The round portrait with its agent badge, which hangs into the row's padding.
    private var portrait: some View {
        TrackerPortraitOnly(
            portrait: drawn.portrait, agent: drawn.agent, status: status, isMaster: true, barColor: barColor,
            diameter: DashboardLayout.masterPortraitDiameter
        )
    }

    /// A worker's plate, and the model pill under it, right-aligned to the plate's edge.
    private var plateColumn: some View {
        VStack(alignment: .trailing, spacing: DashboardLayout.svgRowPillGap) {
            DashboardRowPlate(drawn: drawn)
            if !row.runtime.isEmpty {
                DashboardModelPill(parts: row.runtime)
                    .frame(maxWidth: DashboardLayout.rowPlateWidth - Space.row, alignment: .trailing)
            }
        }
        .frame(width: DashboardLayout.rowPlateWidth, alignment: .topTrailing)
    }

    /// A master's latest message under its header line, cut at `masterLineLimit` lines: upright in the body grey when it is the turn-end
    /// reply, italic and dimmer when it is a mid-turn message or the narration.
    private var messageColumn: some View {
        Text(row.message)
            .font((row.messageIsFinal ? AppFonts.dashboardChat : AppFonts.dashboardMessage).swiftUI)
            .foregroundStyle((row.messageIsFinal ? AppPalette.muted : AppPalette.dim).swiftUI)
            .lineLimit(DashboardModel.masterLineLimit)
            .truncationMode(.tail)
            .lineSpacing(WorkerChatLineStyle.dashboard.lineSlack)
            .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    /// A worker's newest feed lines beside its plate, ending `textGutter` short of the grid.
    private var textColumn: some View {
        VStack(alignment: .leading, spacing: WorkerChatLineStyle.dashboard.itemGap) {
            ForEach(textLines) { entry in
                // A line has a click of its own (it opens a cut line in the Worker Log); here the row's click is the one.
                WorkerChatLineView(line: entry.line, style: .dashboard, lineLimit: entry.lineLimit)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(.trailing, DashboardLayout.textGutter)
    }

    /// The entries that fit the row, each with the lines it takes at the column's width.
    private var textLines: [DashboardTextLine] {
        let textWidth = DashboardLayout.workerTextWidth(listWidth: listWidth) - WorkerChatLineStyle.dashboard.timeColumnWidth
        return DashboardModel.workerTextLines(from: row.lines) { DashboardLineMeasure.lineCount(of: $0, width: textWidth) }
    }
}

/// The detail pane: the session under the keyboard cursor. Its plate (portrait, project, id, title with the turn's time, health bar) and a line
/// with the age and the model pill (a worker's also its state) stay at the top; under them the pull requests (a master's: every one of its group,
/// each tagged with its session) and then a master's chat or a worker's Worker Log scroll together. The pane follows the cursor, never the pointer, and scrolls under its keys (`scroll`).
struct DashboardPaneView: View {
    let pane: DashboardPane?
    /// The figure beside the message field reads the tracker's rows from it, and nothing else of the pane does.
    let store: DashboardStore
    /// The pane has the keys: its frame lifts one step, as a focused dock panel's does.
    let hasKeys: Bool
    /// The scroll the pane's keys last asked for (`DashboardNavigator.paneScroll`).
    var scroll: DashboardPaneScroll?
    /// The message field at the pane's foot.
    let compose: DashboardComposeBinding
    let onOpenPullRequest: (URL) -> Void

    var body: some View {
        Group {
            if let pane {
                VStack(alignment: .leading, spacing: DashboardLayout.paneSpacing) {
                    plate(pane)
                    stateLine(pane)
                    // The scroll area's height is read once and handed to the column, which fits the chat to it.
                    GeometryReader { proxy in
                        ListScrollView(fadesTopWhileScrolled: true) {
                            column(pane, viewportHeight: proxy.size.height)
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                                .background(DashboardPaneScroller(request: scroll))
                        }
                    }
                    // Another selection starts at the top.
                    .id(pane.entry.id)
                    DashboardComposeRow(store: store, sessionID: pane.entry.id, chatShowsOutcome: pane.showsChat, binding: compose)
                }
                .padding(DashboardLayout.paneInset)
            } else {
                EmptyState()
            }
        }
        .frame(width: DashboardLayout.paneWidth)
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
            DashboardAgeClock(createdAt: pane.row.drawn.createdAt)
            if !pane.isMaster {
                DashboardStateTag(clock: pane.row.drawn.clock, status: pane.row.drawn.statusStyle, timeColor: AppPalette.muted)
            }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.item) {
                clockAndState
                Spacer(minLength: 0)
                if !pane.row.runtimeLabel.isEmpty {
                    DashboardModelPill(parts: pane.row.runtime).fixedSize()
                }
            }
            .frame(height: DashboardLayout.stateLineHeight)
            VStack(alignment: .leading, spacing: DashboardLayout.partSpacing) {
                clockAndState.frame(height: DashboardLayout.stateLineHeight)
                DashboardModelPill(parts: pane.row.runtime)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    /// The scrolling column (`DashboardPaneColumn`, the v8 design): the Pull Requests at the top, then
    /// the Log, which takes the rest of the scroll area down to the message field with its entries standing at its foot (`DashboardLogArea`).
    @ViewBuilder
    private func column(_ pane: DashboardPane, viewportHeight: CGFloat) -> some View {
        DashboardPaneColumn(viewportHeight: viewportHeight) {
            pullRequestSection(pane)
            if pane.logPhase != .ready {
                // The cursor has not rested, or the master's conversation is still on its way: the Log is a ghost, not built.
                DashboardSectionHeader(title: "Log").columnRole(.logHeader)
                DashboardLogSkeleton(isChat: pane.isMaster)
                    .columnRole(.logBody)
            } else {
                switch pane.body {
                case .conversation(let chat):
                    DashboardSectionHeader(title: "Log").columnRole(.logHeader)
                    DashboardChatLogArea(items: chat.items, portrait: pane.row.drawn.portrait)
                        .columnRole(.logBody)
                case .workerLog(let lines) where !lines.isEmpty:
                    DashboardSectionHeader(title: "Log").columnRole(.logHeader)
                    // The Worker Log's own rows: its spacing, padding and time column, every line in full, at the Battle Report's size.
                    DashboardLogArea { WorkerChatRows(lines: lines, style: .dashboard) }
                        .columnRole(.logBody)
                default:
                    bodySection(pane)
                }
            }
        }
    }

    @ViewBuilder
    private func bodySection(_ pane: DashboardPane) -> some View {
        if case .message(let message?) = pane.body {
            VStack(alignment: .leading, spacing: DashboardLayout.svgSectionHeaderGap) {
                DashboardSectionHeader(title: "Latest Message", trailing: message.time.isEmpty ? nil : message.time)
                VStack(alignment: .leading, spacing: DashboardLayout.paneSpacing) {
                    ForEach(Array(message.paragraphs.enumerated()), id: \.offset) { _, paragraph in
                        Text(paragraph)
                            .font((message.isFinal ? AppFonts.dashboardChat : AppFonts.dashboardMessage).swiftUI)
                            .foregroundStyle((message.isFinal ? AppPalette.muted : AppPalette.dim).swiftUI)
                            .frame(maxWidth: .infinity, alignment: .leading)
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
                if pane.logPhase == .settling {
                    // The rows cost about a third of a move (measured), so they wait for the cursor to rest too, as ghosts of the same height.
                    DashboardPullRequestSkeleton(count: pane.pullRequestCount)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(pane.pullRequests, id: \.pullRequest.key) { pull in
                            WatcherRow(
                                row: pull,
                                look: pull.look(isCursor: false, areaFocused: true),
                                horizontalInset: 0,
                                style: .dashboard,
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
        }
    }
}

/// The page's bar over the sessions list (the pane keeps its own top). At the left, display only: the session summary (`6 sessions`, then
/// `[State](count)` for each status with sessions, in the tracker's state colours). At the right the Worker Log's Action filter: `Log:` and its
/// chip while something is ticked, then the funnel, which opens the dropdown. The ticks are the Worker Log's own, app-wide.
struct DashboardSummaryBar: View {
    let store: DashboardStore
    let summary: DashboardSummary

    var body: some View {
        HStack(spacing: DashboardLayout.summaryBarSpacing) {
            Text(summary.totalLabel)
                .font(AppFonts.chat.swiftUI)
                .foregroundStyle(AppPalette.textMeta.swiftUI)
                .fixedSize()
            ForEach(summary.entries, id: \.kind) { entry in
                HStack(spacing: 0) {
                    Text("[\(entry.label)]")
                        .foregroundStyle(TrackerRenderer.color(for: entry.kind).swiftUI)
                    Text("(\(entry.count))")
                        .foregroundStyle(AppPalette.textMeta.swiftUI)
                }
                .font(AppFonts.chat.swiftUI)
                .fixedSize()
            }
            Spacer(minLength: 0)
            if let actions = store.actionSummary {
                Text("Log:")
                    .font(AppFonts.chat.swiftUI)
                    .foregroundStyle(AppPalette.textMeta.swiftUI)
                    .fixedSize()
                WorkerLogChip(summary: actions, onClear: store.clearActions)
            }
            ChromeIconButton(
                glyph: .icon(.dockFilterFunnel),
                accessibilityLabel: "Filter Worker Log",
                tooltip: "Filter Worker Log (\(Keymap.badgeCharacter(for: .toggleFilterMenu) ?? ""))",
                action: store.toggleFilterMenu
            )
        }
        .dockTopBarIcons()
        .padding(.horizontal, DashboardLayout.rowPadding)
        .frame(height: DashboardLayout.summaryBarHeight)
    }
}

/// The Battle Report page (the Dashboard): the sidebar (projects and Attention) at the left, a summary bar over every master's group in the
/// tracker's order, scrolling, and the detail pane at the right. The sidebar hides when the page is too narrow (`DashboardSidebarVisibility`).
struct DashboardRootView: View {
    let navigation: NavigationStore
    let store: DashboardStore
    let onJump: (String) -> Void
    /// A session action on a row (`WorkerLogSessionAction`), run as the tracker's own: the Edit Session sheet from a row's context menu.
    var onSessionAction: (WorkerLogSessionAction, String) -> Bool = { _, _ in false }
    let onOpenPullRequest: (URL) -> Void
    /// The keys go back to the page's view: after Esc in the message field, or when the field lost the keyboard.
    let onFocusPage: () -> Void
    /// The Battle Report's own page: its live times stop while the terminal page shows.
    var page: PageVisibility = .alwaysShowing

    var body: some View {
        GeometryReader { proxy in
            let sidebarShown = DashboardSidebarVisibility.shows(pageWidth: proxy.size.width)
            page(sidebarShown: sidebarShown, listWidth: DashboardLayout.listWidth(pageWidth: proxy.size.width, sidebarShown: sidebarShown))
        }
        .environment(\.pageVisibility, self.page)
    }

    private func page(sidebarShown: Bool, listWidth: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            HStack(alignment: .top, spacing: DashboardLayout.columnGap) {
                if sidebarShown {
                    DashboardSidebarView(store: store, navigation: navigation, onJump: onJump)
                        .equatable()
                }
                VStack(alignment: .leading, spacing: DashboardLayout.summaryBarGap) {
                    DashboardSummaryBar(store: store, summary: store.page.summary)
                    list(listWidth: listWidth)
                }
                DashboardPaneView(
                    pane: store.pane,
                    store: store,
                    hasKeys: store.navigator.hasKeys(.detail, modalDrawn: navigation.isModalDrawn),
                    scroll: store.navigator.paneScroll,
                    compose: composeBinding,
                    onOpenPullRequest: onOpenPullRequest
                )
            }
            .padding(DashboardLayout.inset)
            filterMenu(sidebarShown: sidebarShown)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppPalette.window.swiftUI)
        .onChange(of: sidebarShown, initial: true) { _, shown in store.setSidebarShown(shown) }
    }

    private var composeBinding: DashboardComposeBinding {
        DashboardComposeBinding(
            compose: store.compose,
            focused: store.navigator.hasKeys(.compose, modalDrawn: navigation.isModalDrawn),
            onKey: store.composeKey,
            onSend: store.send,
            onLeave: onFocusPage,
            onFocusChanged: { store.composeFocusChanged($0) }
        )
    }

    /// A click on a row: the navigator selects it (and gives the list the keys), and a double click's jump goes to the App.
    private func click(_ id: String, count: Int) {
        if case .jump(let target) = store.navigator.click(id, count: count) {
            onJump(target)
        }
    }

    /// A row's context menu: the row is selected as a click selects it (the pane follows, the list has the keys), then the sheet opens over the page.
    private func editSession(_ id: String) {
        _ = store.navigator.click(id, count: 1)
        _ = onSessionAction(.edit, id)
    }

    /// The Action dropdown under the funnel, at the list column's right end, and a click anywhere else closes it. The column beside it
    /// stands in for the pane, so the dropdown's column is as wide as the list's.
    @ViewBuilder
    private func filterMenu(sidebarShown: Bool) -> some View {
        if store.filterMenu.isOpen {
            ZStack(alignment: .topLeading) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { store.closeFilterMenu() }
                HStack(alignment: .top, spacing: DashboardLayout.columnGap) {
                    if sidebarShown {
                        Color.clear.frame(width: DashboardLayout.sidebarWidth)
                    }
                    WorkerLogFilterPanel(
                        filter: store.filter,
                        cursor: store.filterMenu.cursor,
                        onToggle: store.toggleAction
                    )
                    .padding(.top, DashboardLayout.summaryBarHeight + DashboardLayout.summaryBarGap)
                    .padding(.trailing, DashboardLayout.rowPadding)
                    .frame(maxWidth: .infinity, alignment: .topTrailing)
                    Color.clear.frame(width: DashboardLayout.paneWidth)
                }
                .padding(DashboardLayout.inset)
            }
        }
    }

    @ViewBuilder
    private func list(listWidth: CGFloat) -> some View {
        if store.page.isEmpty {
            EmptyState()
        } else {
            DashboardListView(
                page: store.page,
                navigator: store.navigator,
                areaFocused: store.navigator.hasKeys(.sessions, modalDrawn: navigation.isModalDrawn),
                modalDrawn: navigation.isModalDrawn,
                listWidth: listWidth,
                onClick: click,
                onEditSession: editSession
            )
            // Nothing in the list draws past its own frame, so no row reaches under the pane.
            .frame(width: listWidth)
            .clipped()
        }
    }
}

/// The sessions list: every row of every group, in a scroll view that follows the cursor. The rows sit in a plain stack, not a lazy one: the
/// page lists a few dozen sessions, so laziness saves nothing, and a `LazyVStack` estimates the heights of the rows it has not drawn and
/// places them again as it learns them. That cycle (measure, place, update item phases) ran for minutes on the main thread while the
/// list scrolled (the hang of 2026-12-08). A plain stack lays every row out once and measures nothing twice.
///
/// The group of the cursor is the selected one: its panel is lit and the cursor's row is outlined, and no row draws differently for it. When
/// the cursor moves the list scrolls only to bring the cursor's row into view, and a jump brings its whole group (`DashboardListScroller`).
struct DashboardListView: View {
    let page: DashboardPage
    let navigator: DashboardNavigator
    let areaFocused: Bool
    /// A modal is drawn over the page: it takes the keys from every area, and no group is lit.
    let modalDrawn: Bool
    /// The list's width, from which a worker's log column takes its own (`DashboardLayout.workerTextWidth`).
    let listWidth: CGFloat
    /// A click on a row with its count (1, or 2 on the second click of a double click).
    let onClick: (String, Int) -> Void
    var onEditSession: (String) -> Void = { _ in }

    @State private var ownScroller = DashboardListScroller()
    /// The self-tests and renders read the list's geometry through their own scroller.
    var injectedScroller: DashboardListScroller?
    private var scroller: DashboardListScroller { injectedScroller ?? ownScroller }

    /// The page opened (or appeared) with the cursor on a row: its whole group comes into view, and the row itself.
    private func openedWithCursor() {
        if let intent = navigator.revealIntent() {
            scroller.apply(intent)
        }
        scroller.cursorMoved(to: navigator.cursorID)
        trackCursorGroup(in: page.entries)
    }

    /// The scroller follows the cursor's group, so it can tell when that group grows.
    private func trackCursorGroup(in entries: [DashboardRowEntry]) {
        if let ends = Self.groupEnds(of: navigator.cursorID, in: entries) {
            scroller.trackGroup(first: ends.first, last: ends.last)
        }
    }

    private struct GroupEnds: Equatable {
        let first: String
        let last: String
    }

    private static func groupEnds(of cursorID: String?, in entries: [DashboardRowEntry]) -> GroupEnds? {
        guard let groupID = entries.first(where: { $0.id == cursorID })?.groupID else {
            return nil
        }
        let group = entries.filter { $0.groupID == groupID }
        return group.first.flatMap { first in group.last.map { GroupEnds(first: first.id, last: $0.id) } }
    }

    var body: some View {
        let items = page.items
        let entries = page.entries
        let cursorGroupID = entries.first { $0.id == navigator.cursorID }?.groupID
        let ends = Self.groupEnds(of: navigator.cursorID, in: entries)
        ListScrollView(indicators: .never, fadesTopWhileScrolled: true) {
            // The rows are the stack's own children.
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    let lit = DashboardLook.groupIsLit(containsCursor: item.groupID == cursorGroupID, modalDrawn: modalDrawn)
                    switch item {
                    case .row(let entry):
                        DashboardRowView(
                            entry: entry,
                            isCursor: navigator.isRowCursor(entry.id),
                            groupLit: lit,
                            areaFocused: areaFocused,
                            listWidth: listWidth,
                            followsGroup: index > 0 && entry.isFirstInGroup,
                            scroller: scroller,
                            onClick: onClick,
                            onEditSession: onEditSession
                        )
                        .equatable()
                    case .quiet(let line):
                        DashboardQuietLineView(
                            line: line,
                            cursorID: line.chips.first { navigator.isRowCursor($0.id) }?.id,
                            groupLit: lit,
                            areaFocused: areaFocused,
                            listWidth: listWidth,
                            scroller: scroller,
                            onClick: onClick,
                            onEditSession: onEditSession
                        )
                        .equatable()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .onAppear {
            navigator.onScrollAnchor = { [scroller] intent in scroller.apply(intent) }
            openedWithCursor()
        }
        .onChange(of: navigator.cursorID) { _, id in scroller.cursorMoved(to: id) }
        .onChange(of: ends) { _, _ in trackCursorGroup(in: page.entries) }
        .onChange(of: navigator.openCount) { _, _ in openedWithCursor() }
    }
}

/// What the Dashboard page reads and what its clicks do, handed to the shell when it builds the window.
struct DashboardWiring {
    let navigation: NavigationStore
    let store: DashboardStore
    let onJump: (String) -> Void
    let onSessionAction: (WorkerLogSessionAction, String) -> Bool
    let onOpenPullRequest: (URL) -> Void
    let onFocusPage: () -> Void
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

extension DashboardRow.Drawn {
    /// The status as the tracker styles it, from what the row classified, so the page reads no runtime snapshot.
    var statusStyle: TrackerStatusStyle { TrackerRenderer.status(classification: status, compacting: isCompacting) }
    /// The group's colour as the tracker lights a plate's bar and a project name.
    var barColor: NSColor { TrackerNameplateColor.barLightness(barColorSource) }
    /// The group's colour before the bar's lightness is applied.
    var barColorSource: NSColor { TrackerRenderer.groupColor(groupColor) }
}
