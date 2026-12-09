import SwiftUI

/// What a child of `DashboardFitColumn` is: the Log's header, one entry of the chat (oldest first), the content at the top (anything else
/// the pane's body is), or the bottom sections (Workers and Pull Requests), which stand at the column's foot.
enum DashboardFitRole {
    case chatHeader
    case chatEntry
    case other
    case bottom
}

private struct DashboardFitRoleKey: LayoutValueKey {
    static let defaultValue = DashboardFitRole.other
}

extension View {
    func fitRole(_ role: DashboardFitRole) -> some View {
        layoutValue(key: DashboardFitRoleKey.self, value: role)
    }
}

/// The pane's scrolling column: the body at the top (a master's Log with its chat, its latest message, or a worker's Log), then the bottom
/// sections (Workers and Pull Requests, either or neither). The bottom sections stand at the foot of the column, just above the message field
/// below it, so the room the pane has left lies between the body and them and goes to the Log: a chat takes the
/// height the pane has left after the bottom sections: entries are measured at the column's width and the newest ones that fit
/// `viewportHeight` stay, whole, oldest first; the older ones are not drawn (they are placed off to the side, out of the scroll view's
/// clip). The newest entry always stays, so when it alone is taller than what is left the column is taller than the viewport and scrolls,
/// as it did. The measuring runs when the width, the viewport or the children change, not per frame (`Cache`).
struct DashboardFitColumn: Layout {
    /// The scroll area's height; the column fits its chat to it.
    var viewportHeight: CGFloat

    struct Cache {
        var width: CGFloat?
        var plan = Plan()
    }

    struct Plan {
        var heights: [CGFloat] = []
        var visible: [Bool] = []
        var total: CGFloat = 0
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache()
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? DashboardLayout.paneContentWidth
        // The column is at least the scroll area's height, so the bottom sections can stand at its foot.
        return CGSize(width: width, height: max(plan(width: width, subviews: subviews, cache: &cache).total, viewportHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let plan = plan(width: bounds.width, subviews: subviews, cache: &cache)
        var y = bounds.minY
        var previous: DashboardFitRole?
        // What the column has beyond its children: it goes above the bottom sections.
        var slack = max(0, bounds.height - plan.total)
        for (index, subview) in subviews.enumerated() {
            let role = subview[DashboardFitRoleKey.self]
            let size = ProposedViewSize(width: bounds.width, height: plan.heights[index])
            guard plan.visible[index] else {
                subview.place(at: CGPoint(x: bounds.minX - 2 * bounds.width, y: bounds.minY), anchor: .topLeading, proposal: size)
                continue
            }
            if plan.heights[index] > 0 {
                if let previous {
                    y += Self.gap(from: previous, to: role)
                }
                if role == .bottom {
                    y += slack
                    slack = 0
                }
            }
            subview.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: size)
            y += plan.heights[index]
            if plan.heights[index] > 0 {
                previous = role
            }
        }
    }

    /// The gap between neighbours: the entries stand a few apart and the first under its header closer; every section a step off the next.
    private static func gap(from: DashboardFitRole, to: DashboardFitRole) -> CGFloat {
        switch (from, to) {
        case (.chatEntry, .chatEntry): DashboardLayout.chatEntrySpacing
        case (.chatHeader, .chatEntry): DashboardLayout.chatHeaderGap
        default: DashboardLayout.paneSpacing
        }
    }

    private func plan(width: CGFloat, subviews: Subviews, cache: inout Cache) -> Plan {
        if cache.width == width, cache.plan.heights.count == subviews.count {
            return cache.plan
        }
        let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        let roles = subviews.map { $0[DashboardFitRoleKey.self] }
        var visible = Array(repeating: true, count: subviews.count)
        let entries = roles.indices.filter { roles[$0] == .chatEntry }
        // The column's height with the newest `kept` entries and every other child.
        func total(keeping kept: Int) -> CGFloat {
            let shown = Set(entries.suffix(kept))
            var y: CGFloat = 0
            var previous: DashboardFitRole?
            // A child with no height (an empty section) stands in no gap.
            for index in roles.indices where (roles[index] != .chatEntry || shown.contains(index)) && heights[index] > 0 {
                if let previous {
                    y += Self.gap(from: previous, to: roles[index])
                }
                y += heights[index]
                previous = roles[index]
            }
            return y
        }
        var kept = entries.count
        // The newest entry always stays; older ones go until the rest fits.
        while kept > 1, total(keeping: kept) > viewportHeight {
            kept -= 1
        }
        for index in entries.dropLast(kept) {
            visible[index] = false
        }
        let plan = Plan(heights: heights, visible: visible, total: total(keeping: max(kept, 0)))
        cache.width = width
        cache.plan = plan
        return plan
    }
}
