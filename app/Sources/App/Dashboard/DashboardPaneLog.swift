import QuestmasterCore
import SwiftUI

private struct DashboardLogFigureKey: LayoutValueKey {
    static let defaultValue = false
}

/// The Log's layout (`DashboardLogFloat`): its entries stand one above the other, the newest on the Log's bottom, and the figure stands at the
/// bottom left with its feet on that bottom. The entries level with the figure are set in to its right (its own width and `gap`); the older
/// ones above its top run the whole width. An entry's height depends on its width, so the layout measures each from the newest up as the rule asks.
/// The figure is the child marked `logFigure()`; with `figure` empty (no art) nothing is set in. The layout is as tall as the entries, or as the
/// figure when they are shorter.
struct DashboardLogFloatLayout: Layout {
    /// The figure's slot: its own width and height, standing at the Log's bottom left. The figure's box may reach left of it by `figureOffset`.
    var figure: DashboardFigureSlot
    var gap: CGFloat
    var spacing: CGFloat

    struct Cache {
        var width: CGFloat?
        var count = 0
        var heights: [CGFloat] = []
        var insets: [Bool] = []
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
        var y = bounds.maxY
        var entry = cache.heights.count
        for subview in subviews.reversed() {
            if subview[DashboardLogFigureKey.self] {
                subview.place(
                    at: CGPoint(x: bounds.minX + CGFloat(figure.figureOffset), y: bounds.maxY - CGFloat(figure.height)), anchor: .topLeading,
                    proposal: ProposedViewSize(width: CGFloat(figure.figureWidth), height: CGFloat(figure.height))
                )
                continue
            }
            entry -= 1
            let height = cache.heights[entry]
            y -= height
            let inset = cache.insets[entry] ? CGFloat(figure.width) + gap : 0
            subview.place(
                at: CGPoint(x: bounds.minX + inset, y: y), anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width - inset, height: height)
            )
            y -= spacing
        }
    }

    private func resolve(width: CGFloat, subviews: Subviews, cache: inout Cache) {
        if cache.width == width, cache.count == subviews.count {
            return
        }
        let entries = subviews.filter { !$0[DashboardLogFigureKey.self] }
        var measured: [Int: [Bool: CGFloat]] = [:]
        func height(_ index: Int, inset: Bool) -> CGFloat {
            if let known = measured[index]?[inset] {
                return known
            }
            let room = inset ? width - CGFloat(figure.width) - gap : width
            let value = entries[index].sizeThatFits(ProposedViewSize(width: room, height: nil)).height
            measured[index, default: [:]][inset] = value
            return value
        }
        let insets = DashboardLogFloat.insets(count: entries.count, figureHeight: figure.height, spacing: Double(spacing)) { index, inset in
            Double(height(index, inset: inset))
        }
        let heights = entries.indices.map { height($0, inset: insets[$0]) }
        cache.width = width
        cache.count = subviews.count
        cache.insets = insets
        cache.heights = heights
        cache.total = heights.reduce(0, +) + spacing * CGFloat(max(heights.count - 1, 0))
    }
}

extension View {
    /// Marks the Log layout's figure: the one child that is not an entry.
    func logFigure() -> some View {
        layoutValue(key: DashboardLogFigureKey.self, value: true)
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
                gap: DashboardLayout.logFigureGap, spacing: spacing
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

    /// The gap between entries: the chat's, a worker's lines' or a message's paragraphs'.
    private var spacing: CGFloat {
        switch content {
        case .chat: DashboardLayout.chatEntrySpacing
        case .workerLines: WorkerChatLineStyle.dashboard.itemGap
        case .message: DashboardLayout.paneSpacing
        case .skeleton, .empty: 0
        }
    }

    @ViewBuilder
    private func entries(room: CGFloat) -> some View {
        switch content {
        case .chat(let items, let portrait):
            let count = showsAll ? items.count : DashboardChatFill.firstStepCount(of: items, room: Double(room))
            ForEach(items.suffix(count)) { item in
                DashboardChatEntryView(item: item, portrait: portrait)
                    .equatable()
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
            }
        case .message(let message):
            ForEach(Array(message.paragraphs.enumerated()), id: \.offset) { _, paragraph in
                Text(paragraph)
                    .font((message.isFinal ? AppFonts.dashboardChat : AppFonts.dashboardMessage).swiftUI)
                    .foregroundStyle((message.isFinal ? AppPalette.muted : AppPalette.dim).swiftUI)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .skeleton(let isChat):
            DashboardLogSkeleton(isChat: isChat, barLimit: figure.map { DashboardLayout.paneContentWidth - CGFloat($0.slot.width) - DashboardLayout.logFigureGap })
        case .empty:
            EmptyView()
        }
    }
}
