import QuestmasterCore
import SwiftUI

private struct DashboardLogFigureKey: LayoutValueKey {
    static let defaultValue = false
}

/// What a child of the Log's layout is: an entry of its own, a plain paragraph with TextKit's measure in the whole and the cut variant (the layout
/// draws one of the two and gives the other no size), or the figure.
private enum DashboardLogChildRole {
    case entry
    case paragraph(DashboardParagraphMeasure)
    case paragraphCut
}

private struct DashboardLogRoleKey: LayoutValueKey {
    static let defaultValue = DashboardLogChildRole.entry
}

/// The gap between a child and the one above it.
private struct DashboardLogGapKey: LayoutValueKey {
    static let defaultValue: CGFloat = 0
}

/// The Log's layout (`DashboardLogFloat`): its children stand one above the other, the newest on the Log's bottom, and the figure stands at the
/// bottom left with its feet on that bottom. The children level with the figure are set in to its right (its own width and `gap`); the older
/// ones above its top run the whole width. A plain paragraph that reaches across the figure's top is cut: its lines above run the whole width
/// and the lines level with it are set in, the way text wraps round a float. A child's height depends on its width, so the layout measures each
/// from the newest up as the rule asks; a paragraph's height is TextKit's (`DashboardParagraphMeasure`), which finds where the lines break, and
/// it is drawn in that height. The figure is the child marked `logFigure()`; with `figure` empty (no art) nothing is set in. The layout is as
/// tall as the entries, or as the figure when they are shorter.
struct DashboardLogFloatLayout: Layout {
    /// The figure's slot: its own width and height, standing at the Log's bottom left. The figure's box may reach left of it by `figureOffset`.
    var figure: DashboardFigureSlot
    var gap: CGFloat

    /// How far the figure sets the text in.
    private var inset: CGFloat { CGFloat(figure.width) + gap }

    private struct Entry {
        let view: LayoutSubview
        let cut: LayoutSubview?
        let measure: DashboardParagraphMeasure?
        let gapBefore: CGFloat
    }

    struct Cache {
        var width: CGFloat?
        var count = 0
        var fits: [DashboardLogFloat.Fit] = []
        var heights: [CGFloat] = []
        var total: CGFloat = 0
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache()
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? DashboardLayout.paneContentWidth
        resolve(width: width, subviews: subviews, cache: &cache)
        return CGSize(width: width, height: max(cache.total, CGFloat(figure.height)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        resolve(width: bounds.width, subviews: subviews, cache: &cache)
        for subview in subviews where subview[DashboardLogFigureKey.self] {
            subview.place(
                at: CGPoint(x: bounds.minX + CGFloat(figure.figureOffset), y: bounds.maxY - CGFloat(figure.height)), anchor: .topLeading,
                proposal: ProposedViewSize(width: CGFloat(figure.figureWidth), height: CGFloat(figure.height))
            )
        }
        let hidden = ProposedViewSize(width: 0, height: 0)
        var y = bounds.maxY
        for (index, entry) in entries(of: subviews).enumerated().reversed() {
            let height = cache.heights[index]
            y -= height
            let origin = CGPoint(x: bounds.minX, y: y)
            switch cache.fits[index] {
            case .full:
                entry.view.place(at: origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: height))
                entry.cut?.place(at: origin, anchor: .topLeading, proposal: hidden)
            case .narrow:
                entry.view.place(
                    at: CGPoint(x: origin.x + inset, y: y), anchor: .topLeading,
                    proposal: ProposedViewSize(width: bounds.width - inset, height: height)
                )
                entry.cut?.place(at: origin, anchor: .topLeading, proposal: hidden)
            case .straddle:
                entry.view.place(at: origin, anchor: .topLeading, proposal: hidden)
                entry.cut?.place(at: origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: height))
            }
            y -= entry.gapBefore
        }
    }

