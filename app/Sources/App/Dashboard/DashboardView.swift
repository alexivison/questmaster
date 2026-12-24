import AppKit
import QuestmasterCore
import SwiftUI
import WebKit

/// One session's row. A **master's** is its block (portrait with the turn's time under it, title, health bar, model pill, the project and age pills) and its latest
/// message in a bubble beside it, the same in an expanded card and a collapsed one (the v2 design, 2026-12-23). A **worker's** in an expanded card is its head
/// (a small portrait, beside it `title · model · effort · time` over the health bar) and under that its newest log lines (the design
/// `Dashboard View`); in a collapsed card it is a compact item. The group's pull requests and artifacts are not the row's: they stand in the group's right
/// column (`DashboardGroupView`). While the list is too narrow for that column each row draws its own pull requests as count chips
/// (`DashboardPullRequestChipsView`). A row is a frame, its content and its padding, and draws nothing outside it: the group places it (a worker's frame stands
/// `workerInset` in from the card's edge) and draws the panel under it. The row draws the same whether or not its group is selected. A click selects the row at
/// once and a double click jumps to the session. The row is one stop of the cursor: a worker's row is outlined (the standard `controlBorder` outline, no fill)
/// when it has the cursor, only while the list has the keys, and the shown row wears the highlight fill, which stays while the keys are elsewhere. The pointer
/// shows the outline alone on the row under it and moves no cursor. A master's row has no outline: it wraps its whole card.
struct DashboardRowView: View, Equatable {
    let entry: DashboardRowEntry
    /// The cursor is on this row; it shows only while `areaFocused` (the sessions list has the keys).
    let isCursor: Bool
    /// The pane shows this row's session: its `item` fill stays while the keys are elsewhere.
    let isShown: Bool
    let areaFocused: Bool
    /// The sessions list's width, which decides whether the group's right column stands (else the header draws the pull request chips).
    let listWidth: CGFloat
    /// The kinds of content the list's cards draw: with pull requests hidden, a narrow list's count chips go too (`DashboardGroupColumns.showsPullRequestChips`).
    var cardContent: Set<DashboardCardContent> = DashboardCardContent.all
    /// The form of the row's card (`DashboardCardForm`): a collapsed card's worker is an item.
    var form: DashboardCardForm = .expanded
    /// A lone master has nothing under it, so its frame's bottom corners are the card's.
    let flushBottom: Bool
    /// The surface the row's card draws on (`DashboardLook.groupSurface`): the fills of the row's pieces take their greys from it, so they keep their step above the lit
    /// card's raised background. An input of the row, so a card lighting or unlighting redraws it.
    let surface: SurfaceLevel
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
            && lhs.isShown == rhs.isShown
            && lhs.areaFocused == rhs.areaFocused
            && lhs.listWidth == rhs.listWidth
            && lhs.cardContent == rhs.cardContent
            && lhs.form == rhs.form
            && lhs.flushBottom == rhs.flushBottom
            && lhs.surface == rhs.surface
            && lhs.previewHovered == rhs.previewHovered
    }

    private var row: DashboardRow { entry.row }
    /// What the row draws. The views below read this alone, never the session, so a field that is not in it cannot be drawn.
    private var drawn: DashboardRow.Drawn { row.drawn }
    private var isMaster: Bool { row.kind == .master }
    /// A worker of a collapsed card: a compact item, with no header line and no log lines.
    private var isItem: Bool { form.isCollapsed && !isMaster }
    private var title: String { drawn.displayTitle }
    private var status: TrackerStatusStyle { drawn.statusStyle }
    private var projectColor: Color { drawn.barColor.swiftUI }
    private var barColor: NSColor { drawn.barColor }
    /// Whether the row draws the pull request count chips: the list is too narrow for the group's right column (`DashboardPageGeometry.groupColumnShown`), on every
    /// row alike, and pull requests are not hidden from the cards.
    private var showsChips: Bool {
        DashboardGroupColumns.showsPullRequestChips(columnShown: DashboardPageGeometry.groupColumnShown(listWidth: Double(listWidth)), shown: cardContent)
    }
    /// The radii of the row's frame: the group panel's on the corners it shares with it (the top of a master, the bottom of a lone master), else the
    /// frame's own.
    private var frameRadii: RectangleCornerRadii {
        let top = entry.isFirstInGroup ? DashboardLayout.groupRadius : DashboardLayout.frameRadius
        let bottom = flushBottom ? DashboardLayout.groupRadius : DashboardLayout.frameRadius
        return RectangleCornerRadii(topLeading: top, bottomLeading: bottom, bottomTrailing: bottom, topTrailing: top)
    }

    var body: some View {
        content
            .frame(maxWidth: isItem ? nil : .infinity, alignment: .topLeading)
            .background {
                if let scroller {
                    DashboardRowProbe(rowID: row.id, scroller: scroller)
                }
            }
    }

    /// The pointer is over a worker's frame (a master's is the group's: its card's own part). The row owns it so its content takes the highlight's level too.
    @State private var pointerOver = false

    /// The look the row's frame draws: a master's row none (its outlines wrap its card, and its card's panel is the shown master's mark, with no fill of its own:
    /// decided 2026-12-17), a worker's its cursor, shown and pointer marks.
    private var look: RowLook {
        isMaster
            ? .rest
            : DashboardLook.row(isCursor: isCursor, isShown: isShown, areaFocused: areaFocused).underPointer(pointerOver || previewHovered)
    }

    /// The surface the row's content stands on: its own fill when it has one (the shown row's highlight fill), else the card's.
    private var contentSurface: SurfaceLevel { DashboardLook.rowSurface(group: surface, look: look) }

    /// The Log lines' style, their times in the `line` grey stepped to the surface the row's content stands on, as the card's dots are, so a time keeps its
    /// step above a lit card or the highlight fill (decided 2026-12-17, the user: "it's also almost impossible to see the time stamps of the master and
    /// worker log items on the list item, they should have their colors changed accordingly too").
    private var lineStyle: WorkerChatLineStyle {
        var style = WorkerChatLineStyle.dashboard
        style.timeColor = contentSurface.line
        return style
    }

    private var content: some View {
        rowContent
            // The row's content stands on its own fill when it has one (the shown row's highlight fill), else on the card's surface: a cursor or pointer outline brings none.
            .environment(\.surfaceLevel, contentSurface)
            .frame(maxWidth: isItem ? nil : .infinity, alignment: .topLeading)
            .padding(rowInsets)
            // The click target is the row's own frame, its content and padding, under its content, and it carries the row's look and hover too: the
            // cursor's fill and the hover outline are the frame itself, so they never reach a neighbour. The content over it takes no hits, so nothing
            // in front hides it.
            .background { clickTarget }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(title), \(row.status.label)")
            .accessibilityHint("Select session; open it with a double click")
            .accessibilityAddTraits(.isButton)
    }

    /// The master's block and bubble carry 5 under them, and its row adds 5 more, so what stands under it starts 10 below either. A collapsed card's items carry that
    /// last 5 themselves, so their master adds it only with nothing under it.
    private var rowInsets: EdgeInsets {
        if isItem {
            let pad = DashboardLayout.itemPadding
            return EdgeInsets(top: pad, leading: pad, bottom: pad, trailing: pad)
        }
        let pad = DashboardLayout.rowPadding
        let masterBottom = form.isCollapsed && !flushBottom ? 0 : Space.row
        return EdgeInsets(top: pad, leading: pad, bottom: isMaster ? masterBottom : pad, trailing: pad)
    }

    @ViewBuilder
    private var rowContent: some View {
        if isMaster {
            masterContent
                .allowsHitTesting(false)
        } else if isItem {
            itemBody
                .allowsHitTesting(false)
        } else {
            workerContent
                .allowsHitTesting(false)
        }
    }

    /// The first click selects at once; the second click of a double click jumps. The two gestures run together, so selecting does not wait
    /// out the double-click interval.
    private var clickTarget: some View {
        // A master's row draws only the highlight fill: its hover and cursor outline wrap the whole card (`DashboardGroupView`). The worker's row owns its pointer
        // (`pointerOver`), as the master's is the card's.
        return Color.clear
            .stateRow(look, cornerRadii: frameRadii, showsHover: false)
            .onHover { if !isMaster { pointerOver = $0 } }
            .onTapGesture { onClick(row.id, 1) }
            .simultaneousGesture(TapGesture(count: 2).onEnded { onClick(row.id, 2) })
            .contextMenu {
                Button("Edit Session…") {
                    onEditSession(row.id)
                }
            }
    }

    // MARK: - Master

    /// The master's block at the left and its message in a bubble beside it, or under the block in a list too narrow for that
    /// (`DashboardMasterBlock.bubbleBesideBlock`).
    @ViewBuilder
    private var masterContent: some View {
        if DashboardMasterBlock.bubbleBesideBlock(listWidth: Double(listWidth)) {
            HStack(alignment: .top, spacing: DashboardLayout.bubbleGap) {
                masterBlock
                messageBubble
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        } else {
            VStack(alignment: .leading, spacing: Space.row) {
                masterBlock
                messageBubble
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    /// The portrait with the turn's time under it, and beside it the title, the health bar, the model pill and the project and age pills, in a list too narrow
    /// for the right column with the pull request chips under them.
    private var masterBlock: some View {
        HStack(alignment: .top, spacing: DashboardLayout.blockPortraitToText) {
            VStack(spacing: Space.row) {
                TrackerPortraitOnly(
                    portrait: drawn.portrait, agent: drawn.agent, status: status, isMaster: true, barColor: barColor, diameter: DashboardLayout.masterPortraitDiameter
                )
                masterTime
            }
            .frame(width: DashboardLayout.masterPortraitDiameter, alignment: .top)
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(AppFonts.dashboardTitle.swiftUI)
                    .foregroundStyle(AppPalette.text.swiftUI)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(height: DashboardLayout.svgBlockTitleRowHeight, alignment: .top)
                DashboardHeaderHealthBar(score: drawn.healthScore, width: DashboardLayout.blockTextWidth)
                    .padding(.top, DashboardLayout.blockTitleToBar)
                masterFacts
                    .padding(.top, Space.item)
            }
            .frame(width: DashboardLayout.blockTextWidth, alignment: .leading)
        }
        .frame(width: DashboardLayout.blockWidth, alignment: .leading)
        .padding(.bottom, Space.row)
    }

    /// The turn's time, centred under the portrait while the session is mid-turn.
    private var masterTime: some View {
        TrackerElapsedTime(clock: drawn.clock) { time in
            if !time.isEmpty {
                Text(time)
                    .font(AppFonts.dashboardItem.swiftUI)
                    .foregroundStyle(AppPalette.textMeta.swiftUI)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(height: DashboardLayout.svgBlockTimeRowHeight)
            }
        }
    }

    /// The model and effort in their pill, then the project and age pills on a row of their own.
    private var masterFacts: some View {
        VStack(alignment: .leading, spacing: Space.row) {
            if !row.runtime.isEmpty {
                DashboardModelPill(parts: row.runtime)
            }
            HStack(spacing: Space.row) {
                if !entry.projectName.isEmpty {
                    DashboardProjectPill(name: entry.projectName, color: projectColor)
                }
                if let created = drawn.createdAt {
                    DashboardAgePill(createdAt: created, clockColor: AppPalette.textBody)
                }
            }
            .frame(height: DashboardLayout.pillHeight)
            if showsChips, !drawn.pullRequestChips.isEmpty {
                DashboardPullRequestChipsView(chips: drawn.pullRequestChips)
            }
        }
    }

    /// The latest message in a bubble (the chat's, square at the top left), with no time (decided 2026-12-23) and the block's room under it. The bubble is as wide
    /// as its text, up to the room beside the block, as the pane's chat bubbles are (`View.bubble`). Upright in the selected text grey when it is the turn-end
    /// reply, italic and dimmer when it is a mid-turn message or the narration. Nothing for a master that has said nothing.
    @ViewBuilder
    private var messageBubble: some View {
        if !row.message.isEmpty {
            Text(row.message)
                .font((row.messageIsFinal ? AppFonts.dashboardLog : AppFonts.dashboardLogMessage).swiftUI)
                .foregroundStyle((row.messageIsFinal ? AppPalette.text : AppPalette.dim).swiftUI)
                .lineLimit(DashboardModel.masterLineLimit)
                .truncationMode(.tail)
                .bubble(fill: AppPalette.item.swiftUI, squareCorner: .topLeading)
                .padding(.bottom, Space.row)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    // MARK: - Expanded worker

    /// The head, then the newest log lines across the row's whole width, their times under the portrait.
    private var workerContent: some View {
        VStack(alignment: .leading, spacing: DashboardLayout.workerHeadToLog) {
            HStack(alignment: .top, spacing: DashboardLayout.portraitToText) {
                TrackerPortraitOnly(
                    portrait: drawn.portrait, agent: drawn.agent, status: status, isMaster: false, barColor: barColor, diameter: DashboardLayout.workerPortraitDiameter
                )
                .frame(width: DashboardLayout.workerPortraitDiameter, alignment: .top)
                VStack(alignment: .leading, spacing: DashboardLayout.workerHeaderToBar) {
                    workerHeader
                    DashboardHeaderHealthBar(score: drawn.healthScore)
                        .offset(y: DashboardLayout.svgWorkerBarNudge)
                }
            }
            if !row.lines.isEmpty {
                textColumn
            }
        }
    }

    /// `title · model · effort · time`, and at the line's end the pull request chips when the list is too narrow for the group's column.
    private var workerHeader: some View {
        HStack(spacing: DashboardLayout.headerSpacing) {
            workerFacts
                .layoutPriority(1)
            Spacer(minLength: 0)
            if showsChips, !drawn.pullRequestChips.isEmpty {
                DashboardPullRequestChipsView(chips: drawn.pullRequestChips)
            }
        }
        .frame(height: DashboardLayout.svgWorkerHeaderHeight)
    }

    /// The facts the line has room for, whole or not at all (`DashboardHeaderFacts`): the fullest variant whose whole line fits the room the line
    /// leaves, else the title alone, which truncates at its tail.
    private var workerFacts: some View {
        let variants = DashboardHeaderFacts.worker(runtimeParts: row.runtime.count)
        return ViewThatFits(in: .horizontal) {
            ForEach(variants, id: \.self) { parts in
                if parts == variants.last {
                    factsLine(runtimeParts: parts)
                } else {
                    factsLine(runtimeParts: parts).fixedSize(horizontal: true, vertical: false)
                }
            }
        }
    }

    /// The title in the body grey, the model, the effort and the turn's time in the meta grey, a small diamond before each. The time shows while the worker
    /// is mid-turn and is never dropped for room.
    private func factsLine(runtimeParts: Int) -> some View {
        HStack(spacing: DashboardLayout.headerSpacing) {
            Text(title)
                .font(AppFonts.trackerTitle.swiftUI)
                .foregroundStyle(AppPalette.muted.swiftUI)
                .lineLimit(1)
                .truncationMode(.tail)
            if runtimeParts > 0 {
                DashboardHeaderDot()
                DashboardRuntimeLine(parts: Array(row.runtime.prefix(runtimeParts)))
            }
            TrackerElapsedTime(clock: drawn.clock) { time in
                if !time.isEmpty {
                    HStack(spacing: DashboardLayout.headerSpacing) {
                        DashboardHeaderDot()
                        Text(time)
                            .font(AppFonts.dashboardChat.swiftUI)
                            .foregroundStyle(AppPalette.textMeta.swiftUI)
                            .lineLimit(1)
                    }
                }
            }
            .fixedSize()
        }
    }

    /// A worker's newest feed entries, one line each, cut at the tail (decided 2026-12-16): the column's height is the entries' count
    /// alone, never a measure of their text.
    private var textColumn: some View {
        VStack(alignment: .leading, spacing: WorkerChatLineStyle.dashboard.itemGap) {
            ForEach(row.lines) { line in
                // A line has a click of its own (it opens a cut line in the Worker Log); here the row's click is the one.
                WorkerChatLineView(line: line, style: lineStyle, lineLimit: 1)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    // MARK: - Collapsed item

    /// A collapsed card's worker (the design `Collapsed Dashboard List Item`): the portrait with its ring and badge, and after it a column of three lines: the title with the turn's time,
    /// the health bar, and `model • effort`. The column is as tall as the portrait, and the log lines are not drawn.
    private var itemBody: some View {
        HStack(alignment: .top, spacing: DashboardLayout.itemPortraitToText) {
            TrackerPortraitOnly(
                portrait: drawn.portrait, agent: drawn.agent, status: status, isMaster: false, barColor: barColor, diameter: DashboardLayout.itemPortraitDiameter
            )
            .frame(width: DashboardLayout.itemPortraitDiameter, alignment: .top)
            VStack(alignment: .leading, spacing: 0) {
                itemTitleRow
                    .offset(y: DashboardLayout.svgItemTitleNudge)
                    .frame(height: DashboardLayout.svgItemTitleRowHeight, alignment: .top)
                DashboardHeaderHealthBar(score: drawn.healthScore, width: DashboardLayout.itemTextWidth)
                DashboardItemRuntimeLine(parts: row.runtime)
                    .offset(y: DashboardLayout.svgItemRuntimeNudge)
                    .frame(height: DashboardLayout.svgItemRuntimeRowHeight, alignment: .top)
            }
            .frame(width: DashboardLayout.itemTextWidth, alignment: .leading)
        }
    }

    /// The title in the body grey, cut at its tail, and the turn's time at the column's end (the health bar's) while the session is mid-turn.
    private var itemTitleRow: some View {
        HStack(spacing: 0) {
            Text(title)
                .font(AppFonts.trackerTitle.swiftUI)
                .foregroundStyle(AppPalette.muted.swiftUI)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            TrackerElapsedTime(clock: drawn.clock) { time in
                if !time.isEmpty {
                    Text(time)
                        .font(AppFonts.dashboardChat.swiftUI)
                        .foregroundStyle(AppPalette.textMeta.swiftUI)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.leading, DashboardLayout.itemTitleToTime)
                }
            }
            .layoutPriority(1)
        }
    }
}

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
    /// A pull request row's Open Diff, with its key and page.
    var onOpenPullRequestDiff: (String, URL) -> Void = { _, _ in }
    /// A click on an artifact of the Artifacts section: the right column's Artifacts panel opens it in its viewer.
    var onOpenArtifact: (String) -> Void = { _ in }
    /// A click on the Artifacts section's `+N`: the Artifacts panel opens on the list of the shown session's artifacts.
    var onShowArtifacts: (String) -> Void = { _ in }
    /// The `+N` drawn with the pointer over it, for the renders.
    var previewHoveredMore = false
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
                .padding(DashboardLayout.paneInset)
            } else if store.connection.awaitsFirstTracker {
                // The frame alone while the sessions are still coming.
                Color.clear
            } else {
                EmptyState()
            }
        }
        // The pane follows the column's drawn width, so closing the viewer narrows it over the step instead of snapping to 640.
        .modifier(DashboardColumnWidth(fallback: DashboardLayout.paneWidth))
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
                            hidden: pane.artifacts.hidden, onShow: { onShowArtifacts(pane.entry.id) }, previewHovered: previewHoveredMore,
                            isCursor: isCursor(.moreArtifacts)
                        )
                        .paneStop(.moreArtifacts)
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(pane.artifacts.rows) { row in
                        DashboardArtifactRow(row: row, onOpen: onOpenArtifact, isCursor: isCursor(.artifact(row.id)))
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
                            if let url = pull.url {
                                Button("Open Diff") { onOpenPullRequestDiff(pull.pullRequest.key, url) }
                                Button("Open in Browser") { onOpenPullRequest(url) }
                            }
                        }
                        .paneStop(.pullRequest(pull.pullRequest.key))
                    }
                }
            }
        }
    }
}

