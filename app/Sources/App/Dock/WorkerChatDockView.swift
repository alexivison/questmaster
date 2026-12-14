import AppKit
import QuestmasterCore
import SwiftUI

/// Geometry measured from `Chat Item.svg` and `Chat Item Text.svg`: JetBrains Mono at 12pt (7.2pt
/// advance, 16pt lines). Each item starts with its HH:MM time in a 41pt column (five characters, then
/// a 5pt gap), then the agent logo and bold name in a 20pt logo column. Wrapped lines start `wrapIndent`
/// in from the item's left edge, so they run under the time. Items sit 10pt apart (the design's 9 on the
/// 5pt rhythm), 20pt from the card edge on every side.
enum WorkerChatMetrics {
    static let inset = PanelMetrics.contentInset
    /// The font's line, typography rather than spacing: JetBrains Mono 12's 15.84 ceiled.
    static let lineHeight: CGFloat = 16
    static let itemGap = Space.item
    /// How many lines the feed draws as one block, on average (`WorkerChatBlock`): a few blocks hold the whole history.
    static let blockLines = 20
    /// The HH:MM time's five 7.2pt character advances.
    static let timeAdvance: CGFloat = 36
    static let timeColumnWidth = timeAdvance + Space.row
    static let logoColumnWidth: CGFloat = 20
    static let logoSide: CGFloat = 15
    /// Wrapped lines start this far in from the item's left edge, under the time.
    static let wrapIndent = Space.item
    /// Where the text starts on the first line of a line with no name (a worker's own tab), measured from the wrapped lines' left edge:
    /// the column the logo stands in when there is one.
    static let textLead: CGFloat = timeColumnWidth - wrapIndent
    /// Where the name starts on the first line, measured from the wrapped lines' left edge: past the logo.
    static let nameLead: CGFloat = textLead + logoColumnWidth

    /// SwiftUI sizes a text line at the font's ceiled height (JetBrains Mono 12: 15.84 → 16). Any
    /// shortfall to `lineHeight` (a smaller fallback font) is added between wrapped lines and
    /// under each entry, so every row is a whole number of 16pt lines.
    static var lineSlack: CGFloat {
        lineHeight - (AppFonts.chat.ascender - AppFonts.chat.descender + AppFonts.chat.leading).rounded(.up)
    }

    /// Design `#D8DEE9` and `#9DA7B1` land on the nearest palette tokens by RGB; `#768390` is exact, and
    /// `#E8B34A` has its own `chatWorking` token. Worker free text (say, message and report text) is the body grey, `muted`, a step under
    /// the bold name's `text`, and a worker's thinking is the meta grey, `dim`, in italics (`WorkerChatSegment.Style.thinking`). Tags are
    /// named by RPG rarity: common (white) for tool calls and summoned or dismissed familiars, rare and epic for item tags.
    /// Status tags keep their status colours, and the mode lines' "Summoner's Will" tag is the Possession teal.
    enum Color {
        static let text = AppPalette.text
        static let speech = AppPalette.muted
        static let muted = AppPalette.dim
        static let time = AppPalette.chatTime
        static let common = AppPalette.text
        static let rare = AppPalette.rarityRare
        static let epic = AppPalette.rarityEpic
        static let working = AppPalette.chatWorking
        static let possession = AppPalette.chatPossession
        static let done = AppPalette.trackerDone
        static let blocked = AppPalette.trackerBlocked
        static let compacting = AppPalette.trackerCompacting
        static let logoTint = AppPalette.muted
    }

    /// The font a segment is set in: the name's bold, a thinking line's italic (the chat font's size), the chat font otherwise.
    static func font(for style: WorkerChatSegment.Style, chat: NSFont, name: NSFont) -> NSFont {
        switch style {
        case .name: name
        case .thinking: italicFonts.value(for: chat.pointSize) { AppFonts.monospaced(size: chat.pointSize, italic: true) }
        default: chat
        }
    }

    private static let italicFonts = BoundedCache<CGFloat, NSFont>(limit: 8)

    static func color(for style: WorkerChatSegment.Style) -> NSColor {
        switch style {
        case .name: Color.text
        case .normal: Color.speech
        case .muted, .thinking: Color.muted
        case .working: Color.working
        case .done: Color.done
        case .blocked: Color.blocked
        case .compacting: Color.compacting
        case .possession: Color.possession
        case .rarity(let rarity): color(for: rarity)
        }
    }

    private static func color(for rarity: WorkerChatRarity) -> NSColor {
        switch rarity {
        case .common: Color.common
        case .rare: Color.rare
        case .epic: Color.epic
        }
    }
}

