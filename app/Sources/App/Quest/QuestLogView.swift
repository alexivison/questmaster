import AppKit
import QuestmasterCore
import SwiftUI

/// The page's positions come from user-quests-modal-v3.svg, and from -v2-nobody.svg for the plain page, whose ink v3
/// keeps, re-fitted to the 5pt rhythm (2026-10-22). Baselines are where the design's glyph outlines sit. The sheet
/// follows its window (`WindowSheetSize`, as Settings does); `QuestLogLayout` places its parts.
enum QuestLogMetrics {
    /// The columns start `ModalFormMetrics.contentTop` down, under the shared header.
    static let contentTop = ModalFormMetrics.contentTop
    /// Between the columns, and between the filter and the list.
    static let columnGap = Space.section
    static let filterGap = Space.section
    /// Between the columns and the sheet's edges.
    static let inset = PanelMetrics.contentInset
    /// Page: the design's 473 wide page, its parchment clipped to the top 594.
    static let svgPageWidth: CGFloat = 473
    static let svgParchmentHeight: CGFloat = 594
    static let pageCornerRadius: CGFloat = 5
    static let parchmentEdgeStroke: CGFloat = 3
    static let parchmentEdgeOpacity = 0.35
    static let parchmentOpacity = 0.7
    /// Page ink, page-local, for the design's 12pt description: the titled page's title baseline 34 down, the
    /// description's 36 below it; a plain page's line sits on a baseline 32 down. `QuestLogPageType` sizes the text to the page
    /// and scales these with it. Both start `inkTop` further down, and the ink is `inkInset` in on each side, so it stands clear
    /// of the torn edges. The dates and the buttons are anchored at the foot of the page.
    static let inkInset = Space.group
    static let inkTop = Space.section
    static let titleBaseline: CGFloat = 34
    static let plainBaseline: CGFloat = 32
    static let bodyBaselineGap: CGFloat = 36
    static let inkBottomInset: CGFloat = 25
    /// How far in from the page's bottom (top) edge the ink fades while more of it lies below (above).
    static let overflowFadeHeight: CGFloat = 30
    /// Footer: each diamond sits `footerDiamondGap` after the part before it and before the next part; its centre
    /// sits 3.5 above the baseline.
    static let footerDiamondSvgSize: CGFloat = 5.66
    static let footerDiamondGap = Space.item
    static let footerDiamondRaise: CGFloat = 3.5
    /// Buttons: the shared angled buttons at the design's 200 wide, 10 apart, centred, narrower where the page can't
    /// hold them; `buttonTopGap` under the dates and `buttonBottomInset` above the page's foot.
    static let buttonWidth: CGFloat = 200
    static let buttonSpacing = Space.item
    static let buttonTopGap = Space.section
    static let buttonBottomInset = Space.section
    /// The least room the buttons keep to the page's sides, on a page too narrow for their full width.
    static let buttonSideInset = Space.section
}

/// Where the Quest Log's parts sit in a sheet of one size: the projects, the list and the page side by side
/// (`QuestLogColumns`), from under the header to `inset` above the sheet's foot.
struct QuestLogLayout: Equatable {
    let sheetSize: CGSize
    let sidebarWidth = CGFloat(QuestLogColumns.sidebarWidth)
    let listWidth: CGFloat
    let pageSize: CGSize
    /// The page's text, sized to the page.
    let type: QuestLogPageType
    let titleFont: NSFont
    let bodyFont: NSFont
    let footerFont: NSFont

    init(sheetSize: CGSize) {
        self.sheetSize = sheetSize
        let columns = QuestLogColumns(sheetWidth: sheetSize.width, inset: QuestLogMetrics.inset, gap: QuestLogMetrics.columnGap)
        listWidth = columns.listWidth
        pageSize = CGSize(width: columns.pageWidth, height: sheetSize.height - QuestLogMetrics.contentTop - QuestLogMetrics.inset)
        type = QuestLogPageType(pageWidth: columns.pageWidth)
        titleFont = AppFonts.questLogTitle(size: type.titleSize)
        bodyFont = AppFonts.monospaced(size: type.bodySize)
        footerFont = AppFonts.monospaced(size: type.footerSize)
    }

