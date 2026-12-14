import Foundation

/// How much of a master's chat the Log builds in its first step. The Log opens pinned to the bottom, so the newest entries that fill its
/// room show first and the older ones follow on the next run-loop turn, above them (`DashboardChatLog`). The heights are not known before
/// the entries are laid out, so they are estimated from the text, low on purpose: an estimate that is too low builds one entry more than
/// the room needs, and one that is too high would leave the room empty for a turn.
public enum DashboardChatFill {
    /// Characters of a wrapped line at most, wider than the pane's 580-point text column holds at its 12-point face (about 80), so the lines are
    /// counted short.
    static let charactersPerLine = 90
    static let lineHeight = 15.0
    /// What an entry has besides its text, at least: the 20-point line under it, the 5 between them and the 25 to the next entry.
    static let entryChrome = 50.0

    public static func estimatedHeight(of item: DashboardChatItem) -> Double {
        let lines = item.text.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { total, line in
            total + max(1, (line.count + charactersPerLine - 1) / charactersPerLine)
        }
        return Double(lines) * lineHeight + entryChrome
    }

    /// How many of the newest `items` the first step builds for a Log `room` points high: enough to fill it, and one at least. Every
    /// item when they all fit the room, since a second step then has nothing to add.
    public static func firstStepCount(of items: [DashboardChatItem], room: Double) -> Int {
        var height = 0.0
        var count = 0
        for item in items.reversed() {
            count += 1
            height += estimatedHeight(of: item)
            if height >= room {
                break
            }
        }
        return count
    }
}