/// The worker log dock: the filter's chip, a chronological feed, newest at the bottom, then the bottom block: the worker tag with its
/// familiar beside it (with a worker's tab selected, or a master's only worker) and the tab tabs, each worker's familiar standing on its
/// tab on the All tab. The filter's dropdown hangs `Space.row` under the top bar at the right, over the chip and the feed; a click on
/// either closes it.
struct WorkerChatDockView: View {
    let store: WorkerChatStore
    /// Whether the panel has the keys, which the selected tab follows.
    let areaFocused: Bool
    /// Runs a session action on a worker; the tab's context menu asks for Edit Session.
    let onSessionAction: (WorkerLogSessionAction, String) -> Bool

    @State private var stage: WorkerLogSpriteStage
    @State private var positions = WorkerLogTabPositions()
    @Environment(\.displayScale) private var displayScale

    /// `stage` is the sprites' stage; a test hands in one with its own clock.
    @MainActor
    init(
        store: WorkerChatStore,
        areaFocused: Bool,
        onSessionAction: @escaping (WorkerLogSessionAction, String) -> Bool = { _, _ in false },
        stage: WorkerLogSpriteStage? = nil
    ) {
        self.store = store
        self.areaFocused = areaFocused
        self.onSessionAction = onSessionAction
        _stage = State(initialValue: stage ?? WorkerLogSpriteStage())
    }

    var body: some View {
        // The ticks outlive the attached master, but a log with nothing attached is blank.
        let chipSummary = store.isAttached ? store.filter.actionSummary : nil
        VStack(alignment: .leading, spacing: 0) {
            if let chipSummary {
                WorkerLogChipRow(summary: chipSummary, onClear: store.clearActions)
            }
            // Greedy, so the chip stays under the top bar when nothing under it is (a first read still pending or
            // failed): a lone notice sits in the middle of what is left, as it does with no chip.
            VStack(alignment: .leading, spacing: 0) {
                if store.isKnownEmpty {
                    EmptyState(reason: store.emptyReason)
                } else if !store.lines.isEmpty {
                    // The first line sits `contentGap` under the chip, or under the bar when there is none (`bodyTopInset`).
                    WorkerChatFeedView(
                        lines: store.lines,
                        revision: store.revision,
                        trimCount: store.trimCount,
                        appended: store.lastUpdateAppended,
                        topInset: chipSummary == nil ? PanelHeaderMetrics.bodyTopInset : PanelHeaderMetrics.contentGap,
                        fullTranscript: store.isFullTranscript,
                        openedLineIDs: store.openedLineIDs,
                        onToggleLine: store.toggleLineOpen
                    )
                }
                readNotice
            }
            .frame(maxHeight: .infinity)
            bottomBlock
        }
        .overlay { filterMenu }
        .onAppear(perform: feedSprites)
        .onDisappear { stage.stop() }
        .onChange(of: store.workerRows) { feedSprites() }
        .onChange(of: store.workers) { feedSprites() }
        .onChange(of: store.filter.workerID) { feedSprites() }
    }

    private func feedSprites() {
        stage.observe(
            master: store.attachedMasterID,
            workers: store.isAttached ? store.workerRows : [],
            tabs: store.isAttached ? store.workers : [],
            selectedID: store.filter.workerID
        )
    }

    // MARK: Bottom block

    /// Whether the block shows: the tabs, or a lone worker's tag.
    private var showsBottomBlock: Bool {
        store.isAttached && (store.showsTabs || store.tag != nil)
    }

    /// The class whose familiars stand in the log: every worker of a master has its master's class.
    private var familiarClassID: String? {
        stage.familiars.first?.classID
    }

    private func familiarMetrics(_ size: WorkerLogSpriteSize) -> WorkerLogFamiliarMetrics? {
        familiarClassID.flatMap { WorkerLogFamiliarMetrics(classID: $0, size: size, displayScale: displayScale) }
    }

    private var focusMetrics: WorkerLogFamiliarMetrics? { familiarMetrics(.focus) }

    /// The band over the tab row: exactly as tall as the highest thing in it, so the feed's last line stands `WorkerChatMetrics.inset` (the feed's
    /// own bottom padding, 20) above that thing's top. On a worker's tab (or for a lone worker) the plate's disc or the focus-size familiar beside
    /// it; on All the resting familiars at the tab size, or the master's marker (`WorkerLogSprite.bandHeight`, Core).
    private func bandHeight(showsTag: Bool) -> CGFloat {
        CGFloat(WorkerLogSprite.bandHeight(
            showsTag: showsTag,
            tagHeight: Double(WorkerPlateDesign.height),
            focusFigureHeight: focusMetrics.map { Double($0.height) },
            tabFigureHeight: familiarMetrics(.tab).map { Double($0.height) },
            markerHeight: Double(WorkerLogTabMetrics.markerHeight)
        ))
    }