    /// The uniform scale of the page's parchment: the design's page width at this page's width.
    var pageScale: CGFloat { pageSize.width / QuestLogMetrics.svgPageWidth }
    /// The parchment fills the page exactly, its height scaled on its own, so its torn edges keep all four sides at any
    /// page shape. The width keeps `pageScale`, so the edges' widths stay true.
    var parchmentScaleY: CGFloat { pageSize.height / QuestLogMetrics.svgParchmentHeight }
    var bodyWidth: CGFloat { pageSize.width - 2 * QuestLogMetrics.inkInset }
    var buttonWidth: CGFloat {
        min(QuestLogMetrics.buttonWidth, ((pageSize.width - 2 * QuestLogMetrics.buttonSideInset - 2 * QuestLogMetrics.buttonSpacing) / 3).rounded(.down))
    }
}

struct QuestLogView: View {
    let store: QuestLogStore
    let filter: QuestLogFilter
    let layout: QuestLogLayout
    var pageScroll = QuestLogPageScroll()
    var onCommand: (ListCommand) -> Void
    /// What a click on a file or an item of a context menu asked for.
    var onEffect: (QuestLogEffect) -> Void = { _ in }

    var body: some View {
        VStack(spacing: 0) {
            ModalSheetHeader(title: "Quest Log")
            HStack(alignment: .top, spacing: QuestLogMetrics.columnGap) {
                QuestLogSidebar(store: store, filter: filter)
                    .frame(width: layout.sidebarWidth)
                VStack(spacing: QuestLogMetrics.filterGap) {
                    // Above the list: the filter's suggestion dropdown opens over it.
                    filterBar
                        .zIndex(1)
                    QuestLogList(store: store, filter: filter, onEffect: onEffect)
                }
                .frame(width: layout.listWidth)
                QuestLogPageView(page: store.selectedPage, pageID: store.selectedID, pageScroll: pageScroll, layout: layout, emptyReason: store.emptyReason, focusedAttachmentID: store.focusedAttachmentID, onCommand: onCommand, onAttachmentMenu: runAttachmentMenu)
            }
            .frame(height: layout.pageSize.height, alignment: .top)
            .padding(.horizontal, QuestLogMetrics.inset)
        }
        .frame(width: layout.sheetSize.width, height: layout.sheetSize.height, alignment: .top)
        .scoopedPanel()
    }

    private var filterBar: some View {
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
    }

    private func runAttachmentMenu(_ action: QuestAttachmentMenuAction, on id: String) {
        store.runMenu(action, onAttachment: id).map(onEffect)
    }
}

/// The Quest Log as an entry on the in-window modal stack. While it is the top modal it takes every plain key:
/// its own keys become commands and the rest are swallowed so they never reach the terminal underneath.
/// The shared modal monitor routes ⇧⌘H/J/K/L here before disabled menus can swallow them. A modal it opens (Edit,
/// Abandon's confirmation, New Session) goes on top and takes the keys until it closes.
struct QuestLogModal: View {
    static let stackID: AnyHashable = "quest-log"

    let store: QuestLogStore
    let filter: QuestLogFilter
    let pageScroll: QuestLogPageScroll
    var onCommand: (ListCommand) -> Void
    var onEffect: (QuestLogEffect) -> Void = { _ in }
    @Environment(\.modalRoom) private var room

    var body: some View {
        // A fresh page per opening, so the parchment unrolls when the log opens and not on later changes.
        QuestLogView(
            store: store,
            filter: filter,
            layout: QuestLogLayout(sheetSize: WindowSheetSize.fitting(room: room, margin: InWindowModal.margin)),
            pageScroll: pageScroll,
            onCommand: onCommand,
            onEffect: onEffect
        )
        .id(store.openGeneration)
        .background(SheetKeyEventMonitor(onKeyDown: handle))
    }

