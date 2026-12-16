import Foundation
import Observation
import QuestmasterCore

struct DashboardChatTests {
    static func run() {
        chatKeepsTheNewestEntriesOldestFirst()
        chatTimesAreInTheCalendarsZoneOldestFirst()
        paneShowsTheConversationElseTheLatestMessage()
        storeReadsTheConversationAndFallsBackOnAnOldDaemon()
        entriesCarryTheirReceipt()
        sendsAreBubblesUntilTheConversationHoldsThem()
        composeTracksASendThroughItsStates()
        composeTellsItsObserversWhenASendClearsOrRestoresTheDraft()
        composeDisablesTheFieldWhileItsSendIsInFlight()
        storeKeepsTheBubbleAndDropsItWhenTheConversationHoldsIt()
        thinkingIsTheMidTurnMessageWhileTheTurnRuns()
        thinkingEntryIsLastAndReplacedInPlace()
        liveEntryStandsWhileTheTurnRunsAndNamesThePose()
        rowSnippetKnowsATurnEndReplyFromAMidTurnMessage()
        bubblesStandInByTheAvatarsRadiusAndGrowToTheContent()
    }

    /// Decided 2026-12-16: a bubble's outer edge is level with the centre of the avatar under it, 10 in from its own side, and a bubble grows no
    /// wider than the content less that margin.
    private static func bubblesStandInByTheAvatarsRadiusAndGrowToTheContent() {
        let width = 640.0
        expect(DashboardChatGeometry.bubbleMargin == 10, "the margin is 10, the avatar's radius of a 20 disc")
        for isUser in [false, true] {
            expect(
                DashboardChatGeometry.bubbleOuterEdge(isUser: isUser, contentWidth: width) == DashboardChatGeometry.avatarCentre(isUser: isUser, contentWidth: width),
                "a \(isUser ? "user" : "agent") bubble's outer edge is the avatar's centre"
            )
        }
        expect(DashboardChatGeometry.avatarCentre(isUser: true, contentWidth: width) == 630, "the user's avatar centre is 10 from the right")
        expect(DashboardChatGeometry.avatarCentre(isUser: false, contentWidth: width) == 10, "the agent's avatar centre is 10 from the left")
        expect(DashboardChatGeometry.bubbleMaxWidth(contentWidth: width) == 630, "a bubble grows to the content less its margin")
        expect(DashboardChatGeometry.bubbleMaxWidth(contentWidth: 5) == 0, "never negative")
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

    private static func chatKeepsTheNewestEntriesOldestFirst() {
        expect(DashboardChat.make(entries: [], calendar: tokyo) == nil, "no entries is no chat")
        let many = (0..<30).map { entry($0 % 2 == 0 ? .user : .agent, "m\($0)", $0) }
        let kept = chatEntries(DashboardChat.make(entries: many, calendar: tokyo))
        expect(kept.count == DashboardChat.maxItems, "the pane holds at most \(DashboardChat.maxItems) entries, got \(kept.count)")
        expect(kept.last == "m29" && kept.first == "m\(30 - kept.count)", "the newest entries stay, oldest first, got \(kept.first ?? "") ... \(kept.last ?? "")")
        let long = String(repeating: "word ", count: 2000)
        expect(chatEntries(DashboardChat.make(entries: [entry(.user, "a"), entry(.agent, long)], calendar: tokyo)) == ["a", long], "an entry is never cut")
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

    // MARK: - Receipts

    private static func userEntry(_ text: String, _ seconds: Double, queued: Bool = false, takenAfter: Double? = nil) -> ConversationEntry {
        let at = t0.addingTimeInterval(seconds)
        return ConversationEntry(role: .user, text: text, at: at, queued: queued, takenAt: takenAfter.map { at.addingTimeInterval($0) })
    }

    private static func entriesCarryTheirReceipt() {
        expect(userEntry("a", 0, takenAfter: 0).receipt == .taken, "an idle message is taken")
        expect(userEntry("a", 0, queued: true).receipt == .queued, "a queued message waits")
        expect(userEntry("a", 0, queued: true, takenAfter: 4).receipt == .taken, "a queued message the agent took is taken")
        expect(userEntry("a", 0).receipt == nil, "an entry with no receipt claims nothing")
        expect(entry(.agent, "a").receipt == nil, "an agent entry has no receipt")
        let chat = DashboardChat.make(entries: [userEntry("a", 0, takenAfter: 0), userEntry("b", 60, queued: true), entry(.agent, "c", 2)], calendar: tokyo)
        expect(chat?.items.map(\.receipt) == [.taken, .queued, nil], "the chat items carry the entries' receipts, got \(String(describing: chat?.items.map(\.receipt)))")
        expect(DashboardReceipt.held("dialog open").text == "held: dialog open" && DashboardReceipt.failed("no daemon").text == "not sent: no daemon", "a refusal's mark says why")
        expect(DashboardReceipt.held("x").statusKind == .blocked && DashboardReceipt.failed("x").statusKind == .blocked, "a refusal takes the Blocked colour")
        expect([.sending, .sent, .queued, .taken].allSatisfy { ($0 as DashboardReceipt).statusKind == nil }, "the receipts of a delivered message are plain")
        expect([DashboardReceipt.sending, .queued, .held("x"), .failed("x")].allSatisfy(\.dimsText), "an unsent or queued message's text is dimmer")
        expect([DashboardReceipt.sent, .taken].allSatisfy { !$0.dimsText }, "a sent or taken message's text is full")
        expect(DashboardReceipt.taken.showsMark == false, "a taken message shows its time and avatar only, no word")
        expect([DashboardReceipt.sending, .sent, .queued, .held("x"), .failed("x")].allSatisfy(\.showsMark), "every other state says its word")
    }

    private static func sendsAreBubblesUntilTheConversationHoldsThem() {
        let sent = DashboardPendingSend(id: 1, text: "ship it", at: t0.addingTimeInterval(30), state: .sent)
        let sending = DashboardPendingSend(id: 2, text: "and tag it", at: t0.addingTimeInterval(40), state: .sending)
        let held = DashboardPendingSend(id: 3, text: "retry", at: t0.addingTimeInterval(50), state: .held("a dialog is open"))
        // Bubbles come after the entries they follow, in time order, with their own state as the receipt.
        let chat = DashboardChat.make(entries: [entry(.user, "first", 0)], pending: [sent, sending, held], calendar: tokyo)
        expect(chatEntries(chat) == ["first", "ship it", "and tag it", "retry"], "pending sends follow the conversation in time order, got \(chatEntries(chat))")
        expect(chat?.items.map(\.receipt) == [nil, .sent, .sending, .held("a dialog is open")], "a bubble's receipt is its send's state")
        expect(DashboardChat.make(entries: [], pending: [sending], calendar: tokyo)?.items.count == 1, "a master's first send is a chat of one bubble")

        // The conversation holding the words (with spacing the daemon changed) makes the entry the bubble: one entry for one send.
        let recorded = userEntry("ship  it\n", 31, queued: true)
        expect(chatEntries(DashboardChat.make(entries: [recorded], pending: [sent, sending], calendar: tokyo)) == ["ship  it\n", "and tag it"], "a recorded send is its entry now")
        expect(DashboardChat.unmatched([sent, sent], entries: [recorded]).count == 1, "one entry answers one send")
        // An entry from before the send is not the send's; a refused send is never matched.
        expect(DashboardChat.unmatched([sent], entries: [userEntry("ship it", -60)]).count == 1, "an older message with the same words is not the send")
        expect(DashboardChat.unmatched([held], entries: [userEntry("retry", 55)]).count == 1, "a refused send stays")
    }

    private static func composeTracksASendThroughItsStates() {
        var clock = t0
        let compose = DashboardCompose(now: { clock })
        compose.setDraft("deploy it", for: "m")
        expect(compose.begin(sessionID: "m", showsBubble: true) != nil, "a draft sends")
        expect(compose.pending(for: "m").map(\.receipt) == [.sending], "the bubble starts as sending")
        expect(compose.pending(for: "m").first?.at == t0 && compose.pending(for: "m").first?.text == "deploy it", "the bubble keeps the words and the time of the send")
        clock = t0.addingTimeInterval(1)
        expect(compose.draft(for: "m").isEmpty, "the field clears at once, before any reply")
        compose.finish(sessionID: "m", result: .success(SessionSendPayload(sessionID: "m", delivery: "submitted")))
        expect(compose.pending(for: "m").map(\.receipt) == [.sent], "a delivered send is sent")
        expect(compose.draft(for: "m").isEmpty, "and a delivered send leaves it empty")

        // Held: the bubble shows the reason, the draft comes back, and editing the draft takes the bubble away.
        compose.setDraft("again", for: "m")
        _ = compose.begin(sessionID: "m", showsBubble: true)
        compose.finish(sessionID: "m", result: .success(SessionSendPayload(sessionID: "m", delivery: "", reason: "text in the prompt")))
        expect(compose.pending(for: "m").map(\.receipt) == [.sent, .held("text in the prompt")], "a held send shows its reason, got \(compose.pending(for: "m").map(\.receipt))")
        expect(compose.draft(for: "m") == "again", "a held send puts its text back")
        compose.setDraft("again!", for: "m")
        expect(compose.pending(for: "m").map(\.receipt) == [.sent], "editing the text drops the refused bubble")
        _ = compose.begin(sessionID: "m", showsBubble: true)
        compose.finish(sessionID: "m", result: .failure(ServeClientError.connect("no daemon client")))
        expect(compose.pending(for: "m").last?.receipt.isRefused == true, "a failed send is a refused bubble")
        _ = compose.begin(sessionID: "m", showsBubble: true)
        expect(compose.pending(for: "m").map(\.receipt) == [.sent, .sending], "sending again replaces the refused bubble")
        compose.finish(sessionID: "m", result: .success(SessionSendPayload(sessionID: "m", delivery: "accepted")))

        // A session with no chat (a worker) gets no bubble, and a session that leaves the page loses its bubbles.
        compose.setDraft("hello worker", for: "w")
        _ = compose.begin(sessionID: "w")
        expect(compose.pending(for: "w").isEmpty, "a session without a chat has no bubble")
        compose.keep(["w"])
        expect(compose.pending(for: "m").isEmpty, "a session that left loses its bubbles")

        // The list is bounded, and opening the page drops delivered sends the conversation never held, never one in flight.
        for index in 0..<(DashboardCompose.maxPending + 3) {
            compose.setDraft("m\(index)", for: "b")
            _ = compose.begin(sessionID: "b", showsBubble: true)
            compose.finish(sessionID: "b", result: .success(SessionSendPayload(sessionID: "b", delivery: "accepted")))
        }
        expect(compose.pending(for: "b").count == DashboardCompose.maxPending, "a chat keeps at most \(DashboardCompose.maxPending) bubbles")
        compose.setDraft("in flight", for: "b")
        _ = compose.begin(sessionID: "b", showsBubble: true)
        compose.resetPending()
        expect(compose.pending(for: "b").map(\.receipt) == [.sending], "opening the page keeps the send in flight and drops the rest")
    }

    /// The field's view reads `draft(for:)` and is rebuilt only when the store tells it, so the clearing at `begin` and a refused send's
    /// restoring must be observed.
    private static func composeTellsItsObserversWhenASendClearsOrRestoresTheDraft() {
        for delivery in ["accepted", "submitted"] {
            let compose = DashboardCompose()
            compose.setDraft("deploy it", for: "m")
            compose.setDraft("other", for: "n")
            let told = ObservationCount()
            withObservationTracking({ _ = compose.draft(for: "m") }, onChange: { told.value += 1 })
            _ = compose.begin(sessionID: "m")
            expect(compose.draft(for: "m").isEmpty && told.value == 1, "\(delivery): the field's reader is told at begin that the draft cleared, told \(told.value)")
            compose.finish(sessionID: "m", result: .success(SessionSendPayload(sessionID: "m", delivery: delivery)))
            expect(compose.draft(for: "m").isEmpty, "\(delivery): a sent message leaves the field empty")
            expect(compose.draft(for: "n") == "other", "\(delivery): another session's draft stays")
        }
        for refusal in ["held", "failed"] {
            let compose = DashboardCompose()
            compose.setDraft("keep me", for: "m")
            _ = compose.begin(sessionID: "m")
            let told = ObservationCount()
            withObservationTracking({ _ = compose.draft(for: "m") }, onChange: { told.value += 1 })
            if refusal == "held" {
                compose.finish(sessionID: "m", result: .success(SessionSendPayload(sessionID: "m", delivery: "", reason: "dialog open")))
            } else {
                compose.finish(sessionID: "m", result: .failure(ServeClientError.connect("no daemon client")))
            }
            expect(compose.draft(for: "m") == "keep me" && told.value == 1, "\(refusal): the text comes back for an edit and a resend, and the reader is told, told \(told.value)")
            expect(compose.begin(sessionID: "m") != nil, "\(refusal): the restored text sends again")
        }
        // A refused send never overwrites text typed (or set) while it was out; a sent one leaves that text alone too.
        for delivery in ["", "accepted"] {
            let compose = DashboardCompose()
            compose.setDraft("first", for: "m")
            _ = compose.begin(sessionID: "m")
            compose.setDraft("second", for: "m")
            compose.finish(sessionID: "m", result: .success(SessionSendPayload(sessionID: "m", delivery: delivery, reason: delivery.isEmpty ? "dialog open" : nil)))
            expect(compose.draft(for: "m") == "second", "a draft written while the send was out is never overwritten (delivery \"\(delivery)\")")
        }
        // A session that left the page has nothing to restore into.
        let gone = DashboardCompose()
        gone.setDraft("bye", for: "m")
        _ = gone.begin(sessionID: "m")
        gone.keep([])
        gone.finish(sessionID: "m", result: .failure(ServeClientError.connect("no daemon client")))
        expect(gone.draft(for: "m").isEmpty, "a refused send of a session that left restores nothing")
    }

    /// The field takes no input while its own session's send waits for the daemon, and takes it again on any reply, a failure included.
    private static func composeDisablesTheFieldWhileItsSendIsInFlight() {
        let compose = DashboardCompose()
        compose.setDraft("deploy it", for: "m")
        compose.setDraft("other", for: "n")
        expect(!compose.isInputDisabled(for: "m"), "a field at rest takes input")
        _ = compose.begin(sessionID: "m")
        expect(compose.isInputDisabled(for: "m"), "Return pressed, no reply yet: the field is disabled")
        expect(!compose.isInputDisabled(for: "n"), "another session's field is not affected")
        expect(compose.begin(sessionID: "m") == nil, "Return in a disabled field sends nothing")
        expect(compose.draft(for: "m").isEmpty, "the field is empty while it is disabled: the text waits in the send")
        let told = ObservationCount()
        withObservationTracking({ _ = compose.isInputDisabled(for: "m") }, onChange: { told.value += 1 })
        compose.finish(sessionID: "m", result: .success(SessionSendPayload(sessionID: "m", delivery: "", reason: "dialog open")))
        expect(told.value == 1, "the view reading the disabled state is told when the reply lands, told \(told.value)")
        expect(!compose.isInputDisabled(for: "m") && compose.draft(for: "m") == "deploy it", "a held send enables the field and puts the text back")
        _ = compose.begin(sessionID: "m")
        compose.finish(sessionID: "m", result: .failure(ServeClientError.connect("no daemon client")))
        expect(!compose.isInputDisabled(for: "m") && compose.draft(for: "m") == "deploy it", "a failed send, a read that timed out among them, enables the field and puts the text back")
        _ = compose.begin(sessionID: "m")
        compose.finish(sessionID: "m", result: .success(SessionSendPayload(sessionID: "m", delivery: "accepted")))
        expect(!compose.isInputDisabled(for: "m") && compose.draft(for: "m").isEmpty, "a sent message enables the field, cleared")
        _ = compose.begin(sessionID: "n")
        compose.keep(["m"])
        expect(!compose.isInputDisabled(for: "n"), "a session that left the page has no disabled field")
    }

    private static func storeKeepsTheBubbleAndDropsItWhenTheConversationHoldsIt() {
        let master = masterRow("m", conversationAt: t0)
        let store = DashboardStore(calendar: tokyo)
        var conversations: [ConversationRequest] = []
        store.onConversationRequest = { conversations.append($0) }
        _ = store.sync(repos: [TrackerRepo(id: "r", name: "Repo", sessions: [master])], isVisible: true)
        var sent: [(String, ServeMutationRequest)] = []
        store.onSendRequest = { sent.append(($0, $1)) }
        store.compose.setDraft("run it", for: "m")
        store.send()
        expect(sent.count == 1, "the store sends the draft")
        func bodyTexts() -> [String] {
            guard case .conversation(let chat)? = store.pane?.body else {
                return []
            }
            return chat.items.map(\.text)
        }
        expect(bodyTexts() == ["run it"] && store.pane?.showsChat == true, "a master's send is a bubble in a chat at once, got \(bodyTexts())")
        store.compose.finish(sessionID: "m", result: .success(SessionSendPayload(sessionID: "m", delivery: "accepted")))
        // The conversation arrives with the entry: the bubble is its entry, once.
        let at = Date()
        let payload = ConversationPayload(sessionID: "m", entries: [ConversationEntry(role: .user, text: "run it", at: at.addingTimeInterval(1), queued: true)])
        guard let request = conversations.last else {
            expect(false, "the master's conversation should have been asked for")
            return
        }
        store.receive(payload, for: request)
        expect(bodyTexts() == ["run it"] && store.compose.pending(for: "m").isEmpty, "the recorded entry replaces the bubble, got \(bodyTexts())")
        if case .conversation(let chat)? = store.pane?.body {
            expect(chat.items.first?.receipt == .queued, "the entry's receipt shows")
        }
    }

    private static func running(_ state: String = "working", message: TrackerMessage?, since: Date? = nil) -> TrackerSession {
        TrackerSession(id: "m", title: "Master", repoName: "Repo", agent: "claude", role: "master", state: state, elapsedSince: since, lastMessage: message)
    }

    private static func thinkingIsTheMidTurnMessageWhileTheTurnRuns() {
        let mid = TrackerMessage(text: "Checking the links.", at: t0, isFinal: false)
        let final = TrackerMessage(text: "All done.", at: t0, isFinal: true)
        expect(DashboardChat.thinking(of: running(message: mid))?.text == "Checking the links.", "a working master's mid-turn message is its thinking entry")
        expect(DashboardChat.thinking(of: running(message: final)) == nil, "a turn-end reply is a conversation entry, never the thinking one")
        expect(DashboardChat.thinking(of: running(message: nil)) == nil, "no message, no thinking entry")
        for state in ["done", "idle", "stopped", "error"] {
            expect(DashboardChat.thinking(of: running(state, message: mid)) == nil, "no thinking entry once the turn is \(state)")
        }
        expect(DashboardChat.thinking(of: running("blocked", message: mid)) != nil, "a master waiting on the user mid-turn keeps its thinking entry")
        expect(DashboardChat.thinking(of: running(message: mid, since: t0.addingTimeInterval(60))) == nil, "a message from before the turn began is an earlier turn's")
        expect(DashboardChat.thinking(of: running(message: mid, since: t0.addingTimeInterval(-60))) != nil, "a message said in this turn shows")
        let whole = TrackerMessage(text: "Checking the links. All of them.", at: t0.addingTimeInterval(0.2))
        expect(DashboardChat.thinking(of: running(message: mid), full: whole)?.text == whole.text, "the whole message replaces the preview's text")
    }

    private static func thinkingEntryIsLastAndReplacedInPlace() {
        let entries = [entry(.user, "go", 0), entry(.agent, "first reply", 1)]
        let pending = [DashboardPendingSend(id: 0, text: "and more", at: t0.addingTimeInterval(600), state: .sending)]
        func chat(_ text: String) -> [DashboardChatItem] {
            DashboardChat.make(entries: entries, pending: pending, live: DashboardLiveEntry(text: text, word: "Scrying"), calendar: tokyo)?.items ?? []
        }
        let first = chat("one"), second = chat("two")
        expect(first.map(\.text) == ["go", "first reply", "and more", "one"], "the thinking entry is last, under the user's pending send, got \(first.map(\.text))")
        expect(first.last?.isThinking == true && first.last?.role == .agent && first.dropLast().allSatisfy { !$0.isThinking }, "only the last entry is the thinking one")
        expect(first.last?.time == "Scrying..." && first.last?.word == "Scrying", "the thinking entry's line reads its word and the dots where a time would be")
        expect(first.last?.id == second.last?.id && second.last?.text == "two", "the next message replaces the thinking entry under the same id")
        expect(Array(first.dropLast()) == Array(second.dropLast()), "the other entries are equal across a replacement, so they are not redrawn")
        expect(DashboardChat.make(entries: [], live: DashboardLiveEntry(text: "first words", word: "Pondering"), calendar: tokyo)?.items.count == 1, "a turn with only a thinking entry is a chat")
        let ended = DashboardChat.make(entries: entries + [entry(.agent, "the reply", 3)], live: nil, calendar: tokyo)?.items ?? []
        expect(ended.last?.text == "the reply" && ended.allSatisfy { !$0.isThinking }, "after the turn the reply is a normal entry and the thinking one is gone")
        guard let master = page([running(message: TrackerMessage(text: "mid", at: t0))]).entries.first else {
            expect(false, "the page lists the master")
            return
        }
        let pane = DashboardPane.make(entry: master, workerLines: [], conversation: entries, calendar: tokyo)
        if case .conversation(let chat) = pane.body {
            expect(chat.items.last?.isThinking == true, "a working master's pane ends with its thinking entry")
        } else {
            expect(false, "the pane shows the conversation")
        }
    }

    /// The user's decision of 2026-12-16: the live entry stands whenever the master's turn runs, with or without a mid-turn message, and its word
    /// is the sprite's pose in words.
    private static func liveEntryStandsWhileTheTurnRunsAndNamesThePose() {
        func master(state: String = "working", tool: String? = nil, activity: String? = nil, subagents: Int = 0, sessionClass: String? = "bard", message: Bool = false) -> TrackerSession {
            AvatarSessionFixture.session(
                sessionClass: sessionClass, state: state, tool: tool, activeSubagents: subagents, activity: activity,
                lastMessage: message ? (text: "Checking the links.", at: "2026-10-28T09:00:00Z", final: false) : nil
            )
        }
        let mid = true
        let silent = DashboardChat.live(of: master())
        expect(silent == DashboardLiveEntry(text: "", word: "Pondering"), "a working master that has said nothing has the line alone, pondering, got \(String(describing: silent))")
        expect(DashboardChat.live(of: master(message: mid)) == DashboardLiveEntry(text: "Checking the links.", word: "Pondering"), "with a message: its text and the word")
        let table: [(String?, String)] = [("Read", "Studying"), ("Edit", "Inscribing"), ("Bash", "Channelling"), ("WebFetch", "Scrying"), ("Task", "Invoking")]
        for (tool, word) in table {
            expect(DashboardChat.live(of: master(tool: tool))?.word == word, "\(tool ?? "") reads \(word), got \(String(describing: DashboardChat.live(of: master(tool: tool))?.word))")
        }
        expect(DashboardChat.live(of: master(tool: "Bash", activity: "Bash: questmaster worker spawn x"))?.word == "Summoning", "a worker spawn summons")
        expect(DashboardChat.live(of: master(subagents: 2))?.word == "Invoking", "sub-agents running is spellsong")
        expect(DashboardChat.live(of: master(tool: "Read", sessionClass: nil))?.word == "Studying", "a master with no class art still names its activity")
        // The word is the sprite's pose, from the one derivation.
        let session = master(tool: "Edit")
        expect(TrackerAvatarPose.masterPose(of: session) == .inscribing, "the shared derivation")
        expect(TrackerAvatarPose.pose(for: session, catalog: AvatarAnimationFixture.catalog()) == TrackerAvatarPose.masterPose(of: session), "the sprite shows that pose")
        // Blocked: a message keeps its entry, calling out; with none the chat shows nothing more than it does for an idle master.
        expect(DashboardChat.live(of: master(state: "blocked", message: mid))?.word == "Calling out", "a blocked master with a message calls out")
        expect(DashboardChat.live(of: master(state: "blocked")) == nil, "a blocked master with no message has no live entry")
        for state in ["done", "idle", "stopped", "error"] {
            expect(DashboardChat.live(of: master(state: state)) == nil, "no live entry once the turn is \(state)")
        }
        // The line alone with nothing else is not a chat: the pane keeps its message fallback.
        expect(DashboardChat.make(entries: [], live: DashboardLiveEntry(text: "", word: "Pondering"), calendar: tokyo) == nil, "an empty live entry alone is no chat")
        let items = DashboardChat.make(entries: [entry(.user, "go", 0)], live: DashboardLiveEntry(text: "", word: "Studying"), calendar: tokyo)?.items ?? []
        expect(items.count == 2 && items.last?.isThinking == true && items.last?.text == "" && items.last?.time == "Studying...", "after a message the line stands alone under it, got \(items)")
    }

    private static func rowSnippetKnowsATurnEndReplyFromAMidTurnMessage() {
        func row(_ session: TrackerSession) -> DashboardRow? { page([session]).entries.first?.row }
        expect(row(running(message: TrackerMessage(text: "mid", at: t0, isFinal: true)))?.messageIsFinal == true, "a turn-end reply is an upright snippet")
        expect(row(running(message: TrackerMessage(text: "mid", at: t0, isFinal: false)))?.messageIsFinal == false, "a mid-turn message is an italic, dim snippet")
        let narrated = TrackerSession(id: "m", title: "Master", repoName: "Repo", role: "master", narration: "reading files")
        expect(row(narrated)?.message == "reading files" && row(narrated)?.messageIsFinal == false, "the narration fallback is italic and dim")
    }
}
