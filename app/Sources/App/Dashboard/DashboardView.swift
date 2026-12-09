import AppKit
import QuestmasterCore
import SwiftUI

/// One session's row, as the v4 design draws it. A master: a header line (title, project, state, a rule, the age clock) over its round
/// portrait, its latest message and its pull requests. A worker: its small portrait, a meta block (name, model and effort, state), its newest
/// feed lines and its pull requests. No plate, health bar or pill: those are the pane's. A click selects the row at once and a double click
/// jumps to the session; a pull request's own click wins over both. The row is one stop of the cursor and one slice of its group's panel: the
/// group of the cursor row is lit (`DashboardLook.groupIsLit`) while the page has the keys, wherever they are, and the cursor row is one step
/// lighter on top only while the list has them. The pointer shows the standard hover outline on the row under it and moves no cursor. What the row draws never moves with the lit panel.
struct DashboardRowView: View, Equatable {
    let entry: DashboardRowEntry
    let rendered: TrackerRenderedSession
    /// The cursor is on this row; it shows only while `areaFocused` (the sessions list has the keys).
    let isCursor: Bool
    /// The keys are in this row's pull request section, on the drawn pull request at this index: that one shows the cursor, not the row.
    var pullRequestCursor: Int?
    /// This row's group takes the panel surface (`DashboardLook.groupIsLit`): the session the dock shows is in it. A row of another group
    /// is unlit before and after the keys move, so it does not draw again.
    let groupLit: Bool
    let areaFocused: Bool
    /// The width of a worker's log column (`DashboardLayout.workerTextWidth`): the entries wrap and cut at it.
    let textWidth: CGFloat
    /// Whether a group stands above this one: the gap between groups goes on top.
    let followsGroup: Bool
    /// The pointer drawn over the row, for the renders.
    var previewHovered = false
    /// A click on the row with its count (1, or 2 on the second click of a double click).
    let onClick: (String, Int) -> Void
    let onOpenPullRequest: (URL) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entry == rhs.entry
            && lhs.isCursor == rhs.isCursor
            && lhs.pullRequestCursor == rhs.pullRequestCursor
            && lhs.groupLit == rhs.groupLit
            && lhs.areaFocused == rhs.areaFocused
            && lhs.textWidth == rhs.textWidth
            && lhs.followsGroup == rhs.followsGroup
            && lhs.previewHovered == rhs.previewHovered
            && lhs.rendered.status.kind == rhs.rendered.status.kind
            && lhs.rendered.groupColor == rhs.rendered.groupColor
    }

    private var row: DashboardRow { entry.row }
    private var isMaster: Bool { row.kind == .master }
    private var title: String { row.session.title.isEmpty ? row.id : row.session.title }
    private var projectColor: Color { TrackerNameplateColor.barLightness(rendered.groupColor).swiftUI }

    #if DEBUG
    /// How many times a row's body has run; the scroll self-test reads it to see that scrolling draws no row again.
    @MainActor static var bodyEvaluations = 0
    #endif

    var body: some View {
        #if DEBUG
        let _ = { Self.bodyEvaluations += 1 }()
        #endif
        VStack(spacing: 0) {
            if !entry.isFirstInGroup {
                // The hairline runs the worker section's length: from under the master portrait's centre to the row's right end.
                Rectangle()
                    .fill(AppPalette.lineSoftSubtle.swiftUI)
                    .frame(height: Token.Size.divider)
                    .padding(.leading, DashboardLayout.rowPadding + DashboardLayout.workerRuleInset)
            }
            content
        }
        .background { panelSlice }
        .padding(.top, followsGroup ? DashboardLayout.groupSpacing : 0)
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
        .padding(DashboardLayout.rowPadding)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        // The click target is the row's own layer under its content, and it carries the row's look and hover too. The content over it takes
        // no hits except the pull requests, whose own click wins over it, so nothing in front hides it.
        .background { clickTarget }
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
            HStack(alignment: .top, spacing: DashboardLayout.columnSpacing) {
                portrait
                    .allowsHitTesting(false)
                messageColumn
                pullRequestColumn
            }
        }
    }

    /// `Title · Project · [State](turn)`, a rule out to the right, and the age clock at the far right.
    private var headerLine: some View {
        HStack(spacing: Space.item) {
            Text(title)
                .font(AppFonts.dashboardTitle.swiftUI)
                .foregroundStyle(AppPalette.text.swiftUI)
                .lineLimit(1)
                .truncationMode(.tail)
            dot
            Text(entry.projectName)
                .font(AppFonts.chat.swiftUI)
                .foregroundStyle(projectColor)
                .lineLimit(1)
                .truncationMode(.tail)
            dot
            DashboardStateTag(session: row.session, status: rendered.status, timeColor: AppPalette.muted)
            Rectangle()
                .fill(AppPalette.line.swiftUI)
                .frame(height: Token.Size.divider)
            DashboardAgeClock(session: row.session)
        }
        .frame(height: DashboardLayout.stateLineHeight)
    }

    private var dot: some View {
        Text("\u{00B7}")
            .font(AppFonts.chat.swiftUI)
            .foregroundStyle(AppPalette.line.swiftUI)
            .fixedSize()
    }

    private var workerContent: some View {
        HStack(alignment: .top, spacing: 0) {
            portrait
                .allowsHitTesting(false)
                .padding(.leading, DashboardLayout.workerIndent)
            workerMeta
                .allowsHitTesting(false)
                .frame(width: DashboardLayout.workerMetaWidth, alignment: .topLeading)
                .padding(.leading, DashboardLayout.workerMetaGap)
            textColumn
                .padding(.leading, DashboardLayout.columnSpacing)
            pullRequestColumn
                .padding(.trailing, DashboardLayout.workerPullRequestShift)
        }
    }

    /// The round portrait with its agent badge, which hangs into the row's padding.
    private var portrait: some View {
        TrackerPortraitOnly(
            session: row.session, isMaster: isMaster, barColor: TrackerNameplateColor.barLightness(rendered.groupColor),
            diameter: isMaster ? DashboardLayout.masterPortraitDiameter : DashboardLayout.workerPortraitDiameter
        )
    }

    /// A worker's name, its model and effort, and its state with the turn's time.
    private var workerMeta: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(AppFonts.dashboardChat.swiftUI)
                .foregroundStyle(AppPalette.text.swiftUI)
                .lineLimit(1)
                .truncationMode(.tail)
            if !row.runtime.isEmpty {
                DashboardRuntimeText(parts: row.runtime, color: AppPalette.textMeta)
            }
            DashboardStateTag(session: row.session, status: rendered.status)
        }
    }

    /// A master's latest message beside its portrait: italic, with no time column, so it starts `masterTextGap` from the portrait's frame, and cut at
    /// `masterLineLimit` lines. It ends `textGutter` short of the pull request column.
    private var messageColumn: some View {
        Text(row.message)
            .font(AppFonts.dashboardMessage.swiftUI)
            .foregroundStyle(AppPalette.muted.swiftUI)
            .lineLimit(DashboardModel.masterLineLimit)
            .truncationMode(.tail)
            .lineSpacing(WorkerChatLineStyle.dashboard.lineSlack)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.leading, DashboardLayout.masterTextGap - DashboardLayout.columnSpacing)
            .padding(.trailing, DashboardLayout.textGutter - DashboardLayout.columnSpacing)
            .allowsHitTesting(false)
    }

    /// A worker's newest feed lines beside its meta block, ending where a master's message does (`textGutter` short of a master's pull request column).
    private var textColumn: some View {
        VStack(alignment: .leading, spacing: WorkerChatLineStyle.dashboard.itemGap) {
            ForEach(textLines) { entry in
                // A line has a click of its own (it opens a cut line in the Worker Log); here the row's click is the one.
                WorkerChatLineView(line: entry.line, style: .dashboard, lineLimit: entry.lineLimit)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(.trailing, DashboardLayout.textGutter - DashboardLayout.workerPullRequestShift)
    }

    /// The entries that fit the row, each with the lines it takes at the column's width.
    private var textLines: [DashboardTextLine] {
        let textWidth = textWidth - WorkerChatLineStyle.dashboard.timeColumnWidth
        return DashboardModel.workerTextLines(from: row.lines) { DashboardLineMeasure.lineCount(of: $0, width: textWidth) }
    }

    /// The pull requests the session watches, two at most with `+N more` under them: one fixed width at the row's right edge, so every row's column starts at the same x.
    private var pullRequestColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(row.visiblePullRequests.enumerated()), id: \.element.pullRequest.key) { index, pull in
                WatcherRow(
                    row: pull,
                    look: pull.look(isCursor: pullRequestCursor == index, areaFocused: areaFocused),
                    horizontalInset: 0,
                    style: .dashboard,
                    action: {
                        if let url = pull.url {
                            onOpenPullRequest(url)
                        }
                    }
                )
            }
            // No link and no key: the pane lists every pull request.
            if let more = row.morePullRequestsLabel {
                Text(more)
                    .font(AppFonts.dashboardChat.swiftUI)
                    .foregroundStyle(AppPalette.textMeta.swiftUI)
                    .padding(.leading, DashboardLayout.moreLabelInset)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: DashboardLayout.pullRequestColumnWidth, alignment: .topLeading)
    }
}