    /// The band for the selection as it rests.
    private var restingBand: CGFloat {
        bandHeight(showsTag: store.tag != nil)
    }

    /// The band at `now`: while the All tab's familiar slides to a worker's tag it grows from the All tab's height to the worker tab's with the
    /// slide's own progress (`Slide.bandHeight`), so the feed's bottom edge and the plate rise as the familiar does and nothing jumps when it lands.
    private func band(at now: TimeInterval) -> CGFloat {
        guard store.tag != nil, let slide = stage.motion.activeSlide(at: now) else {
            return restingBand
        }
        return CGFloat(slide.bandHeight(allTab: Double(bandHeight(showsTag: false)), focused: Double(restingBand), at: now, displayScale: Double(displayScale)))
    }

    /// The block's height without the inset under it.
    private func blockHeight(band: CGFloat) -> CGFloat {
        guard store.showsTabs else {
            return band
        }
        return band + (band > 0 ? WorkerLogTabMetrics.bandGap : 0) + TextTabMetrics.height
    }

    private var bottomInset: CGFloat {
        store.showsTabs ? WorkerLogTabMetrics.bottomInset : WorkerChatMetrics.inset
    }

    /// The column left of the tag that its familiar stands in: the figure's width at the focus size, on the 5pt rhythm.
    private var focusColumn: CGFloat {
        guard let metrics = focusMetrics else {
            return 0
        }
        return (metrics.width / Space.row).rounded(.up) * Space.row
    }

    /// Pinned under the feed, which ends above it. It redraws on every frame only while a familiar slides, which changes the band's height, or an
    /// entrance plays, which the lone worker's familiar beside the tag draws from the clock.
    @ViewBuilder
    private var bottomBlock: some View {
        if showsBottomBlock {
            // The timeline only triggers redraws. A paused one keeps the date of its last entry, so every decision in the block (the band, the
            // plate's familiar, the moving one) reads the one live `stage.now` of this pass, never the timeline's date.
            TimelineView(.animation(paused: !(stage.isSliding || stage.isAnimatingTabs))) { _ in
                let now = stage.now
                let band = band(at: now)
                ZStack(alignment: .topLeading) {
                    if store.showsTabs {
                        WorkerLogTabRow(
                            workers: store.workers,
                            selectedID: store.filter.workerID,
                            areaFocused: areaFocused,
                            stage: stage,
                            bandHeight: band,
                            agentStack: store.agentStack,
                            positions: positions,
                            onSelect: store.selectWorker,
                            onEditSession: { _ = onSessionAction(.edit, $0) }
                        )
                        .padding(.horizontal, WorkerLogTabMetrics.sideInset)
                    }
                    // The tag stands under both familiars, so their art draws over it.
                    tagLayer(band: band)
                    focusFamiliarLayer(band: band, at: now)
                    movingFamiliar(band: band, at: now)
                }
                .coordinateSpace(name: WorkerLogTabMetrics.space)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .frame(height: blockHeight(band: band), alignment: .top)
                .padding(.bottom, bottomInset)
            }
        }
    }

    /// The worker tag, in the top of the band, a familiar's column (`focusColumn`) from the left edge when its familiar stands beside it. The
    /// familiar itself is `focusFamiliarLayer`, drawn over the tag.
    @ViewBuilder
    private func tagLayer(band: CGFloat) -> some View {
        if let tag = store.tag {
            HStack(alignment: .top, spacing: WorkerLogTabMetrics.familiarToPlate) {
                if focusColumn > 0 {
                    Color.clear.frame(width: focusColumn, height: band)
                }
                // One view per worker: switching workers shows the new worker's ring as it is, with no exit or crossfade
                // carried over from the worker shown before, as switching tabs does.
                WorkerItemView(worker: tag.worker, title: tag.title, strip: tag.runtime.joined(separator: " \u{00B7} "))
                    .id(tag.worker.id)
            }
            .padding(.leading, focusColumn > 0 ? WorkerLogTabMetrics.familiarLeading : WorkerChatMetrics.inset)
            .padding(.trailing, WorkerChatMetrics.inset)
            .frame(height: band, alignment: .top)
        }
    }