    /// The entries in order: each child but the figure and the cut variants, which belong to the paragraph before them.
    private func entries(of subviews: Subviews) -> [Entry] {
        var entries: [Entry] = []
        var index = 0
        while index < subviews.count {
            let view = subviews[index]
            index += 1
            if view[DashboardLogFigureKey.self] {
                continue
            }
            let gapBefore = view[DashboardLogGapKey.self]
            if case .paragraph(let measure) = view[DashboardLogRoleKey.self], index < subviews.count, case .paragraphCut = subviews[index][DashboardLogRoleKey.self] {
                entries.append(Entry(view: view, cut: subviews[index], measure: measure, gapBefore: gapBefore))
                index += 1
            } else {
                entries.append(Entry(view: view, cut: nil, measure: nil, gapBefore: gapBefore))
            }
        }
        return entries
    }

    private func resolve(width: CGFloat, subviews: Subviews, cache: inout Cache) {
        if cache.width == width, cache.count == subviews.count {
            return
        }
        let entries = entries(of: subviews)
        let narrow = width - inset
        func height(_ index: Int, _ fit: DashboardLogFloat.Fit) -> CGFloat {
            let entry = entries[index]
            switch (fit, entry.measure) {
            case (.full, let measure?): return measure.height(width: width)
            case (.narrow, let measure?): return measure.height(width: narrow)
            case (.straddle(let depth), let measure?): return measure.straddle(width: width, narrow: narrow, depth: CGFloat(depth)).height
            case (.full, nil), (.straddle, nil): return entry.view.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
            case (.narrow, nil): return entry.view.sizeThatFits(ProposedViewSize(width: narrow, height: nil)).height
            }
        }
        // The rule asks for a height more than once; a measured one is held for the pass.
        var held: [Int: [String: CGFloat]] = [:]
        func measured(_ index: Int, _ fit: DashboardLogFloat.Fit) -> Double {
            let key = "\(fit)"
            if let known = held[index]?[key] {
                return Double(known)
            }
            let value = height(index, fit)
            held[index, default: [:]][key] = value
            return Double(value)
        }
        let fits = DashboardLogFloat.fits(
            count: entries.count, figureHeight: figure.height, gapBefore: { Double(entries[$0].gapBefore) },
            canSplit: { entries[$0].measure != nil }, height: measured
        )
        let heights = entries.indices.map { CGFloat(measured($0, fits[$0])) }
        cache.width = width
        cache.count = subviews.count
        cache.fits = fits
        cache.heights = heights
        cache.total = zip(heights, entries).enumerated().reduce(0) { $0 + $1.element.0 + ($1.offset == 0 ? 0 : $1.element.1.gapBefore) }
    }
}

extension View {
    /// Marks the Log layout's figure: the one child that is not an entry.
    func logFigure() -> some View {
        layoutValue(key: DashboardLogFigureKey.self, value: true)
    }

    /// The gap between this entry of the Log and the one above it.
    func logGap(_ gap: CGFloat) -> some View {
        layoutValue(key: DashboardLogGapKey.self, value: gap)
    }

    /// A plain paragraph drawn whole; the next child must be its cut variant (`logParagraphCut`).
    func logParagraph(_ measure: DashboardParagraphMeasure, gap: CGFloat) -> some View {
        logGap(gap).layoutValue(key: DashboardLogRoleKey.self, value: .paragraph(measure))
    }

    /// The same paragraph drawn cut at the figure's top, which stands where the whole one does.
    func logParagraphCut() -> some View {
        layoutValue(key: DashboardLogRoleKey.self, value: .paragraphCut)
    }
}

/// What the Log draws.
enum DashboardLogContent {
    /// A master's chat: the entries newest last.
    case chat(items: [DashboardChatItem], portrait: SessionPortrait?)
    /// A worker's recent lines, oldest first.
    case workerLines([WorkerChatLine])
    /// A master's latest message, while its conversation is not there.
    case message(DashboardPaneMessage)
    /// The ghost of the entries to come (`DashboardLogSkeleton`).
    case skeleton(isChat: Bool)
    /// Nothing to show: the figure alone.
    case empty

    var isChat: Bool {
        if case .chat = self {
            return true
        }
        return false
    }
}

/// The figure the Log carries and the slot it stands in.
struct DashboardLogFigure {
    let store: DashboardStore
    let sessionID: String
    let slot: DashboardFigureSlot
}