/// The detail pane: the session under the keyboard cursor. Its plate (portrait, project, id, title, health bar) and a line with the age, the
/// state and the model pill stay at the top; under them a master's latest message and workers, or a worker's Worker Log, then its pull
/// requests, scroll together. The pane follows the cursor, never the pointer, and scrolls under its keys (`scroll`).
struct DashboardPaneView: View {
    let pane: DashboardPane?
    let rendered: TrackerRenderedSession?
    /// The pane has the keys: its frame lifts one step, as a focused dock panel's does.
    let hasKeys: Bool
    /// The scroll the pane's keys last asked for (`DashboardNavigator.paneScroll`).
    var scroll: DashboardPaneScroll?
    /// The message field at the pane's foot.
    let compose: DashboardComposeBinding
    /// A click on a worker of the Workers section: the page selects that worker's row, as a click on the row does.
    let onSelect: (String) -> Void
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
                barColor: TrackerNameplateColor.barLightness(rendered.groupColor), isPaneHeader: true, width: DashboardLayout.paneContentWidth
            )
            .frame(width: DashboardLayout.paneContentWidth, alignment: .leading)
        }
    }

    /// The clock, the state and, at the right, the model pill. When model and effort do not fit beside the clock and state the pill drops to its own
    /// line under them, right-aligned; only there may the model's middle be cut.
    private func stateLine(_ pane: DashboardPane, _ rendered: TrackerRenderedSession) -> some View {
        let clockAndState = HStack(spacing: Space.item) {
            DashboardAgeClock(session: pane.row.session)
            DashboardStateTag(session: pane.row.session, status: rendered.status, timeColor: AppPalette.muted)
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

    /// The scrolling column (`DashboardPaneColumn`, the v8 design): a master's Workers and Pull Requests (a worker's Pull Requests) at the top, then
    /// the Log, which takes the rest of the scroll area down to the message field with its entries standing at its foot (`DashboardLogArea`).
    @ViewBuilder
    private func column(_ pane: DashboardPane, viewportHeight: CGFloat) -> some View {
        DashboardPaneColumn(viewportHeight: viewportHeight) {
            workersSection(pane)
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
                            .font(AppFonts.dashboardMessage.swiftUI)
                            .foregroundStyle(AppPalette.muted.swiftUI)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    /// A master's workers as compact plates: portrait, title, id and health bar. A click selects the worker.
    @ViewBuilder
    private func workersSection(_ pane: DashboardPane) -> some View {
        if !pane.workers.isEmpty {
            VStack(alignment: .leading, spacing: DashboardLayout.svgSectionHeaderGap) {
                DashboardSectionHeader(title: "Workers", trailing: "\(pane.workers.count)")
                VStack(alignment: .leading, spacing: DashboardLayout.workerPlateGap) {
                    ForEach(pane.workers) { worker in
                        DashboardWorkerPlate(
                            worker: worker.session, title: worker.session.title.isEmpty ? worker.id : worker.session.title,
                            barColor: TrackerNameplateColor.barLightness(rendered?.groupColor ?? AppPalette.line), width: DashboardLayout.paneContentWidth
                        )
                        .frame(width: DashboardLayout.paneContentWidth, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { onSelect(worker.id) }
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

    var body: some View {
        GeometryReader { proxy in
            let sidebarShown = DashboardSidebarVisibility.shows(pageWidth: proxy.size.width)
            page(sidebarShown: sidebarShown, listWidth: DashboardLayout.listWidth(pageWidth: proxy.size.width, sidebarShown: sidebarShown))
        }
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
                    onSelect: { click($0, count: 1) },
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
                textWidth: DashboardLayout.workerTextWidth(listWidth: listWidth),
                onClick: click,
                onOpenPullRequest: onOpenPullRequest
            )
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
struct DashboardListView: View {
    let page: DashboardPage
    let rendered: [String: TrackerRenderedSession]
    let navigator: DashboardNavigator
    let areaFocused: Bool
    /// A modal is drawn over the page: it takes the keys from every area, and no group is lit.
    let modalDrawn: Bool
    /// The width of a worker's log column, from the list's width (`DashboardLayout.workerTextWidth`).
    let textWidth: CGFloat
    /// A click on a row with its count (1, or 2 on the second click of a double click).
    let onClick: (String, Int) -> Void
    let onOpenPullRequest: (URL) -> Void

    var body: some View {
        let entries = page.entries
        let cursorGroupID = entries.first { $0.id == navigator.cursorID }?.groupID
        ScrollViewReader { proxy in
            ListScrollView(indicators: .never, fadesTopWhileScrolled: true) {
                // The rows are the stack's own children, so the cursor's can be scrolled to.
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        if let session = rendered[entry.id] {
                            DashboardRowView(
                                entry: entry,
                                rendered: session,
                                isCursor: navigator.isRowCursor(entry.id),
                                pullRequestCursor: navigator.pullRequestCursor(in: entry.id),
                                groupLit: DashboardLook.groupIsLit(containsCursor: entry.groupID == cursorGroupID, modalDrawn: modalDrawn),
                                areaFocused: areaFocused,
                                textWidth: textWidth,
                                followsGroup: index > 0 && entry.isFirstInGroup,
                                onClick: onClick,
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

    private func scroll(_ proxy: ScrollViewProxy, to id: String?) {
        guard let id else {
            return
        }
        proxy.scrollTo(id)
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