    private func handleNavigation(_ direction: NavigationDirection, in window: NSWindow?) {
        if direction == .left || direction == .right {
            let editing = window?.firstResponder is NSTextView
            if editing {
                // The filter stands in the list's column, so the step starts there.
                store.focusList()
            }
            if store.moveArea(by: direction == .left ? -1 : 1), editing {
                window?.makeFirstResponder(nil)
            }
            return
        }
        if let command = ListCommand.navigation(for: direction) {
            onCommand(command)
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        // ⇧⌘J/K move the list and ⇧⌘H/L the keys between the areas, before the command check and before the filter's text sees the press.
        if let direction = Keymap.NavigationChord.direction(for: event.keymapPress) {
            handleNavigation(direction, in: event.window)
            return true
        }
        if event.modifierFlags.contains(.command) {
            return false
        }
        // While the filter is being edited its field editor takes the keys (its arrows, Return and Esc come
        // back through `QuestLogFilter.handleCommand`).
        if event.window?.firstResponder is NSTextView {
            return false
        }
        if let command = store.command(for: event.keymapPress) {
            onCommand(command)
        }
        return true
    }
}

extension InWindowModalStack {
    func presentQuestLog(_ modal: QuestLogModal) {
        present(id: QuestLogModal.stackID, kind: .questLog, AnyView(modal))
    }
}

// MARK: - Projects

/// The projects with quests, under a section header with their count. They filter the list as the Dashboard's do: a click,
/// or Space with the keys here, ticks a project in or out (`QuestLogStore`).
private struct QuestLogSidebar: View {
    let store: QuestLogStore
    let filter: QuestLogFilter

    var body: some View {
        ScrollViewReader { proxy in
            ListScrollView(indicators: .never) {
                VStack(alignment: .leading, spacing: SidebarMetrics.spacing) {
                    if !store.projectRows.isEmpty {
                        SectionHeader(title: "Project", trailing: "\(store.projectRows.count)", titleColor: AppPalette.textBody)
                    }
                    ForEach(store.projectRows) { project in
                        row(project).id(project.id)
                    }
                }
                // Room for the plates' shadows inside the scroll view's clip.
                .padding(.horizontal, Elevation.raised.bleed)
                .padding(.bottom, Elevation.raised.bleed)
            }
            .padding(.horizontal, -Elevation.raised.bleed)
            .onAppear { scroll(proxy, to: store.projectRows.first { store.projectFilter.contains($0.id) }?.id) }
            .onChange(of: store.projectCursorID) { _, id in scroll(proxy, to: id) }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, to id: String?) {
        if let id {
            proxy.scrollTo(id)
        }
    }

    private func row(_ project: QuestLogProject) -> some View {
        let isActive = store.projectFilter.contains(project.id)
        let hasCursor = store.area == .projects && project.id == store.projectCursorID
        return ProjectSidebarRow(
            name: project.name, color: project.color, count: project.questCount, isActive: isActive,
            look: ShellRowStyle.look(viewed: isActive, cursor: hasCursor),
            accessibilityHint: "Show only this project's quests", framed: true,
            onClick: {
                filter.leave()
                store.clickProject(project.id)
            }
        )
    }
}

// MARK: - List

/// One row per visible quest, newest first.
private struct QuestLogList: View {
    let store: QuestLogStore
    let filter: QuestLogFilter
    /// What an item of a row's context menu asked for.
    var onEffect: (QuestLogEffect) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ListScrollView(indicators: .never) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(store.visibleQuests) { quest in
                        row(quest).id(quest.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // The view is rebuilt per opening, so the kept selection is scrolled to as it appears.
            .onAppear { scroll(proxy, to: store.selectedID) }
            .onChange(of: store.selectedID) { _, id in
                scroll(proxy, to: id)
            }
            .onChange(of: store.scrollNonce) { _, _ in
                scroll(proxy, to: store.selectedID)
            }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, to id: String?) {
        guard let id else {
            return
        }
        proxy.scrollTo(id)
    }

    private func row(_ quest: QuestItem) -> some View {
        QuestLogRow(
            quest: quest,
            projectColor: store.projectColor(for: quest),
            isSelected: quest.id == store.selectedID,
            isMarked: store.markedIDs.contains(quest.id)
        )
        // The pointer shows the hover look; a click or the keys change the selection, which the page follows.
        .onTapGesture {
            filter.leave()
            store.select(quest.id)
        }
        .contextMenu {
            RowMenuItems(.quest(isMarked: store.markedIDs.contains(quest.id), count: store.menuCount(for: quest.id))) { action in
                store.runMenu(action, on: quest.id).map(onEffect)
            }
        }
    }
}

// MARK: - Page

private struct QuestLogPageView: View {
    let page: QuestLogPage?
    let pageID: String?
    let pageScroll: QuestLogPageScroll
    let layout: QuestLogLayout
    /// Why there is no page to show, when there is none.
    let emptyReason: ListEmptyReason
    let focusedAttachmentID: String?
    var onCommand: (ListCommand) -> Void
    /// A file's click (open) or an item of its context menu, with the file's ID.
    var onAttachmentMenu: (QuestAttachmentMenuAction, String) -> Void
    @State private var unrolled = false
    @State private var inked = false