/// The page's bar over the sessions list. At the left the filter chips, one for each filter that is set (`Project: ...`, `Status: ...`, each value
/// in its own colour, the x clearing that whole filter); at the right the card form's switch (collapse or expand the cards, filled while they are collapsed), the View button, which opens the menu of what the cards draw (`DashboardCardContent`), then the
/// funnel, which opens the Worker Log's Action dropdown. The Action ticks
/// never show as a chip here. The session tally is in the action bar header while the page shows (`ActionBarTally`).
struct DashboardSummaryBar: View {
    let store: DashboardStore

    var body: some View {
        HStack(spacing: DashboardLayout.summaryBarSpacing) {
            ForEach(store.filterChips) { chip in
                DashboardFilterChipView(chip: chip, onClear: { clear(chip.kind) })
            }
            Spacer(minLength: 0)
            ChromeIconButton(
                glyph: .icon(.viewCardCollapse),
                accessibilityLabel: store.cardForm.switchTitle,
                tooltip: store.cardForm.switchTitle,
                filled: store.cardForm.isCollapsed,
                action: store.toggleCardForm
            )
            ChromeIconButton(
                glyph: .icon(.viewCardLayout),
                accessibilityLabel: "View",
                tooltip: "View",
                filled: store.viewMenu.isOpen,
                action: store.toggleViewMenu
            )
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

    private func clear(_ kind: DashboardFilterChip.Kind) {
        switch kind {
        case .project: store.clearProjectFilter()
        case .status: store.clearStatusFilter()
        }
    }
}

/// One filter chip: `Project:` or `Status:`, the values each in its own colour with commas between, a divider and the x.
struct DashboardFilterChipView: View {
    let chip: DashboardFilterChip
    let onClear: () -> Void

    var body: some View {
        ClearableChip(label: chip.label, accessibilityLabel: "Clear \(chip.kind.rawValue) filter", onClear: onClear) {
            values
                .font(AppFonts.chipValue.swiftUI)
                .lineLimit(1)
        }
    }

    private var values: Text {
        var text = Text("")
        for (index, value) in chip.values.enumerated() {
            if index > 0 {
                text = text + Text(", ").foregroundStyle(AppPalette.textMeta.swiftUI)
            }
            text = text + Text(value.text).foregroundStyle(color(for: value.tint).swiftUI)
        }
        return text
    }

    private func color(for tint: DashboardFilterChip.Tint) -> NSColor {
        switch tint {
        case .display(let name):
            return AppPalette.displayColor(name).map(TrackerNameplateColor.barLightness) ?? AppPalette.textBody
        case .status(let bucket):
            return TrackerRenderer.color(for: bucket.representativeKind)
        }
    }
}

/// What moves the right column's width: the width the page computes, whether an artifact is open and whether the column is.
private struct DashboardColumnWidthKey: Equatable {
    let width: CGFloat
    let viewerOpen: Bool
    let columnOpen: Bool
}

/// What the sidebar's coming and going is decided on.
private struct DashboardSidebarKey: Equatable {
    let shown: Bool
    let pageWidth: CGFloat
}

/// The Battle Report page (the Dashboard): the sidebar (projects and Attention) at the left, a summary bar over every master's group in the
/// tracker's order, scrolling, the terminal column while it is open, and the detail pane at the right. Which columns show and how wide is `DashboardPageGeometry.plan`'s: the sidebar shows
/// while the user wants it and the page is wide enough.
struct DashboardRootView: View {
    let navigation: NavigationStore
    let store: DashboardStore
    let onJump: (String) -> Void
    /// A click on an Unrated Quests row: the Quest Log opens on that quest.
    var onEditQuest: (String) -> Void = { _ in }
    /// A session action on a row (`WorkerLogSessionAction`), run as the tracker's own: the Edit Session sheet from a row's context menu.
    var onSessionAction: (WorkerLogSessionAction, String) -> Bool = { _, _ in false }
    let onOpenPullRequest: (URL) -> Void
    /// A pull request's Open Diff, on a card's line or a pane row: it opens in the page's terminal.
    var onOpenPullRequestDiff: (String, URL) -> Void = { _, _ in }
    /// A click on an artifact in the pane: the right column's Artifacts panel opens it.
    var onOpenArtifact: (String) -> Void = { _ in }
    /// A click on a `+N` (a card's, or the pane's Artifacts section's): the panel opens on the list of that session's artifacts.
    var onShowArtifacts: (String) -> Void = { _ in }
    /// An artifact action of the Artifacts panel's title bar (copy the path, load it again); its keys come through the page's own.
    var onArtifactAction: (DashboardArtifactAction, String) -> Void = { _, _ in }
    /// The keys go back to the page's view: after Esc in the message field, or when the field lost the keyboard.
    let onFocusPage: () -> Void
    /// The Battle Report's own page: its live times stop while the terminal page shows.
    var page: PageVisibility = .alwaysShowing
    /// Where the sidebar and pane stand while the page switch runs (`DashboardSlideState`); nothing for a page built outside the shell.
    var slide: DashboardSlideState?
    /// The list's scroller, which the page switch reads the list's scroll view from (`PageRise`); the list makes its own when none is given.
    var scroller: DashboardListScroller?
    /// What the terminal column shows (`DashboardTerminalController.containerView`); a page built without one draws no column.
    var terminalView: NSView?
    /// Whether the terminal column is on a page that shows, so a covered terminal stops drawing.
    var onTerminalVisible: (Bool) -> Void = { _ in }
    /// The right column's drawn width; it keeps the room while the width moves.
    @State private var columnState = DashboardColumnState()
    /// The right column, the terminal and the sidebar coming and going.
    @State private var columnPresence = DashboardPresenceState()
    @State private var terminalPresence = DashboardPresenceState(open: false)
    @State private var sidebarPresence = DashboardPresenceState()

    var body: some View {
        GeometryReader { proxy in
            // A closed right column leaves its room to the list, so the sidebar shows from a narrower page. The room is the column's until it is gone.
            let columnOpen = columnPresence.layoutOpen || store.column.isOpen
            // An open artifact widens the column. The list stands in the room the column has at its widest while the width moves (`layoutWidth`); the
            // column's drawn width is read by the panel's own leaf modifier, so no page body runs for a frame of it.
            let viewerOpen = store.column.viewerArtifactID != nil
            // The list takes and gives back the terminal's room as it does the column's, so tmux reflows once a toggle.
            let terminalOpen = terminalView != nil && (terminalPresence.layoutOpen || store.terminalOpen)
            let plan = DashboardPageGeometry.plan(
                pageWidth: proxy.size.width, sidebarWanted: store.sidebarWanted, terminalOpen: terminalOpen,
                columnOpen: columnOpen, viewerOpen: viewerOpen, columnLayoutWidth: columnState.layoutWidth
            )
            let columnWidth = CGFloat(plan.columnWidth)
            // A page laid out at no width (hidden under Zen Mode) says nothing about what fits.
            let fits: Bool? = proxy.size.width > 0 ? plan.columnFitsBesideTerminal : nil
            // With a terminal the column's width never moves, so it takes its own width and no room held for a move.
            page(plan: plan, columnDrawn: columnOpen, layoutWidth: terminalOpen ? columnWidth : columnState.layoutWidth.map { CGFloat($0) } ?? columnWidth)
            .onChange(of: DashboardColumnWidthKey(width: columnWidth, viewerOpen: viewerOpen, columnOpen: store.column.isOpen), initial: true) { old, new in
                // Only an artifact opening or closing in a column that stays open, on a page that shows, moves the width; a resize or an opening column snaps.
                columnState.request(
                    width: Double(new.width),
                    animated: self.page.isShowing && old.viewerOpen != new.viewerOpen && old.columnOpen == new.columnOpen && new.columnOpen
                        && !store.terminalOpen
                )
            }
            .onChange(of: fits, initial: true) { _, fits in
                guard let fits else {
                    return
                }
                let before = store.navigator.area
                store.setColumnFits(fits)
                // The column gave way under the keys (the message field, the pane): they went to the list, so the page's view takes the keyboard.
                if store.navigator.area != before {
                    onFocusPage()
                }
            }
            .onChange(of: terminalOpen && self.page.isShowing, initial: true) { _, visible in
                onTerminalVisible(visible)
            }
            .onChange(
                of: DashboardOpenColumns(column: store.column.isOpen, terminal: store.terminalOpen, fits: plan.columnFitsBesideTerminal), initial: true
            ) { old, new in
                let passage = DashboardColumnPassage.of(old, new)
                columnPresence.request(open: new.column, animated: self.page.isShowing && passage != .snap, staysPut: passage == .leaveUnderTerminal)
                terminalPresence.request(open: new.terminal, animated: self.page.isShowing)
            }
            .onChange(of: DashboardSidebarKey(shown: plan.sidebarShown, pageWidth: proxy.size.width), initial: true) { old, new in
                store.setSidebarShown(new.shown)
                // A resize of the window snaps.
                sidebarPresence.request(open: new.shown, animated: self.page.isShowing && old.pageWidth == new.pageWidth)
            }
        }
        .environment(\.pageVisibility, self.page)
        .environment(\.dashboardSlide, slide)
        .environment(\.dashboardColumn, columnState)
    }

    /// Each column stands at its own edge, so one can pass over another: the terminal over the right column where the page has room for only one of them.
    /// `columnDrawn` keeps the right column on the page while it leaves or the terminal covers it; `layoutWidth` is the room it takes, which the menus
    /// stand beside.
    private func page(plan: DashboardPagePlan, columnDrawn: Bool, layoutWidth: CGFloat) -> some View {
        let sidebarShown = plan.sidebarShown
        let columnShown = plan.columnShown
        let columnWidth = CGFloat(plan.columnWidth)
        let terminalWidth = plan.terminalWidth.map { CGFloat($0) }
        let slotWidth = CGFloat(max(0, plan.listWidth))
        let sidebarArriving = sidebarShown && (sidebarPresence.isArriving || !sidebarPresence.layoutOpen)
        let listWidth = CGFloat(DashboardSidebarMotion.listWidth(slotWidth: plan.listWidth, sidebarArriving: sidebarArriving))
        return ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: DashboardLayout.summaryBarGap) {
                DashboardSummaryBar(store: store)
                list(listWidth: listWidth)
            }
            .frame(width: listWidth)
            .dashboardListMotion(sidebar: sidebarPresence, sidebarShown: sidebarShown, slotWidth: slotWidth)
            .padding(.leading, sidebarShown ? CGFloat(DashboardSidebarMotion.room) : 0)
            if sidebarShown || sidebarPresence.layoutOpen {
                DashboardSidebarView(store: store, navigation: navigation, onJump: onJump, onEditQuest: onEditQuest)
                    .equatable()
                    .dashboardSidebarMotion(sidebarPresence)
                    .dashboardEntrance(from: .leading)
                    .allowsHitTesting(sidebarShown)
            }
            if columnDrawn {
                rightColumn(plan: plan)
                    .dashboardColumnMotion(columnPresence, width: columnWidth)
                    .dashboardEntrance(from: .trailing)
                    .allowsHitTesting(store.column.isOpen)
                    .frame(maxWidth: .infinity, alignment: .topTrailing)
            }
            if let terminalView, let terminalWidth {
                DashboardTerminalColumn(
                    terminal: terminalView,
                    hasKeys: store.navigator.hasKeys(.terminal, modalDrawn: navigation.isModalDrawn),
                    width: terminalWidth
                )
                .dashboardTerminalMotion(terminalPresence, width: terminalWidth)
                .allowsHitTesting(store.terminalOpen)
                .padding(.trailing, columnShown ? layoutWidth + DashboardLayout.columnGap : 0)
                .frame(maxWidth: .infinity, alignment: .topTrailing)
            }
        }
        .padding(DashboardLayout.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .topLeading) {
            menus(sidebarShown: sidebarShown, terminalWidth: terminalWidth, columnShown: columnShown, columnWidth: layoutWidth)
        }
        .background(AppPalette.window.swiftUI)
    }