/// The pane's Log body, one view for every phase (the skeleton, the chat, a worker's lines, the latest message, nothing), so the figure in it
/// keeps its place in the tree and does not start again when the Log fills in. It is a scroll view that opens at its bottom
/// (`DashboardLogArea`); the figure stands at the bottom left of its content and the entries level with it are set in
/// (`DashboardLogFloatLayout`), so scrolling up takes the figure away with the entries beside it. A master's chat fills in two steps
/// (`DashboardChatFill`): the newest entries that fill the room first, the older ones on the next run-loop turn, above them, with no glide
/// (`WorkerChatBottomFollower` is told the content grew above the bottom). A pane for another session is another view (`DashboardPaneView`
/// keys the Log by session), so a step still to come for a session the cursor has left is dropped with it.
struct DashboardPaneLog: View {
    let content: DashboardLogContent
    var figure: DashboardLogFigure?
    /// Runs the second step: the next run-loop turn; a self-test holds it to look at the first.
    var scheduleSecondStep: (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }
    @State private var showsAll = false

    var body: some View {
        let stepped = content.isChat && showsAll
        DashboardLogArea(revision: stepped ? 1 : 0, trimCount: stepped ? 1 : 0) { room in
            DashboardLogFloatLayout(
                figure: figure?.slot ?? DashboardFigureSlot(width: 0, height: 0),
                gap: DashboardLayout.logFigureGap
            ) {
                entries(room: room)
                // Last, so it draws over the entries (decided 2026-12-11): a pose or its effects past the idle's slot may cross the text, and the
                // pointer passes through it to the entries under it.
                if let figure, figure.slot.width > 0 {
                    DashboardFigure(store: figure.store, sessionID: figure.sessionID, slot: figure.slot)
                        .allowsHitTesting(false)
                        .logFigure()
                }
            }
        }
        .onChange(of: content.isChat) { _, _ in showsAll = false }
    }

    @ViewBuilder
    private func entries(room: CGFloat) -> some View {
        switch content {
        case .chat(let items, let portrait):
            let count = showsAll ? items.count : DashboardChatFill.firstStepCount(of: items, room: Double(room))
            let cutInset = figure.map { CGFloat($0.slot.width) + DashboardLayout.logFigureGap } ?? 0
            ForEach(items.suffix(count).flatMap(DashboardChatChild.children(of:))) { child in
                chatChild(child, portrait: portrait, cutInset: cutInset)
            }
            .onAppear {
                if count < items.count, !showsAll {
                    scheduleSecondStep { showsAll = true }
                }
            }
        case .workerLines(let lines):
            // The Worker Log's own rows: its spacing, padding and time column, every line in full, at the Battle Report's size.
            ForEach(lines) { line in
                WorkerChatLineView(line: line, style: .dashboard)
                    .equatable()
                    .logGap(WorkerChatLineStyle.dashboard.itemGap)
            }
        case .message(let message):
            ForEach(Array(message.paragraphs.enumerated()), id: \.offset) { _, paragraph in
                Text(paragraph)
                    .font((message.isFinal ? AppFonts.dashboardChat : AppFonts.dashboardMessage).swiftUI)
                    .foregroundStyle((message.isFinal ? AppPalette.muted : AppPalette.dim).swiftUI)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .logGap(DashboardLayout.paneSpacing)
            }
        case .skeleton(let isChat):
            DashboardLogSkeleton(isChat: isChat, barLimit: figure.map { DashboardLayout.paneContentWidth - CGFloat($0.slot.width) - DashboardLayout.logFigureGap })
        case .empty:
            EmptyView()
        }
    }

    /// One child of a chat entry: a plain paragraph is a whole and a cut child, which the layout pairs; the rest stand as they are.
    @ViewBuilder
    private func chatChild(_ child: DashboardChatChild, portrait: SessionPortrait?, cutInset: CGFloat) -> some View {
        let view = DashboardChatChildView(child: child, portrait: portrait, cutInset: cutInset).equatable()
        switch child.kind {
        case .paragraph(let paragraph): view.logParagraph(paragraph.measure, gap: child.gapBefore)
        case .paragraphCut: view.logGap(child.gapBefore).logParagraphCut()
        case .userBubble, .userLine, .block, .agentLine: view.logGap(child.gapBefore)
        }
    }
}