    var body: some View {
        ZStack(alignment: .top) {
            paper
                .modifier(UnrollMask(progress: unrolled ? 1 : 0))
            VStack(spacing: 0) {
                ink
                    .frame(maxHeight: .infinity, alignment: .top)
                    .animation(Motion.animation(.fast), value: pageID)
                buttons
                    .padding(.top, QuestLogMetrics.buttonTopGap)
                    .padding(.bottom, QuestLogMetrics.buttonBottomInset)
            }
            .opacity(inked ? 1 : 0)
        }
        .frame(width: layout.pageSize.width, height: layout.pageSize.height)
        .onAppear(perform: unroll)
    }

    /// The paper is exactly the page's rectangle. The parchment covers it, so it can be taller: the clip keeps it inside.
    private var paper: some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: QuestLogMetrics.pageCornerRadius)
                .fill(AppPalette.item.swiftUI)
            QuestLogParchment(layout: layout)
                .frame(width: layout.pageSize.width, height: layout.pageSize.height)
        }
        .frame(width: layout.pageSize.width, height: layout.pageSize.height, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: QuestLogMetrics.pageCornerRadius))
    }

    /// Plays once per opening (the view is rebuilt for each): the paper unrolls top to bottom, and the ink follows
    /// it down. Reduce Motion skips it: the paper is just there.
    private func unroll() {
        withAnimation(Motion.animation(.standard)) {
            unrolled = true
        }
        withAnimation(Motion.animation(.standard, after: .fast)) {
            inked = true
        }
    }

    @ViewBuilder private var ink: some View {
        if let page {
            VStack(spacing: 0) {
                scrollableInk(page)
                QuestLogFooter(page: page, layout: layout)
                    .padding(.top, Space.item)
            }
            .id(pageID)
            .transition(.opacity)
        } else {
            EmptyState(color: AppPalette.panel, reason: emptyReason)
        }
    }

    private var buttons: some View {
        HStack(spacing: QuestLogMetrics.buttonSpacing) {
            Button("Send forth") { onCommand(.start) }
                .buttonStyle(GoldButtonStyle(width: layout.buttonWidth))
            Button("Edit") { onCommand(.edit) }
                .buttonStyle(OutlineButtonStyle(width: layout.buttonWidth))
            Button("Abandon") { onCommand(.delete) }
                .buttonStyle(DangerButtonStyle(width: layout.buttonWidth))
        }
        .disabled(page == nil)
    }

    private func scrollableInk(_ page: QuestLogPage) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                QuestLogInk(page: page, layout: layout, focusedAttachmentID: focusedAttachmentID, onAttachmentMenu: onAttachmentMenu)
                    .background(ScrollerHider(onApply: { scrollView in
                        hideScroller(on: scrollView)
                        pageScroll.attach(scrollView)
                    }))
            }
            .scrollIndicators(.hidden)
            // The overflow cue: while more ink lies below (or above, once scrolled), it fades out over the
            // page's last (or first) lines. Only the ink fades; the paper stays as it is.
            .mask {
                let ink = AppPalette.mask.swiftUI
                VStack(spacing: 0) {
                    LinearGradient(colors: [pageScroll.moreAbove ? .clear : ink, ink], startPoint: .top, endPoint: .bottom)
                        .frame(height: QuestLogMetrics.overflowFadeHeight)
                    ink
                    LinearGradient(colors: [ink, pageScroll.moreBelow ? .clear : ink], startPoint: .top, endPoint: .bottom)
                        .frame(height: QuestLogMetrics.overflowFadeHeight)
                }
            }
            .animation(Motion.animation(.fast), value: pageScroll.moreBelow)
            .animation(Motion.animation(.fast), value: pageScroll.moreAbove)
            .onChange(of: focusedAttachmentID) { _, id in
                if let id { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }
}