    /// The right column's panel: the detail pane or the Artifacts panel.
    @ViewBuilder
    private func rightColumn(plan: DashboardPagePlan) -> some View {
        if store.column.panel == .detail {
            DashboardPaneView(
                pane: store.pane,
                store: store,
                hasKeys: store.navigator.hasKeys(.detail, modalDrawn: navigation.isModalDrawn),
                scroll: store.navigator.paneScroll,
                logScroll: store.navigator.logScroll,
                reveal: store.navigator.paneReveal,
                cursor: store.navigator.paneCursor,
                compose: composeBinding,
                onOpenPullRequest: onOpenPullRequest,
                onOpenPullRequestDiff: onOpenPullRequestDiff,
                onOpenArtifact: onOpenArtifact,
                onShowArtifacts: onShowArtifacts
            )
        } else {
            DashboardArtifactsPanel(
                store: store,
                hasKeys: store.navigator.hasKeys(.detail, modalDrawn: navigation.isModalDrawn),
                width: CGFloat(plan.columnWidth),
                onAction: onArtifactAction,
                onOpenURL: { NSWorkspace.shared.open($0) }
            )
        }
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

    /// The open menu under its button, at the list column's right end: the Action dropdown under the funnel, the View menu under the button beside it. A click
    /// anywhere else closes it (only one is open at a time). The column beside it stands in for the pane, so the dropdown's column is as wide as the list's.
    @ViewBuilder
    private func menus(sidebarShown: Bool, terminalWidth: CGFloat?, columnShown: Bool, columnWidth: CGFloat) -> some View {
        if store.filterMenu.isOpen {
            menu(sidebarShown: sidebarShown, terminalWidth: terminalWidth, columnShown: columnShown, columnWidth: columnWidth, onClose: store.closeFilterMenu) {
                WorkerLogFilterPanel(
                    filter: store.filter,
                    cursor: store.filterMenu.cursor,
                    onToggle: store.toggleAction
                )
            }
        } else if store.viewMenu.isOpen {
            menu(sidebarShown: sidebarShown, terminalWidth: terminalWidth, columnShown: columnShown, columnWidth: columnWidth, onClose: store.closeViewMenu) {
                DashboardViewPanel(
                    shown: store.cardContent,
                    cursor: store.viewMenu.cursor,
                    onToggle: store.toggleCardContent
                )
            }
        }
    }

    private func menu<Panel: View>(
        sidebarShown: Bool, terminalWidth: CGFloat?, columnShown: Bool, columnWidth: CGFloat, onClose: @escaping () -> Void,
        @ViewBuilder panel: () -> Panel
    ) -> some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(perform: onClose)
            HStack(alignment: .top, spacing: DashboardLayout.columnGap) {
                if sidebarShown {
                    Color.clear.frame(width: DashboardLayout.sidebarWidth)
                }
                panel()
                    .padding(.top, DashboardLayout.summaryBarHeight + DashboardLayout.summaryBarGap)
                    .padding(.trailing, DashboardLayout.rowPadding)
                    .frame(maxWidth: .infinity, alignment: .topTrailing)
                if let terminalWidth {
                    Color.clear.frame(width: terminalWidth)
                }
                if columnShown {
                    Color.clear.frame(width: columnWidth)
                }
            }
            .padding(DashboardLayout.inset)
        }
    }

    @ViewBuilder
    private func list(listWidth: CGFloat) -> some View {
        switch store.listContent {
        case .loading:
            DashboardListSkeleton()
        case .message(let message):
            StatusMessagePane(message: message, alignment: .center, textAlignment: .center, frameAlignment: .center)
        case .empty:
            EmptyState()
        case .sessions:
            DashboardListView(
                page: store.page,
                navigator: store.navigator,
                areaFocused: store.navigator.hasKeys(.sessions, modalDrawn: navigation.isModalDrawn),
                modalDrawn: navigation.isModalDrawn,
                listWidth: listWidth,
                cardContent: store.cardContent,
                cardForms: store.cardForms,
                onClick: click,
                onEditSession: editSession,
                onOpenPullRequest: onOpenPullRequest,
                onOpenPullRequestDiff: onOpenPullRequestDiff,
                onOpenArtifact: onOpenArtifact,
                onShowArtifacts: onShowArtifacts,
                injectedScroller: scroller
            )
            // Nothing in the list draws past its own frame, so no row reaches under the pane.
            .frame(width: listWidth)
            .clipped()
        }
    }
}

