import AppKit
import QuestmasterCore
import SwiftUI

/// One session's row. A **master's** is its block (portrait with the turn's time under it, title, health bar, model pill, the project and age pills) and its latest
/// message in a bubble beside it, the same in an expanded card and a collapsed one (the v2 design, 2026-12-23). A **worker's** in an expanded card is its head
/// (a small portrait, beside it `title · model · effort · time` over the health bar) and under that its newest log lines (the design
/// `Dashboard View`); in a collapsed card it is a compact item. The group's pull requests and artifacts are not the row's: they stand in the group's right
/// column (`DashboardGroupView`). While the list is too narrow for that column each row draws its own pull requests as count chips
/// (`DashboardPullRequestChipsView`). A row is a frame, its content and its padding, and draws nothing outside it: the group places it (a worker's frame stands
/// `workerIndent` in from the card's edge) and draws the panel under it. The row draws the same whether or not its group is selected. A click selects the row at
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
    /// The width of the item's frame (`DashboardCollapsedItems.frameWidth`); only an item reads it.
    var itemWidth: CGFloat = 0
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
    /// An item of the row's context menu, with the row's session.
    var onRowMenu: (DashboardRowMenuAction, String) -> Void = { _, _ in }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entry.drawsSameAs(rhs.entry)
            && lhs.isCursor == rhs.isCursor
            && lhs.isShown == rhs.isShown
            && lhs.areaFocused == rhs.areaFocused
            && lhs.listWidth == rhs.listWidth
            && lhs.cardContent == rhs.cardContent
            && lhs.form == rhs.form
            && lhs.itemWidth == rhs.itemWidth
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
                RowMenuItems(.dashboardRow(editsRepo: row.drawn.hasRepo, cardForm: form)) { onRowMenu($0, row.id) }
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
                DashboardHeaderHealthBar(score: drawn.healthScore, width: itemTextWidth)
                DashboardItemRuntimeLine(parts: row.runtime)
                    .offset(y: DashboardLayout.svgItemRuntimeNudge)
                    .frame(height: DashboardLayout.svgItemRuntimeRowHeight, alignment: .top)
            }
            .frame(width: itemTextWidth, alignment: .leading)
        }
    }

    private var itemTextWidth: CGFloat { itemWidth - DashboardLayout.itemFixedWidth }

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

extension DashboardRow.Drawn {
    /// The status as the tracker styles it, from what the row classified, so the page reads no runtime snapshot.
    var statusStyle: TrackerStatusStyle { TrackerRenderer.status(classification: status, compacting: isCompacting) }
    /// The group's colour as the tracker lights a plate's bar and a project name.
    var barColor: NSColor { TrackerNameplateColor.barLightness(barColorSource) }
    /// The group's colour before the bar's lightness is applied.
    var barColorSource: NSColor { TrackerRenderer.groupColor(groupColor) }
}