/// The unroll: the paper shows from the top down to `progress` of its height. SwiftUI animates the one
/// value and only this mask's scale changes per frame; the parchment Canvas under it never redraws.
private struct UnrollMask: ViewModifier, Animatable {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content.mask(alignment: .top) {
            Rectangle().scaleEffect(x: 1, y: progress, anchor: .top)
        }
    }
}

private struct QuestLogInk: View {
    let page: QuestLogPage
    let layout: QuestLogLayout
    let focusedAttachmentID: String?
    /// A file's click (open) or an item of its context menu, with the file's ID.
    var onAttachmentMenu: (QuestAttachmentMenuAction, String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.item) {
            content
            if !page.attachments.isEmpty { attachments }
        }
        .padding(.bottom, QuestLogMetrics.inkBottomInset)
    }

    private var content: some View {
        Group {
            switch page.layout {
            case .titled:
                BaselineColumn(gaps: [QuestLogMetrics.inkTop + layout.type.scaled(QuestLogMetrics.titleBaseline), layout.type.scaled(QuestLogMetrics.bodyBaselineGap)]) {
                    title
                    paragraph(page.body)
                }
            case .plain:
                BaselineColumn(gaps: [QuestLogMetrics.inkTop + layout.type.scaled(QuestLogMetrics.plainBaseline)]) {
                    paragraph(page.title)
                }
            }
        }
    }

    private var attachments: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: QuestAttachmentMetrics.side, maximum: QuestAttachmentMetrics.side), spacing: Space.item)], alignment: .leading, spacing: Space.item) {
            ForEach(page.attachments) { attachment in
                QuestAttachmentThumbnail(attachment: attachment, highlighted: attachment.id == focusedAttachmentID) { onAttachmentMenu(.open, attachment.id) }
                    .contextMenu { RowMenuItems(.questAttachment) { onAttachmentMenu($0, attachment.id) } }
                    .id(attachment.id)
            }
        }
        .padding(.horizontal, QuestLogMetrics.inkInset)
    }

    /// Plain page text: the description, or a title-only quest's one line.
    private func paragraph(_ text: String) -> some View {
        Text(QuestLogPage.wrapped(text, columns: columns(layout.bodyWidth, layout.bodyFont)))
            .font(layout.bodyFont.swiftUI)
            .lineSpacing(layout.type.bodyLineHeight - naturalLineHeight(layout.bodyFont))
            .foregroundStyle(AppPalette.panel.swiftUI)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: layout.bodyWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, QuestLogMetrics.inkInset)
    }

    private var title: some View {
        Text(page.title)
            .font(layout.titleFont.swiftUI)
            .foregroundStyle(AppPalette.panel.swiftUI)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: layout.bodyWidth)
            .frame(maxWidth: .infinity)
    }
}

