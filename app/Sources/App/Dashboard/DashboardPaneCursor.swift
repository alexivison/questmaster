import QuestmasterCore
import SwiftUI

/// Where each stop of the detail pane's cursor stands in the pane's scrolling column (`DashboardPaneStop`), read by the pane's scroller to bring the
/// cursor's stop into view. A plain object the views write into as they lay out; nothing observes it, so a change of frames runs no body.
final class DashboardPaneStopFrames {
    var frames: [DashboardPaneStop: CGRect] = [:]
}

private struct DashboardPaneStopFramesKey: PreferenceKey {
    static let defaultValue: [DashboardPaneStop: CGRect] = [:]

    static func reduce(value: inout [DashboardPaneStop: CGRect], nextValue: () -> [DashboardPaneStop: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

enum DashboardPaneSpace {
    /// The pane's scrolling column's own coordinates, which the stops' frames are read in (the scroll view's document).
    static let column = "dashboardPaneColumn"
}

extension View {
    /// This view is `stop` of the pane's cursor: it reports its frame in the column's coordinates.
    func paneStop(_ stop: DashboardPaneStop) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: DashboardPaneStopFramesKey.self, value: [stop: proxy.frame(in: .named(DashboardPaneSpace.column))])
            }
        }
    }

    /// The pane's scrolling column: names the coordinate space the stops report in and keeps their frames in `store`.
    func paneStopSpace(_ store: DashboardPaneStopFrames) -> some View {
        coordinateSpace(name: DashboardPaneSpace.column)
            .onPreferenceChange(DashboardPaneStopFramesKey.self) { store.frames = $0 }
    }

    /// The pane's cursor outline on a stop that has no row look of its own (the Log): the list's cursor outline, over the view's frame.
    func paneCursorOutline(_ isCursor: Bool, cornerRadius: CGFloat = WatcherMetrics.cornerRadius) -> some View {
        overlay {
            if let outline = DashboardLook.paneItem(isCursor: isCursor, areaFocused: true).outline {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(outline.color.swiftUI, lineWidth: Token.Size.divider)
                    .allowsHitTesting(false)
            }
        }
    }
}