/// The sessions list: every group, each a card of its rows and its right column, in a scroll view that follows the cursor. The rows sit in a plain stack, not a lazy one: the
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
    /// The list's width, which each row reads for whether the group's right column stands.
    let listWidth: CGFloat
    /// The kinds of content the cards draw (`DashboardStore.cardContent`), and each card's form (`DashboardStore.cardForms`).
    var cardContent: Set<DashboardCardContent> = DashboardCardContent.all
    var cardForms = DashboardCardForms()
    /// A click on a row with its count (1, or 2 on the second click of a double click).
    let onClick: (String, Int) -> Void
    var onEditSession: (String) -> Void = { _ in }
    /// A click on a pull request line of a group's column, and on an artifact line.
    var onOpenPullRequest: (URL) -> Void = { _ in }
    var onOpenPullRequestDiff: (String, URL) -> Void = { _, _ in }
    var onOpenArtifact: (String) -> Void = { _ in }
    var onShowArtifacts: (String) -> Void = { _ in }

    @State private var ownScroller = DashboardListScroller()
    /// The render fixtures read the list's geometry through their own scroller.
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
        let entries = page.entries
        let shownGroupID = entries.first { $0.id == navigator.shownID }?.groupID
        let ends = Self.groupEnds(of: navigator.cursorID, in: entries)
        // One item width for every collapsed card, so their right columns stand at one x.
        ListScrollView(indicators: .never, fadesTopWhileScrolled: true) {
            // The groups are the stack's own children.
            VStack(alignment: .leading, spacing: 0) {
                ForEach(page.groups) { group in
                    DashboardGroupView(
                        group: group,
                        cursorRow: group.rows.first { navigator.isRowCursor($0.id) }?.id,
                        shownRow: group.rows.first { navigator.isRowShown($0.id) }?.id,
                        groupLit: DashboardLook.groupIsLit(containsShown: group.id == shownGroupID, modalDrawn: modalDrawn),
                        areaFocused: areaFocused,
                        listWidth: listWidth,
                        cardContent: cardContent,
                        cardForm: cardForms.form(of: group.id),
                        topGap: group.id != page.groups.first?.id ? DashboardLayout.groupGap : 0,
                        scroller: scroller,
                        onClick: onClick,
                        onEditSession: onEditSession,
                        onOpenPullRequest: onOpenPullRequest,
                        onOpenPullRequestDiff: onOpenPullRequestDiff,
                        onOpenArtifact: onOpenArtifact,
                        onShowArtifacts: onShowArtifacts,
                    )
                    .equatable()
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .dashboardHeightMotion(page.heightSignature(shown: cardContent, forms: cardForms), scroller: scroller)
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
    let onEditQuest: (String) -> Void
    let onSessionAction: (WorkerLogSessionAction, String) -> Bool
    let onOpenPullRequest: (URL) -> Void
    let onOpenPullRequestDiff: (String, URL) -> Void
    let onOpenArtifact: (String) -> Void
    let onShowArtifacts: (String) -> Void
    let onArtifactAction: (DashboardArtifactAction, String) -> Void
    let onFocusPage: () -> Void
    let terminalView: NSView
    let onTerminalVisible: (Bool) -> Void
}

/// Hosts the page. It takes the keys while it shows and hands each plain press to `onPress` (the navigator decides what it means); the
/// press is always taken, so none reaches the terminal beneath. ⌘ chords are the menu's and the key monitor's.
final class DashboardHostingView: NSHostingView<DashboardRootView> {
    var onPress: ((Keymap.KeyPress) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// A plain press made while a web view in the page (the Artifacts viewer) has the keys, which `performKeyEquivalent` takes before the
    /// web view's own `keyDown`, as the dock's pane does for its viewer. It reaches the page's keys through `onViewerPress`, which first
    /// gives the column the keys.
    var onViewerPress: ((Keymap.KeyPress) -> Void)?

    override func keyDown(with event: NSEvent) {
        onPress?(event.keymapPress)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard Self.viewerOwnsKeyFocus(in: self), event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            return super.performKeyEquivalent(with: event)
        }
        onViewerPress?(event.keymapPress)
        return true
    }

    /// Whether the first responder is a web view in `view`, or a view inside one.
    static func viewerOwnsKeyFocus(in view: NSView) -> Bool {
        var responder = view.window?.firstResponder as? NSView
        while let current = responder, current !== view {
            if current is WKWebView {
                return current.isDescendant(of: view)
            }
            responder = current.superview
        }
        return false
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