    /// The familiar beside the tag, in its column and standing on the band's bottom. It draws in front of the tag, so a bubble, an effect or an
    /// entrance that reaches over the plate is on top of it, and takes no hits, so a click on the plate under it reaches the plate.
    @ViewBuilder
    private func focusFamiliarLayer(band: CGFloat, at now: TimeInterval) -> some View {
        if let tag = store.tag, focusColumn > 0 {
            Color.clear
                .frame(width: focusColumn, height: band)
                .overlay(alignment: .bottom) {
                    if let familiar = stage.familiars.first(where: { $0.id == tag.worker.id }) {
                        switch stage.focusFamiliar(of: tag.worker.id, at: now) {
                        case .hidden: EmptyView()
                        case .standing: WorkerLogFamiliarView(familiar: familiar, size: .focus, displayScale: displayScale)
                        case .entering(let elapsed): WorkerLogFamiliarView(familiar: familiar, size: .focus, displayScale: displayScale, entrance: elapsed)
                        }
                    }
                }
                .padding(.leading, WorkerLogTabMetrics.familiarLeading)
                .frame(maxWidth: .infinity, minHeight: band, maxHeight: band, alignment: .topLeading)
                .allowsHitTesting(false)
        }
    }

    /// The familiar on its way from its tab to the tag, drawn over the block (the tag included) and taking no hits. It leaves its tab where the tab stood when the tab was
    /// selected, and it steps through the designed sizes along the way (`Slide.artIndex`). Its feet stand on the band's bottom, which rises with it.
    @ViewBuilder
    private func movingFamiliar(band: CGFloat, at now: TimeInterval) -> some View {
        if let slide = stage.motion.activeSlide(at: now), stage.place(of: slide.workerID, at: now) == .moving,
           let familiar = stage.familiars.first(where: { $0.id == slide.workerID }) {
            let focusX = WorkerLogTabMetrics.familiarLeading + focusColumn / 2
            let size = WorkerLogSpriteSize.step(slide.artIndex(sizeCount: stage.sizeCount(of: familiar.classID), at: now))
            if let metrics = WorkerLogFamiliarMetrics(classID: familiar.classID, size: size, displayScale: displayScale) {
                let point = slide.position(
                    tab: CGPoint(x: positions.resting[slide.workerID] ?? focusX, y: band), focus: CGPoint(x: focusX, y: band), at: now, displayScale: displayScale
                )
                WorkerLogFamiliarView(familiar: familiar, size: size, displayScale: displayScale)
                    .offset(x: point.x - metrics.width / 2, y: point.y - metrics.height)
                    .allowsHitTesting(false)
            }
        }
    }