private struct QuestLogFooter: View {
    let page: QuestLogPage
    let layout: QuestLogLayout

    /// The dates stay at the foot of the parchment while the content scrolls above.
    var body: some View {
        // The separator's width in whole columns, rounded up, so a line never runs past the body.
        let separatorWidth = 2 * QuestLogMetrics.footerDiamondGap + QuestLogMetrics.footerDiamondSvgSize
        let separatorColumns = Int((separatorWidth / columnWidth(layout.footerFont)).rounded(.up))
        let lines = page.footerLines(columns: columns(layout.bodyWidth, layout.footerFont), separatorColumns: separatorColumns)
        return VStack(alignment: .leading, spacing: layout.type.footerLineHeight - naturalLineHeight(layout.footerFont)) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, parts in
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                        if index > 0 {
                            SVGShape(d: QuestLogArt.footerDiamond, origin: CGPoint(x: 81, y: 231.672))
                                .fill(AppPalette.panel.swiftUI)
                                .frame(width: QuestLogMetrics.footerDiamondSvgSize, height: QuestLogMetrics.footerDiamondSvgSize)
                                .alignmentGuide(.firstTextBaseline) { d in d.height / 2 + QuestLogMetrics.footerDiamondRaise }
                                .padding(.leading, QuestLogMetrics.footerDiamondGap)
                        }
                        Text(part)
                            .padding(.leading, index > 0 ? QuestLogMetrics.footerDiamondGap : 0)
                    }
                }
            }
        }
        .font(layout.footerFont.swiftUI)
        .foregroundStyle(AppPalette.panel.swiftUI)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, QuestLogMetrics.inkInset)
    }
}

/// The user's parchment, drawn from the design's path data to fill the page (scaled per axis, see
/// `QuestLogLayout.parchmentScaleY`): the paper, the folds masked to its outline, and a 3pt edge stroke of which only
/// the inner half shows, all at the design's 0.7 group opacity.
private struct QuestLogParchment: View {
    let layout: QuestLogLayout
    private static let outline = SVGPath.parse(QuestLogArt.parchmentOutline)
    private static let edge = SVGPath.parse(QuestLogArt.parchmentEdge)
    private static let pieces = QuestLogArt.parchment.map { (color(for: $0.role).swiftUI.opacity($0.opacity), SVGPath.parse($0.d)) }

    var body: some View {
        Canvas { context, size in
            context.clip(to: Path(CGRect(origin: .zero, size: size)))
            context.scaleBy(x: layout.pageScale, y: layout.parchmentScaleY)
            context.fill(Self.outline, with: .color(AppPalette.parchment.swiftUI))
            context.clip(to: Self.outline)
            for (color, path) in Self.pieces {
                context.fill(path, with: .color(color))
            }
            context.stroke(Self.edge, with: .color(AppPalette.parchmentInk.swiftUI.opacity(QuestLogMetrics.parchmentEdgeOpacity)), lineWidth: QuestLogMetrics.parchmentEdgeStroke)
        }
        .opacity(QuestLogMetrics.parchmentOpacity)
    }

    private static func color(for role: QuestLogArt.Role) -> NSColor {
        switch role {
        case .paper: AppPalette.parchment
        case .paperShade: AppPalette.parchmentShade
        case .ink: AppPalette.parchmentInk
        case .rust: AppPalette.parchmentRust
        case .plum: AppPalette.parchmentPlum
        case .highlight: AppPalette.parchmentHighlight
        case .highlightWarm: AppPalette.parchmentHighlightWarm
        case .white: AppPalette.parchmentWhite
        }
    }
}

// MARK: - Shared pieces

/// Absolute SVG path data as a shape, shifted so `origin` lands at the frame's top-left.
private struct SVGShape: Shape {
    let path: Path

