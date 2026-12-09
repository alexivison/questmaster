import AppKit
import QuestmasterCore
import SwiftUI

/// One session's row, as the v10 design draws it, in one of four variants (`DashboardRowVariant`). A master: a header line (title, project, state,
/// a rule, its health bar, its worker count, the age clock) over its round portrait, its latest message and its pull requests; in the selected
/// group it is its header line alone (title, project, rule, worker count, age), with no state tag, since the state shows through the rings. A
/// worker: its small plate (portrait with its ring, title, turn time, health bar, the model pill under it), its newest feed lines and, outside
/// the selected group, its pull requests; in the selected group the log takes their width. A click selects the row at once and a double click
/// jumps to the session; a pull request's own click wins over both. The row is one stop of the cursor and one slice of its group's panel: the
/// group of the cursor row is lit (`DashboardLook.groupIsLit`) while the page has the keys, wherever they are, and the cursor row is one step
/// lighter on top only while the list has them. The pointer shows the standard hover outline on the row under it and moves no cursor. What the row draws never moves with the lit panel.
struct DashboardRowView: View, Equatable {
    let entry: DashboardRowEntry
    let rendered: TrackerRenderedSession
    /// How the row draws: its group is the selected one or not. A selection change redraws only the rows whose variant changed.
    let variant: DashboardRowVariant
    /// The cursor is on this row; it shows only while `areaFocused` (the sessions list has the keys).
    let isCursor: Bool
    /// This row's group takes the panel surface (`DashboardLook.groupIsLit`): the session the dock shows is in it. A row of another group
    /// is unlit before and after the keys move, so it does not draw again.
    let groupLit: Bool
    let areaFocused: Bool
    /// The sessions list's width: a worker's log column wraps and cuts at the width its variant leaves (`DashboardLayout.workerTextWidth`).
    let listWidth: CGFloat
    /// Whether a group stands above this one: the gap between groups goes on top.
    let followsGroup: Bool
    /// The pointer drawn over the row, for the renders.
    var previewHovered = false
    /// Tells the list where the row stands, so it can hold a row in place or bring the cursor's into view; nil in a render.
    var scroller: DashboardListScroller?
    /// A click on the row with its count (1, or 2 on the second click of a double click).
    let onClick: (String, Int) -> Void
    let onOpenPullRequest: (URL) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entry == rhs.entry
            && lhs.variant == rhs.variant
            && lhs.isCursor == rhs.isCursor
            && lhs.groupLit == rhs.groupLit
            && lhs.areaFocused == rhs.areaFocused
            && lhs.listWidth == rhs.listWidth
            && lhs.followsGroup == rhs.followsGroup
            && lhs.previewHovered == rhs.previewHovered
            && lhs.rendered.status.kind == rhs.rendered.status.kind
            && lhs.rendered.groupColor == rhs.rendered.groupColor
    }

    private var row: DashboardRow { entry.row }
    private var isMaster: Bool { row.kind == .master }
    private var title: String { row.session.title.isEmpty ? row.id : row.session.title }
    private var projectColor: Color { TrackerNameplateColor.barLightness(rendered.groupColor).swiftUI }
    private var barColor: NSColor { TrackerNameplateColor.barLightness(rendered.groupColor) }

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
                // Under a master's portrait the hairline starts at its centre; in the selected group, where the master is a header, it runs from the
                // row's own edge.
                Rectangle()
                    .fill(AppPalette.lineSoftSubtle.swiftUI)
                    .frame(height: Token.Size.divider)
                    .padding(.leading, variant == .workerFocused ? 0 : DashboardLayout.rowPadding + (variant == .worker ? DashboardLayout.workerRuleInset : 0))
                    .padding(.trailing, variant == .workerFocused ? 0 : DashboardLayout.rowPadding)
            }
            content
        }
        .padding(.horizontal, DashboardLayout.rowInset(for: variant))
        .background { panelSlice }
        .padding(.top, followsGroup ? DashboardLayout.groupSpacing : 0)
    }

    /// A hairline above every worker row but the first of the selected group, whose master above it is only a header.
    private var showsHairline: Bool {
        !entry.isFirstInGroup && !(variant == .workerFocused && entry.followsMaster)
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
        .accessibilityLabel("\(title), \(rendered.status.classification.label)")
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
    }

    private var masterContent: some View {
        VStack(alignment: .leading, spacing: DashboardLayout.masterTextGap) {
            headerLine
                .allowsHitTesting(false)
            if variant.showsMasterBody {
                HStack(alignment: .top, spacing: DashboardLayout.columnSpacing) {
                    portrait
                        .allowsHitTesting(false)
                    messageColumn
                    pullRequestColumn
                }
            }
        }
    }

    /// `Title · Project · [State](turn)` (the state only while the group is not the selected one), a rule out to the right, then the items at the
    /// far end with a dot between each: the health bar (also only outside the selected group), the worker count (when the group has workers),
    /// the age clock.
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
            if variant.showsHeaderDetail {
                DashboardHeaderDot()
                DashboardStateTag(session: row.session, status: rendered.status, timeColor: AppPalette.muted)
            }
            Rectangle()
                .fill(AppPalette.lineSoftSubtle.swiftUI)
                .frame(height: Token.Size.divider)
            headerEnd
        }
        .frame(height: DashboardLayout.stateLineHeight)
    }

    @ViewBuilder
    private var headerEnd: some View {
        if variant.showsHeaderDetail {
            DashboardHeaderHealthBar(score: row.session.healthScore)
                .equatable()
            if entry.workerCount > 0 || row.session.createdAt != nil {
                DashboardHeaderDot()
            }
        }
        if entry.workerCount > 0 {
            DashboardWorkerCount(count: entry.workerCount)
            if row.session.createdAt != nil {
                DashboardHeaderDot()
            }
        }
        DashboardAgeClock(session: row.session)
    }

    private var workerContent: some View {
        HStack(alignment: .top, spacing: 0) {
            plateColumn
                .allowsHitTesting(false)
                .padding(.leading, DashboardLayout.workerIndent(for: variant))
            textColumn
                .padding(.leading, DashboardLayout.rowPlateToText)
                .padding(.top, DashboardLayout.workerTextTopInset)
            if variant.showsPullRequests {
                pullRequestColumn
                    .padding(.top, DashboardLayout.workerTextTopInset)
                    .padding(.trailing, DashboardLayout.workerPullRequestShift)
            }
        }
    }

    /// The round portrait with its agent badge, which hangs into the row's padding.
    private var portrait: some View {
        TrackerPortraitOnly(
            session: row.session, isMaster: true, barColor: barColor, diameter: DashboardLayout.masterPortraitDiameter
        )
    }

    /// A worker's plate, and the model pill under it, right-aligned to the plate's edge.
    private var plateColumn: some View {
        VStack(alignment: .trailing, spacing: DashboardLayout.svgRowPillGap) {
            DashboardRowPlate(worker: row.session, title: title, barColor: barColor)
            if !row.runtime.isEmpty {
                DashboardModelPill(parts: row.runtime)
                    .frame(maxWidth: DashboardLayout.rowPlateWidth - Space.row, alignment: .trailing)
            }
        }
        .frame(width: DashboardLayout.rowPlateWidth, alignment: .topTrailing)
    }

    /// A master's latest message beside its portrait, with no time column, so it starts `masterTextGap` from the portrait's frame, and cut at
    /// `masterLineLimit` lines: upright in the body grey when it is the turn-end reply, italic and dimmer when it is a mid-turn message or the
    /// narration. It ends `textGutter` short of the pull request column.
    private var messageColumn: some View {
        Text(row.message)
            .font((row.messageIsFinal ? AppFonts.dashboardChat : AppFonts.dashboardMessage).swiftUI)
            .foregroundStyle((row.messageIsFinal ? AppPalette.muted : AppPalette.dim).swiftUI)
            .lineLimit(DashboardModel.masterLineLimit)
            .truncationMode(.tail)
            .lineSpacing(WorkerChatLineStyle.dashboard.lineSlack)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.leading, DashboardLayout.masterTextGap - DashboardLayout.columnSpacing)
            .padding(.trailing, DashboardLayout.textGutter - DashboardLayout.columnSpacing)
            .allowsHitTesting(false)
    }

    /// A worker's newest feed lines beside its plate: ending where a master's message does (`textGutter` short of a master's pull request
    /// column) while the row shows pull requests, else at the row's padding.
    private var textColumn: some View {
        VStack(alignment: .leading, spacing: WorkerChatLineStyle.dashboard.itemGap) {
            ForEach(textLines) { entry in
                // A line has a click of its own (it opens a cut line in the Worker Log); here the row's click is the one.
                WorkerChatLineView(line: entry.line, style: .dashboard, lineLimit: entry.lineLimit)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(.trailing, variant.showsPullRequests ? DashboardLayout.textGutter - DashboardLayout.workerPullRequestShift : 0)
    }

    /// The entries that fit the row, each with the lines it takes at the column's width.
    private var textLines: [DashboardTextLine] {
        let textWidth = DashboardLayout.workerTextWidth(listWidth: listWidth, variant: variant) - WorkerChatLineStyle.dashboard.timeColumnWidth
        return DashboardModel.workerTextLines(from: row.lines) { DashboardLineMeasure.lineCount(of: $0, width: textWidth) }
    }

    /// Every pull request the session watches, one fixed width at the row's right edge: the row grows to fit them.
    private var pullRequestColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(row.pullRequests, id: \.pullRequest.key) { pull in
                WatcherRow(
                    row: pull,
                    look: pull.look(isCursor: false, areaFocused: areaFocused),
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
        .frame(width: DashboardLayout.pullRequestColumnWidth(listWidth: listWidth), alignment: .topLeading)
    }
}

/// The detail pane: the session under the keyboard cursor. Its plate (portrait, project, id, title with the turn's time, health bar) and a line
/// with the age and the model pill (a worker's also its state) stay at the top; under them the pull requests (a master's: every one of its group,
/// each tagged with its session) and then a master's chat or a worker's Worker Log scroll together. The pane follows the cursor, never the pointer, and scrolls under its keys (`scroll`).
struct DashboardPaneView: View {
    let pane: DashboardPane?
    let rendered: TrackerRenderedSession?
    /// The pane has the keys: its frame lifts one step, as a focused dock panel's does.
    let hasKeys: Bool
    /// The scroll the pane's keys last asked for (`DashboardNavigator.paneScroll`).
    var scroll: DashboardPaneScroll?
    /// The message field at the pane's foot.
    let compose: DashboardComposeBinding
    let onOpenPullRequest: (URL) -> Void

    var body: some View {
        Group {
            if let pane, let rendered {
                VStack(alignment: .leading, spacing: DashboardLayout.paneSpacing) {
                    plate(pane, rendered)
                    stateLine(pane, rendered)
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
                    DashboardComposeView(sessionID: pane.entry.id, chatShowsOutcome: pane.showsChat, binding: compose)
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
    private func plate(_ pane: DashboardPane, _ rendered: TrackerRenderedSession) -> some View {
        if pane.isMaster {
            // The portrait stands on the content's left edge; the badge hangs outside it.
            DashboardMasterPlate(rendered: rendered, projectName: pane.entry.projectName, width: DashboardLayout.paneContentWidth)
                .frame(width: DashboardLayout.paneContentWidth, alignment: .leading)
        } else {
            DashboardWorkerPlate(
                worker: pane.row.session, title: pane.row.session.title.isEmpty ? pane.row.id : pane.row.session.title,
                barColor: TrackerNameplateColor.barLightness(rendered.groupColor), width: DashboardLayout.paneContentWidth
            )
            .frame(width: DashboardLayout.paneContentWidth, alignment: .leading)
        }
    }

    /// The clock, the state (a worker's only: a master's state shows through its ring) and, at the right, the model pill. When model and effort do
    /// not fit beside the clock and state the pill drops to its own line under them, right-aligned; only there may the model's middle be cut.
    private func stateLine(_ pane: DashboardPane, _ rendered: TrackerRenderedSession) -> some View {
        let clockAndState = HStack(spacing: Space.item) {
            DashboardAgeClock(session: pane.row.session)
            if !pane.isMaster {
                DashboardStateTag(session: pane.row.session, status: rendered.status, timeColor: AppPalette.muted)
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
            switch pane.body {
            case .conversation(let chat):
                let portrait = SessionPortrait(session: pane.row.session)
                DashboardSectionHeader(title: "Log").columnRole(.logHeader)
                DashboardLogArea {
                    VStack(alignment: .leading, spacing: DashboardLayout.chatEntrySpacing) {
                        ForEach(chat.items) { item in
                            DashboardChatEntryView(item: item, portrait: portrait)
                                .equatable()
                        }
                    }
                }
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
    let runtime: RuntimeStore
    let navigation: NavigationStore
    let store: DashboardStore
    let onJump: (String) -> Void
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
        let rendered = renderedSessions()
        return ZStack(alignment: .topLeading) {
            HStack(alignment: .top, spacing: DashboardLayout.columnGap) {
                if sidebarShown {
                    DashboardSidebarView(store: store, navigation: navigation, onJump: onJump)
                        .equatable()
                }
                VStack(alignment: .leading, spacing: DashboardLayout.summaryBarGap) {
                    DashboardSummaryBar(store: store, summary: store.page.summary)
                    list(rendered, listWidth: listWidth)
                }
                let pane = store.pane
                DashboardPaneView(
                    pane: pane,
                    rendered: pane.flatMap { rendered[$0.entry.id] },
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
    private func list(_ rendered: [String: TrackerRenderedSession], listWidth: CGFloat) -> some View {
        if store.page.isEmpty {
            EmptyState()
        } else {
            DashboardListView(
                page: store.page,
                rendered: rendered,
                navigator: store.navigator,
                areaFocused: store.navigator.hasKeys(.sessions, modalDrawn: navigation.isModalDrawn),
                modalDrawn: navigation.isModalDrawn,
                listWidth: listWidth,
                onClick: click,
                onOpenPullRequest: onOpenPullRequest
            )
            // Nothing in the list draws past its own frame, so no row reaches under the pane.
            .frame(width: listWidth)
            .clipped()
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

/// The sessions list: every row of every group, in a scroll view that follows the cursor. The rows sit in a plain stack, not a lazy one: the
/// page lists a few dozen sessions, so laziness saves nothing, and a `LazyVStack` estimates the heights of the rows it has not drawn and
/// places them again as it learns them. That cycle (measure, place, update item phases) ran for minutes on the main thread while the
/// list scrolled (the hang of 2026-12-08). A plain stack lays every row out once and measures nothing twice.
///
/// The group of the cursor is the selected one, and its rows draw in their focused variants (`DashboardRowVariant`). When the selection moves
/// to another group the list holds one row in place on screen (`DashboardListScroller`), and the cursor's row is brought into view.
struct DashboardListView: View {
    let page: DashboardPage
    let rendered: [String: TrackerRenderedSession]
    let navigator: DashboardNavigator
    let areaFocused: Bool
    /// A modal is drawn over the page: it takes the keys from every area, and no group is lit.
    let modalDrawn: Bool
    /// The list's width, from which a worker's log column takes its own (`DashboardLayout.workerTextWidth`).
    let listWidth: CGFloat
    /// A click on a row with its count (1, or 2 on the second click of a double click).
    let onClick: (String, Int) -> Void
    let onOpenPullRequest: (URL) -> Void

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
    }

    var body: some View {
        let entries = page.entries
        let cursorGroupID = entries.first { $0.id == navigator.cursorID }?.groupID
        ListScrollView(indicators: .never, fadesTopWhileScrolled: true) {
            // The rows are the stack's own children.
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    if let session = rendered[entry.id] {
                        let selected = entry.groupID == cursorGroupID
                        DashboardRowView(
                            entry: entry,
                            rendered: session,
                            variant: DashboardRowVariant(kind: entry.row.kind, inSelectedGroup: selected),
                            isCursor: navigator.isRowCursor(entry.id),
                            groupLit: DashboardLook.groupIsLit(containsCursor: selected, modalDrawn: modalDrawn),
                            areaFocused: areaFocused,
                            listWidth: listWidth,
                            followsGroup: index > 0 && entry.isFirstInGroup,
                            scroller: scroller,
                            onClick: onClick,
                            onOpenPullRequest: onOpenPullRequest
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
        .onChange(of: navigator.openCount) { _, _ in openedWithCursor() }
    }
}

/// What the Dashboard page reads and what its clicks do, handed to the shell when it builds the window.
struct DashboardWiring {
    let navigation: NavigationStore
    let store: DashboardStore
    let onJump: (String) -> Void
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