    /// The dropdown can be as tall as the dock leaves it: below its `Space.row` under the bar, and above the dock's
    /// bottom inset, or above the bottom block when there is one. Past that its rows scroll.
    @ViewBuilder
    private var filterMenu: some View {
        if store.menu.isOpen {
            GeometryReader { dock in
                let bottomReserve = showsBottomBlock ? blockHeight(band: restingBand) + bottomInset : WorkerChatMetrics.inset
                ZStack(alignment: .topTrailing) {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { store.closeMenu() }
                    WorkerLogFilterPanel(
                        filter: store.filter,
                        cursor: store.menu.cursor,
                        maxHeight: max(dock.size.height - Space.row - bottomReserve, 0),
                        onToggle: store.toggleAction
                    )
                    .padding(.top, Space.row)
                    .padding(.trailing, WorkerChatMetrics.inset)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
        }
    }

    @ViewBuilder
    private var readNotice: some View {
        if let notice = store.readNotice {
            Text(notice)
                .font(AppFonts.chat.swiftUI)
                .foregroundStyle(WorkerChatMetrics.Color.muted.swiftUI)
                .lineLimit(2)
                .padding(.horizontal, WorkerChatMetrics.inset)
                .padding(.bottom, WorkerChatMetrics.inset)
        }
    }
}

/// A scrolling feed that keeps its bottom edge in view while the user stays at the bottom. The
/// rows sit in a plain VStack so their wrapped heights are exact (a lazy stack estimates them and
/// drifts off the bottom as lines arrive), and `WorkerChatBottomFollower` does the pinning.
struct WorkerChatFeedView: View {
    let lines: [WorkerChatLine]
    let revision: Int
    let trimCount: Int
    let appended: Bool
    /// How far the first line sits under the feed's top edge: `contentGap` under a chip, `bodyTopInset` under the bar.
    var topInset: CGFloat = WorkerChatMetrics.inset
    /// The rows' view mode and open lines (`WorkerChatRows`); the defaults draw every line in full.
    var fullTranscript = true
    var openedLineIDs: Set<String> = []
    var onToggleLine: (String) -> Void = { _ in }

    var body: some View {
        GeometryReader { viewport in
            ListScrollView(topFadeHeight: topInset) {
                VStack(alignment: .leading, spacing: 0) {
                    WorkerChatRows(lines: lines, fullTranscript: fullTranscript, openedLineIDs: openedLineIDs, onToggleLine: onToggleLine)
                }
                // The follower sits on the rows, not the padded frame: a short feed's frame keeps the viewport's
                // height, so only the rows' own frame shows an arrival.
                .background(WorkerChatBottomFollower(revision: revision, trimCount: trimCount, appended: appended))
                .padding(.horizontal, WorkerChatMetrics.inset)
                .padding(.top, topInset)
                .padding(.bottom, WorkerChatMetrics.inset)
                .frame(minHeight: viewport.size.height, alignment: .bottom)
            }
        }
    }
}

/// Pins the enclosing scroll view to its bottom whenever the content resizes, until the user
/// scrolls above the bottom; scrolling back down (or `G`) resumes following. Observes the clip and
/// document views directly, so mouse, trackpad and key scrolling all count, with no per-frame work.
/// While following, arrivals glide in from their old place and fade in as they arrive.
struct WorkerChatBottomFollower: NSViewRepresentable {
    /// The Worker Log's feed reports its lines' update; a scroller that holds no feed of lines (the Battle Report's Log) passes none and only follows.
    var revision = 0
    var trimCount = 0
    var appended = false

    func makeNSView(context: Context) -> WorkerChatBottomFollowerView {
        WorkerChatBottomFollowerView()
    }

    func updateNSView(_ view: WorkerChatBottomFollowerView, context: Context) {
        view.noteLinesUpdate(revision: revision, trimCount: trimCount, appended: appended)
    }
}

final class WorkerChatBottomFollowerView: NSView {
    private(set) var isFollowing = true
    private var lastOffset: CGFloat?
    private var lastHeights: Heights?
    private var lastRevision = 0
    private var lastTrimCount = 0
    private var isTrimUpdate = false
    private var isAppendUpdate = false

    /// `rows` and `rowsTop` are this view's own height and its top in the document: the rows' place.
    private struct Heights: Equatable {
        let viewport: CGSize
        let content: CGFloat
        let rows: CGFloat
        let rowsTop: CGFloat
    }
    private var observers: [NSObjectProtocol] = []

    override var isFlipped: Bool { true }

    /// SwiftUI can render one lines update several times before its layout reports the new height.
    /// Only a new revision starts another update, so the trim and append flags are set once per update
    /// and hold until the next one, even when the trim leaves the height unchanged. An append counts
    /// only after a layout: the first lines of a feed have no old place to arrive from. Anything else
    /// ends the fades now, since an edit or a trim can leave the height unchanged and the bands stale.
    func noteLinesUpdate(revision: Int, trimCount: Int, appended: Bool) {
        guard revision != lastRevision else {
            return
        }
        lastRevision = revision
        isTrimUpdate = trimCount != lastTrimCount
        isAppendUpdate = appended && lastHeights != nil
        lastTrimCount = trimCount
        if !isAppendUpdate, let scrollView = enclosingScrollView {
            WorkerChatMotion.clearFades(scrollView)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard window != nil,
              let scrollView = enclosingScrollView,
              let documentView = scrollView.documentView else {
            return
        }
        scrollView.wantsLayer = true
        let clipView = scrollView.contentView
        clipView.postsBoundsChangedNotifications = true
        clipView.postsFrameChangedNotifications = true
        documentView.postsFrameChangedNotifications = true
        postsFrameChangedNotifications = true
        observers = [
            observeSync(NSView.boundsDidChangeNotification, of: clipView, in: scrollView),
            observeSync(NSView.frameDidChangeNotification, of: clipView, in: scrollView),
            observeSync(NSView.frameDidChangeNotification, of: documentView, in: scrollView),
            observeSync(NSView.frameDidChangeNotification, of: self, in: scrollView),
            NotificationCenter.default.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scrollView, queue: .main) { [weak scrollView] _ in
                MainActor.assumeIsolated {
                    if let scrollView { WorkerChatMotion.cancelGlide(scrollView) }
                }
            },
        ]
        sync(scrollView)
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    private func observeSync(_ name: Notification.Name, of object: Any, in scrollView: NSScrollView) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self, weak scrollView] _ in
            MainActor.assumeIsolated {
                if let scrollView { self?.sync(scrollView) }
            }
        }
    }