    init(d: String, origin: CGPoint = .zero) {
        path = SVGPath.parse(d, dx: -origin.x, dy: -origin.y)
    }

    func path(in rect: CGRect) -> Path {
        path.offsetBy(dx: rect.minX, dy: rect.minY)
    }
}

/// Stacks views so each one's first baseline sits `gaps[i]` below the previous one's last baseline
/// (the first one's below the top), the way the design spaces the page.
private struct BaselineColumn: Layout {
    let gaps: [CGFloat]

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        return CGSize(width: width, height: frames(width: width, subviews: subviews).last?.maxY ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(width: bounds.width, subviews: subviews)) {
            subview.place(at: CGPoint(x: bounds.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(width: CGFloat, subviews: Subviews) -> [CGRect] {
        var lastBaseline: CGFloat = 0
        return subviews.enumerated().map { index, subview in
            let dimensions = subview.dimensions(in: ProposedViewSize(width: width, height: nil))
            let top = lastBaseline + (index < gaps.count ? gaps[index] : 0) - dimensions[.firstTextBaseline]
            lastBaseline = top + dimensions[.lastTextBaseline]
            return CGRect(x: 0, y: top, width: width, height: dimensions.height)
        }
    }
}

/// How many characters of a monospaced `font` fit in `width`.
private func columns(_ width: CGFloat, _ font: NSFont) -> Int {
    Int(width / columnWidth(font))
}

/// One character's advance in a monospaced `font`.
private func columnWidth(_ font: NSFont) -> CGFloat {
    ("M" as NSString).size(withAttributes: [.font: font]).width
}

/// The line height SwiftUI sets a font on: its ascent and descent each rounded to whole points (measured
/// 14 for the 11pt mono, 16 for the 12pt).
private func naturalLineHeight(_ font: NSFont) -> CGFloat {
    font.ascender.rounded() + (-font.descender).rounded() + font.leading
}

/// The page's scroll view, for the page keys (PageUp/PageDown, ⌃u/⌃d) and for the overflow cue. It follows
/// whichever page is showing; `moreBelow` changes only when the ink starts or stops running past the bottom.
@Observable
@MainActor
final class QuestLogPageScroll {
    private(set) var moreBelow = false
    private(set) var moreAbove = false
    @ObservationIgnored private weak var scrollView: NSScrollView?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    func attach(_ scrollView: NSScrollView) {
        guard scrollView !== self.scrollView else {
            refresh()
            return
        }
        observers.forEach(NotificationCenter.default.removeObserver)
        self.scrollView = scrollView
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.documentView?.postsFrameChangedNotifications = true
        observers = [
            (NSView.boundsDidChangeNotification, scrollView.contentView as NSView),
            (NSView.frameDidChangeNotification, scrollView.documentView),
        ].compactMap { name, view in
            view.map { NotificationCenter.default.addObserver(forName: name, object: $0, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            } }
        }
        refresh()
    }

    /// Scrolls by `pages` of the visible height, gliding, clamped to the ink.
    func scroll(byPages pages: Double) {
        guard let clipView = scrollView?.contentView else {
            return
        }
        scroll(to: clipView.bounds.origin.y + clipView.bounds.height * CGFloat(pages), glides: true)
    }

    private func scroll(to offset: CGFloat, glides: Bool) {
        guard let scrollView else {
            return
        }
        let maxOffset = max(0, (scrollView.documentView?.frame.height ?? 0) - scrollView.contentView.bounds.height)
        WorkerChatMotion.scroll(scrollView, toOffset: min(max(0, offset), maxOffset), glides: glides)
        refresh()
    }

    private func refresh() {
        guard let scrollView else {
            return
        }
        let below = (scrollView.documentView?.frame.height ?? 0) - scrollView.contentView.bounds.maxY > 1
        let above = scrollView.contentView.bounds.minY > 1
        if below != moreBelow {
            moreBelow = below
        }
        if above != moreAbove {
            moreAbove = above
        }
    }
}
