import Foundation
import QuestmasterCore

struct DashboardChatTests {
    static func run() {
        chatKeepsTheNewestEntriesThatFitAndTheNewestWhole()
        chatTimesAreInTheCalendarsZoneOldestFirst()
        paneShowsTheConversationElseTheLatestMessage()
        storeReadsTheConversationAndFallsBackOnAnOldDaemon()
    }

    private static let tokyo: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()
    private static let t0 = ISO8601DateFormatter().date(from: "2026-12-08T01:00:00Z")! // 10:00 in Tokyo

    private static func entry(_ role: ConversationRole, _ text: String, _ minutes: Int = 0) -> ConversationEntry {
        ConversationEntry(role: role, text: text, at: t0.addingTimeInterval(Double(minutes) * 60))
    }

    private static func chatEntries(_ chat: DashboardPaneChat?) -> [String] {
        chat?.items.map(\.text) ?? []
    }

    private static func chatKeepsTheNewestEntriesThatFitAndTheNewestWhole() {
        expect(DashboardChat.make(entries: [], calendar: tokyo) == nil, "no entries is no chat")
        let short = (0..<30).map { entry($0 % 2 == 0 ? .user : .agent, "m\($0)", $0) }
        let kept = chatEntries(DashboardChat.make(entries: short, calendar: tokyo))
        let perEntry = 1 + DashboardChat.entryGapLines
        expect(kept.count == DashboardChat.lineBudget / perEntry, "short entries fill the budget, got \(kept.count)")
        expect(kept.last == "m29" && kept.first == "m\(30 - kept.count)", "the newest entries stay, oldest first, got \(kept.first ?? "") ... \(kept.last ?? "")")

        let long = String(repeating: "word ", count: 2000)
        let one = chatEntries(DashboardChat.make(entries: [entry(.user, "a"), entry(.agent, long)], calendar: tokyo))
        expect(one == [long], "a newest entry over the budget is kept whole and alone, got \(one.count) entries")

        let blank = "one\n\n\ntwo"
        expect(DashboardChat.lines(of: entry(.agent, blank)) == 4, "every source line counts, a blank one as a line")
        let wide = String(repeating: "x", count: DashboardChat.agentColumns + 1)
        expect(DashboardChat.lines(of: entry(.agent, wide)) == 2, "a line wraps past the columns")
        expect(DashboardChat.lines(of: entry(.user, wide)) == 2 && DashboardChat.lines(of: entry(.user, String(repeating: "x", count: DashboardChat.userColumns))) == 1, "the user's bubble is narrower")
    }

    private static func chatTimesAreInTheCalendarsZoneOldestFirst() {
        let chat = DashboardChat.make(entries: [entry(.user, "hi", 0), entry(.agent, "hello", 5)], calendar: tokyo)
        expect(chat?.items.map(\.time) == ["10:00", "10:05"], "times are the entries' own in the calendar's zone, got \(String(describing: chat?.items.map(\.time)))")
        expect(chat?.items.map(\.role) == [.user, .agent], "the order is oldest first")
        expect(Set(chat?.items.map(\.id) ?? []).count == 2, "every item has its own id")
    }

    private static func masterRow(_ id: String, conversationAt: Date? = nil, message: TrackerMessage? = nil) -> TrackerSession {
        TrackerSession(id: id, title: "Master", repoName: "Repo", role: "master", lastMessage: message, conversationAt: conversationAt)
    }

    private static func page(_ sessions: [TrackerSession]) -> DashboardPage {
        DashboardModel.build(repos: [TrackerRepo(id: "r", name: "Repo", sessions: sessions)], pullRequests: [], workerLines: [:], calendar: tokyo)
    }