    /// A size change (content grew, window resized) re-pins while following, and otherwise
    /// re-checks whether the bottom edge came into view. An origin change at unchanged sizes is the
    /// user scrolling, which decides whether to follow. Origin changes that come with a size change
    /// are AppKit clamping and say nothing about the user. Internal so the self-tests can run a layout
    /// through it without waiting for its notifications.
    func sync(_ scrollView: NSScrollView) {
        let clipView = scrollView.contentView
        guard let documentView = scrollView.documentView else {
            return
        }
        let rowsTop = convert(bounds, to: documentView).minY
        let heights = Heights(viewport: clipView.bounds.size, content: documentView.bounds.height, rows: bounds.height, rowsTop: rowsTop)
        if heights != lastHeights {
            // Content that grew or shrank under a steady viewport glides. The first layout doesn't (there
            // is no old place to glide from), a viewport resize doesn't, and neither does a trim: it
            // removes lines above the viewport, so the bottom shift it causes is not an arrival.
            let previous = lastHeights
            let glides = previous?.viewport == heights.viewport && !isTrimUpdate
            // A feed that crosses the viewport moves its rows in the document as well as the clip. Fades in
            // flight move with the rows, and the pin's glide covers the rows' move too.
            let rowsShift = heights.rowsTop - (previous?.rowsTop ?? heights.rowsTop)
            lastHeights = heights
            WorkerChatMotion.moveFades(scrollView, by: rowsShift)
            updateArrival(scrollView, previous: previous, heights: heights, glides: glides)
            if isFollowing {
                pinIfFollowing(scrollView, rowsShift: rowsShift, glides: glides)
            } else {
                lastOffset = clipView.bounds.origin.y
                isFollowing = WorkerChatScroll.isAtBottom(
                    offset: clipView.bounds.origin.y,
                    viewportHeight: heights.viewport.height,
                    contentHeight: heights.content
                )
            }
            return
        }
        guard clipView.bounds.origin.y != lastOffset else {
            return
        }
        lastOffset = clipView.bounds.origin.y
        isFollowing = WorkerChatScroll.isAtBottom(
            offset: clipView.bounds.origin.y,
            viewportHeight: clipView.bounds.height,
            contentHeight: documentView.bounds.height
        )
    }

    /// An append while following fades in the rows it added, which sit below the old ones. A layout that doesn't
    /// change the rows' height changes nothing. Any other change clears the fades, since it moves the rows they
    /// sit over.
    private func updateArrival(_ scrollView: NSScrollView, previous: Heights?, heights: Heights, glides: Bool) {
        guard glides, let previous else {
            WorkerChatMotion.clearFades(scrollView)
            return
        }
        guard heights.rows != previous.rows else {
            return
        }
        guard isAppendUpdate, isFollowing, heights.rows > previous.rows, let documentView = scrollView.documentView else {
            WorkerChatMotion.clearFades(scrollView)
            return
        }
        let addedRows = convert(NSRect(x: 0, y: previous.rows, width: bounds.width, height: heights.rows - previous.rows), to: documentView)
        WorkerChatMotion.fadeInRows(scrollView, from: addedRows.minY, to: addedRows.maxY)
    }

    private func pinIfFollowing(_ scrollView: NSScrollView, rowsShift: CGFloat, glides: Bool) {
        let clipView = scrollView.contentView
        guard isFollowing, let documentView = scrollView.documentView else {
            return
        }
        // A feed that fits the viewport keeps the clip at the top.
        let bottom = WorkerChatScroll.bottomOffset(viewportHeight: clipView.bounds.height, contentHeight: documentView.bounds.height) ?? 0
        lastOffset = bottom
        // Nothing moved in the clip or the rows, so there is nothing to glide. A new glide would restart one still running.
        guard bottom != clipView.bounds.origin.y || rowsShift != 0 else {
            return
        }
        WorkerChatMotion.scroll(scrollView, toOffset: bottom, rowsShift: rowsShift, glides: glides)
    }
}

extension WorkerChatLineView {
    /// A line at `style`'s sizes.
    init(line: WorkerChatLine, style: WorkerChatLineStyle, lineLimit: Int? = nil) {
        self.init(line: line, chatFont: style.chatFont, nameFont: style.nameFont, lineHeight: style.lineHeight, timeAdvance: style.timeAdvance, hangsWrap: style.hangsWrap, pitchesExactly: style.pitchesExactly, timeColor: style.timeColor, lineLimit: lineLimit)
    }
}

