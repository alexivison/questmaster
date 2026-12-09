import Foundation

/// One entry of the pane's chat as it is drawn: who said it, its markdown source as written, and its time.
public struct DashboardChatItem: Equatable, Identifiable {
    public let id: String
    public let role: ConversationRole
    public let text: String
    public let time: String

    public init(id: String, role: ConversationRole, text: String, time: String) {
        self.id = id
        self.role = role
        self.text = text
        self.time = time
    }
}

/// A master's chat in the pane: the newest entries that fit the pane's line budget, oldest first (the newest is last, at the bottom).
public struct DashboardPaneChat: Equatable {
    public let items: [DashboardChatItem]

    public init(items: [DashboardChatItem]) {
        self.items = items
    }
}

/// Picks what the pane's Log shows of a conversation. The pane scrolls as one column, so the chat does not scroll inside it: it shows
/// whole entries, newest first until the budget is spent, and the newest is always whole however long it is (it was the whole Latest
/// Message before). A line count is an estimate from the text's width in monospaced columns; it only has to keep the Log in proportion
/// to the Workers and Pull Requests under it.
public enum DashboardChat {
    /// How many text lines the chat may take. Each entry also costs `entryGapLines` for the gap and its time under it.
    public static let lineBudget = 40
    public static let entryGapLines = 2
    /// The columns of the pane's text, in the dock's monospaced font (a user's bubble is narrower: `userColumns`).
    public static let agentColumns = 50
    public static let userColumns = 46

    public static func make(entries: [ConversationEntry], calendar: Calendar) -> DashboardPaneChat? {
        guard !entries.isEmpty else {
            return nil
        }
        var chosen: [ConversationEntry] = []
        var spent = 0
        for entry in entries.reversed() {
            let cost = lines(of: entry) + entryGapLines
            if !chosen.isEmpty, spent + cost > lineBudget {
                break
            }
            chosen.append(entry)
            spent += cost
        }
        let items = chosen.reversed().enumerated().map { offset, entry in
            DashboardChatItem(
                id: "\(offset)-\(entry.role.rawValue)-\(Int(entry.at.timeIntervalSince1970))",
                role: entry.role,
                text: entry.text,
                time: DashboardModel.timeLabel(entry.at, calendar: calendar)
            )
        }
        return DashboardPaneChat(items: items)
    }

    /// The lines `entry` takes: every source line wraps at the column count, a blank line counts as one.
    public static func lines(of entry: ConversationEntry) -> Int {
        let columns = entry.role == .user ? userColumns : agentColumns
        return entry.text.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { total, line in
            total + max(1, (line.count + columns - 1) / columns)
        }
    }
}
