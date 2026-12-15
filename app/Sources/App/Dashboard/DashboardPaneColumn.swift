import QuestmasterCore
import SwiftUI

/// What a child of `DashboardPaneColumn` is: a section at its natural height (Pull Requests, Artifacts), the Log's
/// header, or the Log's body, which takes the room the pane has left.
enum DashboardColumnRole {
    case section
    case logHeader
    case logBody
}

private struct DashboardColumnRoleKey: LayoutValueKey {
    static let defaultValue = DashboardColumnRole.section
}

extension View {
    func columnRole(_ role: DashboardColumnRole) -> some View {
        layoutValue(key: DashboardColumnRoleKey.self, value: role)
    }
}

/// The pane's scrolling column (the v8 design): the sections at the top at their natural height (Workers and Pull Requests, a worker's Pull
/// Requests), then the Log, whose body fills the rest of the scroll area down to the message field (`DashboardLogArea`). When the sections
/// leave the Log less than `DashboardLayout.logMinHeight` the column is taller than the scroll area and scrolls, as the pane always has.
/// The measuring is cached by width, so it runs on a resize or a change of children, not per frame.
struct DashboardPaneColumn: Layout {
    /// The scroll area's height; the Log takes what the sections leave of it.
    var viewportHeight: CGFloat

    struct Cache {
        var width: CGFloat?
        var heights: [CGFloat] = []
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache()
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? DashboardLayout.paneContentWidth
        return CGSize(width: width, height: heights(width: width, subviews: subviews, cache: &cache).reduce(0, +) + gaps(subviews: subviews, heights: cache.heights))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let heights = heights(width: bounds.width, subviews: subviews, cache: &cache)
        var y = bounds.minY
        var previous: DashboardColumnRole?
        for (index, subview) in subviews.enumerated() {
            let role = subview[DashboardColumnRoleKey.self]
            // A child with no height (an empty section) stands in no gap.
            if heights[index] > 0 {
                if let previous {
                    y += Self.gap(from: previous, to: role)
                }
                previous = role
            }
            subview.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: heights[index]))
            y += heights[index]
        }
    }

    /// The gap between neighbours: a section a step off the next, the Log's body a little under its header.
    private static func gap(from: DashboardColumnRole, to: DashboardColumnRole) -> CGFloat {
        switch (from, to) {
        case (.logHeader, .logBody): DashboardLayout.logHeaderGap
        default: DashboardLayout.paneSpacing
        }
    }

    private func gaps(subviews: Subviews, heights: [CGFloat]) -> CGFloat {
        var total: CGFloat = 0
        var previous: DashboardColumnRole?
        for (index, subview) in subviews.enumerated() where heights[index] > 0 {
            let role = subview[DashboardColumnRoleKey.self]
            if let previous {
                total += Self.gap(from: previous, to: role)
            }
            previous = role
        }
        return total
    }

    private func heights(width: CGFloat, subviews: Subviews, cache: inout Cache) -> [CGFloat] {
        if cache.width == width, cache.heights.count == subviews.count {
            return cache.heights
        }
        var heights = subviews.map { subview -> CGFloat in
            subview[DashboardColumnRoleKey.self] == .logBody ? 0 : subview.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        }
        if let body = subviews.indices.first(where: { subviews[$0][DashboardColumnRoleKey.self] == .logBody }) {
            heights[body] = max(viewportHeight - heights.reduce(0, +) - gaps(subviews: subviews, heights: heights.enumerated().map { $0.offset == body ? 1 : $0.element }), DashboardLayout.logMinHeight)
        }
        cache.width = width
        cache.heights = heights
        return heights
    }
}

/// The Log's body: a scroll view of its entries that opens at the bottom, with the newest just above the message field and the room above
/// them empty while they are few. It stays pinned to the bottom as entries arrive or the live one grows, until the user scrolls up; it then
/// holds that place, and scrolling back down pins again (`WorkerChatBottomFollower`, the Worker Log's). The top edge fades over
/// `DashboardLayout.logFadeHeight` while entries lie above it, the bottom over the list fade while some lie below. The entries are plain stacks, never
/// lazy, so their wrapped heights are exact; the scroll view has the height the column gave it, and the pane's own scroll (the column, when its
/// sections leave the Log less than `logMinHeight`) is the one outside it. It scrolls by pointer and trackpad only: the pane's keys
/// (`DashboardPaneScroller`) move the column.
struct DashboardLogArea<Content: View>: View {
    /// The Log's own update counters for the follower (`WorkerChatBottomFollower`): a change of `revision` with a new `trimCount` says the
    /// content grew or shrank above the bottom, which the follower pins to without a glide. A Log that never changes that way passes none.
    var revision = 0
    var trimCount = 0
    /// The scroll the Log's keys ask for (Ctrl-F/B, Ctrl-D/U while the pane's cursor is on the Log).
    var scroll: DashboardPaneScroll?
    /// The entries, given the Log's room (its viewport's height) so a Log that fills in steps can size the first.
    @ViewBuilder let content: (CGFloat) -> Content

    init(revision: Int = 0, trimCount: Int = 0, scroll: DashboardPaneScroll? = nil, @ViewBuilder content: @escaping (CGFloat) -> Content) {
        self.revision = revision
        self.trimCount = trimCount
        self.scroll = scroll
        self.content = content
    }

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = { _ in content() }
    }

    var body: some View {
        GeometryReader { viewport in
            ListScrollView(fadesTopWhileScrolled: true, scrolledTopFadeHeight: DashboardLayout.logFadeHeight) {
                content(viewport.size.height)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(WorkerChatBottomFollower(revision: revision, trimCount: trimCount))
                    .background(DashboardPaneScroller(request: scroll))
                    .frame(minHeight: viewport.size.height, alignment: .bottom)
            }
        }
    }
}