/// What differs between the Worker Log dock's lines and the Battle Report's: the text's size (12 in the dock; the Battle Report's
/// 11, as its design sets it), so the line it stands on, the time column in front of the text and the slack that tops a line up to
/// its pitch. The dock's is the default.
struct WorkerChatLineStyle: Equatable {
    var chatFont = AppFonts.chat
    var nameFont = AppFonts.chatName
    /// The line's pitch: typography rather than spacing, the font's own line ceiled (JetBrains Mono 12: 16, 11: 15).
    var lineHeight = WorkerChatMetrics.lineHeight
    /// The HH:MM time's five character advances.
    var timeAdvance = WorkerChatMetrics.timeAdvance
    /// Whether wrapped lines start where the text does, after the time (the Battle Report's design), not back under the time (the dock's).
    var hangsWrap = false
    /// Whether the slack tops the font's floored line up to the pitch (the Battle Report's 15 on an 11pt font whose own line is 14.52, set 14 apart).
    var pitchesExactly = false
    /// The gap between entries: 10 in the dock, 5 on the Battle Report (the design's, with the pitch's top-up under each entry making 6).
    var itemGap = WorkerChatMetrics.itemGap
    /// The time's colour: the faintest grey on the Battle Report (the design's #444C56), the dock's own in the dock.
    var timeColor = WorkerChatMetrics.Color.time

    static let dock = WorkerChatLineStyle()
    /// The Battle Report's lines: 11pt text on a 15 pitch.
    static let dashboard = WorkerChatLineStyle(
        chatFont: AppFonts.dashboardChat, nameFont: AppFonts.dashboardChatName, lineHeight: 15,
        timeAdvance: (5 * (("0" as NSString).size(withAttributes: [.font: AppFonts.dashboardChat]).width)).rounded(),
        hangsWrap: true, pitchesExactly: true, itemGap: Space.row, timeColor: AppPalette.line
    )

    var timeColumnWidth: CGFloat { timeAdvance + Space.row }
    /// Where the text starts on the first line of a line with no name, measured from the wrapped lines' left edge.
    var textLead: CGFloat { timeColumnWidth - WorkerChatMetrics.wrapIndent }
    var nameLead: CGFloat { textLead + WorkerChatMetrics.logoColumnWidth }
    /// The shortfall of the font's own line to the pitch, added between wrapped lines and under each entry.
    var lineSlack: CGFloat {
        let natural = chatFont.ascender - chatFont.descender + chatFont.leading
        // SwiftUI sets an 11pt line of this font 14 apart (its 14.52 floored), not 15, so the Battle Report tops up from the floored height to land on its 15.
        return lineHeight - (pitchesExactly ? natural.rounded(.down) : natural.rounded(.up))
    }
}

struct WorkerChatRows: View {
    let lines: [WorkerChatLine]
    var style = WorkerChatLineStyle.dock
    /// Draws every line in full. The dock passes its store's mode; the design renders and the scroll tests keep the default.
    var fullTranscript = true
    var openedLineIDs: Set<String> = []
    var onToggleLine: (String) -> Void = { _ in }

    var body: some View {
        // Blocks of lines, a block's gap apart as its lines are: one stack of every line is laid out whole for each entry.
        VStack(alignment: .leading, spacing: style.itemGap) {
            ForEach(WorkerChatBlock.blocks(of: lines, size: WorkerChatMetrics.blockLines)) { block in
                WorkerChatBlockRows(lines: block.lines, style: style, fullTranscript: fullTranscript, openedLineIDs: openedLineIDs, onToggleLine: onToggleLine)
                    .equatable()
            }
        }
    }
}

/// One block's lines. Equal while what it draws is equal, whatever its callback, which names a line by id: an arriving
/// entry draws only the last block, and in it only its own line.
private struct WorkerChatBlockRows: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.lines == rhs.lines && lhs.style == rhs.style && lhs.fullTranscript == rhs.fullTranscript && lhs.openedLineIDs == rhs.openedLineIDs
    }

    let lines: [WorkerChatLine]
    let style: WorkerChatLineStyle
    let fullTranscript: Bool
    let openedLineIDs: Set<String>
    let onToggleLine: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: style.itemGap) {
            ForEach(lines) { line in
                WorkerChatLineView(
                    line: line, style: style, fullTranscript: fullTranscript, isOpened: openedLineIDs.contains(line.id),
                    onToggle: { onToggleLine(line.id) }
                )
                .equatable()
            }
        }
    }
}

