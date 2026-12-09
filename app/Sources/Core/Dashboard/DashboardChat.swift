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

/// A master's chat in the pane: its newest entries, oldest first (the newest is last, at the bottom).
public struct DashboardPaneChat: Equatable {
    public let items: [DashboardChatItem]

    public init(items: [DashboardChatItem]) {
        self.items = items
    }
}

/// What the pane's Log is made of: the conversation's newest `maxItems` entries, oldest first, with their times. How many of them show is not
/// decided here: the pane lays the Log out against the height it really has (`DashboardFitColumn`), whole entries only, newest first, and the
/// newest is always whole.
public enum DashboardChat {
    /// The entries the pane holds at most: the daemon's default read.
    public static let maxItems = 20

    public static func make(entries: [ConversationEntry], calendar: Calendar) -> DashboardPaneChat? {
        guard !entries.isEmpty else {
            return nil
        }
        let items = entries.suffix(maxItems).enumerated().map { offset, entry in
            DashboardChatItem(
                id: "\(offset)-\(entry.role.rawValue)-\(Int(entry.at.timeIntervalSince1970))",
                role: entry.role,
                text: entry.text,
                time: DashboardModel.timeLabel(entry.at, calendar: calendar)
            )
        }
        return DashboardPaneChat(items: items)
    }
}