    private static func paneShowsTheConversationElseTheLatestMessage() {
        let master = masterRow("m", message: TrackerMessage(text: "preview", at: t0))
        guard let entry = page([master]).entries.first else {
            expect(false, "the page lists the master")
            return
        }
        let withChat = DashboardPane.make(entry: entry, workerLines: [], conversation: [Self.entry(.user, "hi"), Self.entry(.agent, "hello")], calendar: tokyo)
        if case .conversation(let chat) = withChat.body {
            expect(chat.items.count == 2, "a master with a conversation shows it")
        } else {
            expect(false, "the body is the conversation, got \(withChat.body)")
        }
        let without = DashboardPane.make(entry: entry, workerLines: [], calendar: tokyo)
        if case .message(let message?) = without.body {
            expect(message.paragraphs == ["preview"], "with no conversation the latest message shows, got \(message.paragraphs)")
        } else {
            expect(false, "the body falls back to the latest message, got \(without.body)")
        }
    }

    private static func storeReadsTheConversationAndFallsBackOnAnOldDaemon() {
        let store = DashboardStore(calendar: tokyo)
        var conversations: [ConversationRequest] = []
        var messages: [LastMessageRequest] = []
        store.onConversationRequest = { conversations.append($0) }
        store.onMessageRequest = { messages.append($0) }
        let master = masterRow("m", conversationAt: t0, message: TrackerMessage(text: "preview", at: t0))
        let repos = [TrackerRepo(id: "r", name: "Repo", sessions: [master])]
        _ = store.sync(repos: repos, isVisible: true)
        expect(conversations.map(\.sessionID) == ["m"], "opening the page reads the selected master's conversation, got \(conversations.map(\.sessionID))")
        expect(messages.isEmpty, "the latest message is not read while the conversation can be")
        func shown() -> String {
            switch store.pane?.body {
            case .conversation(let chat)?: return "chat:" + chat.items.map(\.text).joined(separator: "|")
            case .message(let message?)?: return "message:" + message.paragraphs.joined(separator: "|")
            default: return "none"
            }
        }
        expect(shown() == "message:preview", "until it comes back the pane shows the row's preview, got \(shown())")
        _ = store.sync(repos: repos, isVisible: true)
        expect(conversations.count == 1, "a pending read is not asked twice")
        let payload = ConversationPayload(sessionID: "m", entries: [entry(.user, "hi"), entry(.agent, "hello")])
        store.receive(payload, for: conversations[0])
        expect(shown() == "chat:hi|hello", "then the pane shows the chat, got \(shown())")

        // A daemon that does not know the method: the latest message is read instead.
        let old = DashboardStore(calendar: tokyo)
        var oldMessages: [LastMessageRequest] = []
        var oldConversations: [ConversationRequest] = []
        old.onMessageRequest = { oldMessages.append($0) }
        old.onConversationRequest = { oldConversations.append($0) }
        _ = old.sync(repos: repos, isVisible: true)
        expect(oldConversations.count == 1 && oldMessages.isEmpty, "the conversation is tried first")
        old.fail(oldConversations[0], error: ServeClientError.unknownMethod("conversation"))
        expect(oldMessages.map(\.sessionID) == ["m"], "an unknown method falls back to reading the latest message, got \(oldMessages.map(\.sessionID))")
        old.receive(LastMessagePayload(sessionID: "m", text: "The whole.", at: ISO8601DateFormatter().string(from: t0)), for: oldMessages[0])
        if case .message(let message?)? = old.pane?.body {
            expect(message.paragraphs == ["The whole."], "the pane shows the whole latest message, got \(message.paragraphs)")
        } else {
            expect(false, "the pane keeps the latest message on an old daemon")
        }

        // A row with no conversation yet reads the latest message, as before.
        let quiet = DashboardStore(calendar: tokyo)
        var quietMessages: [LastMessageRequest] = []
        quiet.onMessageRequest = { quietMessages.append($0) }
        _ = quiet.sync(repos: [TrackerRepo(id: "r", name: "Repo", sessions: [masterRow("m", message: TrackerMessage(text: "p", at: t0))])], isVisible: true)
        expect(quietMessages.count == 1, "a master without a conversation reads its latest message")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("DashboardChatTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