extension WorkerChatLineView {
    /// A line drawn in `style`: the Worker Log's rows and the Battle Report's Log (which lays its lines out itself) build theirs here.
    init(line: WorkerChatLine, style: WorkerChatLineStyle, fullTranscript: Bool = true, isOpened: Bool = false, onToggle: @escaping () -> Void = {}) {
        self.init(
            line: line,
            chatFont: style.chatFont,
            nameFont: style.nameFont,
            lineHeight: style.lineHeight,
            timeAdvance: style.timeAdvance,
            hangsWrap: style.hangsWrap,
            pitchesExactly: style.pitchesExactly,
            timeColor: style.timeColor,
            lineLimit: line.visibleLineLimit(fullTranscript: fullTranscript, isOpened: isOpened),
            opensOnClick: line.opensOnClick(fullTranscript: fullTranscript),
            onToggle: onToggle
        )
    }
}

/// Equal while what it draws is equal, whatever its callback, which names the line by id: an arriving entry draws only
/// its own line, not the history above it.
struct WorkerChatLineView: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.line == rhs.line && lhs.lineLimit == rhs.lineLimit && lhs.opensOnClick == rhs.opensOnClick
            && lhs.chatFont == rhs.chatFont && lhs.nameFont == rhs.nameFont && lhs.lineHeight == rhs.lineHeight && lhs.timeAdvance == rhs.timeAdvance
            && lhs.hangsWrap == rhs.hangsWrap && lhs.pitchesExactly == rhs.pitchesExactly && lhs.timeColor == rhs.timeColor
    }

    let line: WorkerChatLine
    var chatFont = AppFonts.chat
    var nameFont = AppFonts.chatName
    var lineHeight = WorkerChatMetrics.lineHeight
    var timeAdvance = WorkerChatMetrics.timeAdvance
    var hangsWrap = false
    var pitchesExactly = false
    var timeColor = WorkerChatMetrics.Color.time
    /// The most lines the text takes, nil for all of them (`WorkerChatLine.visibleLineLimit`). A cut line ends in a tail ellipsis.
    var lineLimit: Int?
    /// Whether a click calls `onToggle`, which opens or closes the line (`WorkerChatLine.opensOnClick`).
    var opensOnClick = false
    var onToggle: () -> Void = {}

    var body: some View {
        #if DEBUG
        let _ = RenderBodyCount.workerLogLines += 1
        #endif
        text
            .lineLimit(lineLimit)
            .truncationMode(.tail)
            .lineSpacing(style.lineSlack)
            .padding(.bottom, style.lineSlack)
            .padding(.leading, hangsWrap ? textColumn : WorkerChatMetrics.wrapIndent)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .topLeading) { time }
            .overlay(alignment: .topLeading) {
                if line.showsName {
                    logo
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if opensOnClick {
                    onToggle()
                }
            }
    }

    /// The sizes this line is drawn at, as a style: the dock's by default.
    private var style: WorkerChatLineStyle {
        WorkerChatLineStyle(chatFont: chatFont, nameFont: nameFont, lineHeight: lineHeight, timeAdvance: timeAdvance, hangsWrap: hangsWrap, pitchesExactly: pitchesExactly, timeColor: timeColor)
    }

    /// Where the text starts, from the line's left edge, when wrapped lines hang under it: after the time, and after the logo when there is a name.
    private var textColumn: CGFloat {
        (line.showsName ? style.nameLead : style.textLead) + WorkerChatMetrics.wrapIndent
    }

    private var time: some View {
        Text(line.time)
            .font(chatFont.swiftUI)
            .foregroundStyle(timeColor.swiftUI)
    }

    /// A space kerned out to the name (or, with no name, to the text's column) leads the first line. It sits on the first line only, so
    /// wrapped lines start at the block's left edge and run under the time. The kerning tops the space up to the full lead.
    private var text: Text {
        let lead = line.showsName ? style.nameLead : style.textLead
        // Hanging, the whole line is already indented to the text, so no space leads the first line.
        return line.segments.reduce(
            hangsWrap ? Text("") : Text(" ").font(chatFont.swiftUI).kerning(lead - spaceAdvance)
        ) { text, segment in
            text + Text(segment.text)
                .font(font(for: segment.style).swiftUI)
                .foregroundStyle(WorkerChatMetrics.color(for: segment.style).swiftUI)
        }
    }

    private var spaceAdvance: CGFloat {
        (" " as NSString).size(withAttributes: [.font: chatFont]).width
    }

    private func font(for style: WorkerChatSegment.Style) -> NSFont {
        WorkerChatMetrics.font(for: style, chat: chatFont, name: nameFont)
    }

    @ViewBuilder
    private var logo: some View {
        if let image = TrackerAgentMark.image(for: line.agent, side: WorkerChatMetrics.logoSide, tint: WorkerChatMetrics.Color.logoTint) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: WorkerChatMetrics.logoSide, height: WorkerChatMetrics.logoSide)
                .padding(.leading, style.timeColumnWidth)
        }
    }
}
