import Foundation

/// One entry of the pane's chat as it is drawn: who said it, its markdown source as written, its time, and, for the user's words, what
/// became of them (`receipt`).
public struct DashboardChatItem: Equatable, Identifiable {
    public let id: String
    public let role: ConversationRole
    public let text: String
    public let time: String
    public let receipt: DashboardReceipt?
    /// The chat's one live entry, which stands while the master's turn runs (`DashboardChat.live`): the master's mid-turn message in italic and
    /// dimmer text (none when it has said nothing yet this turn, so only the line below), and under it its activity word with the dots (the
    /// animation: `DashboardThinkingDots`) in place of a time. The next message replaces it in place.
    public let isThinking: Bool
    /// The live entry's activity word, the master's pose in words (`DashboardThinkingDots.word(for:)`); empty for any other entry.
    public let word: String

    /// The id the live entry always has, so each later message replaces it in place.
    public static let thinkingID = "thinking"

    /// `time` is the live entry's line (word and dots, `DashboardThinkingDots.label(word:)`): it has no time of its own while the turn runs (the v9 design).
    public init(id: String, role: ConversationRole, text: String, time: String, receipt: DashboardReceipt? = nil, isThinking: Bool = false, word: String = "") {
        self.id = id
        self.role = role
        self.text = text
        self.time = time
        self.receipt = receipt
        self.isThinking = isThinking
        self.word = word
    }
}

/// What the chat's live entry holds while the master's turn runs: its mid-turn message (empty when it has said none this turn) and its activity word.
public struct DashboardLiveEntry: Equatable {
    public let text: String
    public let word: String

    public init(text: String, word: String) {
        self.text = text
        self.word = word
    }
}

/// A master's chat in the pane: its newest entries, oldest first (the newest is last, at the bottom).
public struct DashboardPaneChat: Equatable {
    public let items: [DashboardChatItem]

    public init(items: [DashboardChatItem]) {
        self.items = items
    }
}

/// What the pane's Log is made of: the conversation's newest `maxItems` entries, oldest first, with their times, and the sends of the
/// user's that the conversation does not hold yet (`DashboardPendingSend`) in time order among them. How many of them show is not
/// decided here: the pane anchors the Log's entries to its bottom and clips the oldest at its top (`DashboardLogArea`).
public enum DashboardChat {
    /// The entries the pane holds at most: the daemon's default read.
    public static let maxItems = 20
    /// How far before a send an entry may be and still be that send's: the hook's clock and the app's are one machine's.
    static let matchSlack: TimeInterval = 2

    /// The text the master's list row shows while its turn runs: its latest message (the daemon sends the newest of what it said and thought)
    /// when that is not a turn-end reply and the session is working (or waiting on the user mid-turn), from the current turn. A
    /// turn-end reply is a conversation entry, so it is never this; once the turn ends the session is no longer working and the message goes.
    /// `full` is the whole message the daemon sent, used for the text while it is the row's own.
    public static func thinking(of session: TrackerSession, full: TrackerMessage? = nil) -> TrackerMessage? {
        guard let latest = session.lastMessage, !latest.isFinal else {
            return nil
        }
        switch TrackerStatusClassifier.classify(session).kind {
        case .working:
            // A message from before the turn began belongs to an earlier turn that ended with no reply.
            if let turnStart = session.elapsedSince, latest.at < turnStart.addingTimeInterval(-matchSlack) {
                return nil
            }
        case .blocked, .needsInput:
            // `elapsedSince` is when the wait began here, not the turn: what led to it was said before.
            break
        case .done, .idle, .stopped, .error:
            return nil
        }
        return TrackerMessage(text: full?.text ?? latest.text, at: latest.at)
    }

    /// The live entry while the master's turn runs (decided 2026-12-16): its mid-turn message when it has said one (`thinking(of:full:)`, which
    /// also holds while it waits on the user), and otherwise nothing but the line, while the session is working. Its word follows the master's
    /// class-avatar pose, the same derivation the sprite uses (`TrackerAvatarPose.masterPose(of:catalog:)`), a master whose class has no art included.
    public static func live(
        of session: TrackerSession, full: TrackerMessage? = nil, catalog: TrackerAvatarCatalog = TrackerAvatarCatalog(animations: [:])
    ) -> DashboardLiveEntry? {
        let message = thinking(of: session, full: full)
        guard message != nil || TrackerStatusClassifier.classify(session).kind == .working else {
            return nil
        }
        let pose = TrackerAvatarPose.masterPose(of: session, catalog: catalog)
        return DashboardLiveEntry(text: message?.text ?? "", word: DashboardThinkingDots.word(for: pose))
    }

    /// A live entry with no text and nothing before it is no chat: the pane shows the message fallback instead, as it did before a turn ran.
    public static func make(
        entries: [ConversationEntry], pending: [DashboardPendingSend] = [], answers: [DashboardPromptAnswer] = [], live: DashboardLiveEntry? = nil,
        calendar: Calendar
    ) -> DashboardPaneChat? {
        let shown = unmatched(pending, entries: entries)
        guard !entries.isEmpty || !shown.isEmpty || !answers.isEmpty || live.map({ !$0.text.isEmpty }) == true else {
            return nil
        }
        var rows: [(at: Date, item: DashboardChatItem)] = entries.suffix(maxItems).enumerated().map { offset, entry in
            (entry.at, DashboardChatItem(
                id: "\(offset)-\(entry.role.rawValue)-\(Int(entry.at.timeIntervalSince1970))",
                role: entry.role,
                text: entry.text,
                time: DashboardModel.timeLabel(entry.at, calendar: calendar),
                receipt: entry.receipt
            ))
        }
        rows += shown.map { send in
            (send.at, DashboardChatItem(
                id: "pending-\(send.id)", role: .user, text: send.text, time: DashboardModel.timeLabel(send.at, calendar: calendar), receipt: send.receipt
            ))
        }
        rows += answers.map { answer in
            (answer.at, DashboardChatItem(id: "answer-\(answer.id)", role: .user, text: answer.text, time: DashboardModel.timeLabel(answer.at, calendar: calendar)))
        }
        // Stable: entries and sends at one instant keep their order.
        var items = rows.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element.item)
        // The live entry is always last, under whatever the user sent, one entry the next message replaces.
        if let live {
            items.append(DashboardChatItem(
                id: DashboardChatItem.thinkingID, role: .agent, text: live.text,
                time: DashboardThinkingDots.label(word: live.word), isThinking: true, word: live.word
            ))
        }
        return DashboardPaneChat(items: Array(items.suffix(maxItems)))
    }

    /// The sends the conversation does not hold: a delivered send (sending, or sent) whose words the conversation holds as a user entry
    /// from the time of the send on is that entry now, one entry for one send, oldest first. A refused send was never recorded and stays.
    public static func unmatched(_ pending: [DashboardPendingSend], entries: [ConversationEntry]) -> [DashboardPendingSend] {
        var free = entries.filter { $0.role == .user }.map { (key: matchKey($0.text), at: $0.at) }
        return pending.filter { send in
            guard send.state.isDelivered,
                  let index = free.firstIndex(where: { $0.key == matchKey(send.text) && $0.at >= send.at.addingTimeInterval(-matchSlack) }) else {
                return true
            }
            free.remove(at: index)
            return false
        }
    }

    /// The words of a message as a comparison sees them: the daemon trims a message and a harness may respace it.
    static func matchKey(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
