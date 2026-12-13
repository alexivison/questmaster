import Foundation
import QuestmasterCore

/// The pane's settling: a key move switches the cheap parts of the pane at once and leaves its Log a skeleton until the cursor rests; a jump
/// switches everything at once; a master waiting for its first conversation shows the skeleton too; the Log's first step is sized to its room.
struct DashboardPaneSettleTests {
    static func run() {
        theRuleSettlesKeyMovesAndNotJumps()
        theNavigatorSaysWhatMovedTheCursor()
        aKeyMoveSwitchesThePaneAtOnceAndFillsItsLogOnceTheCursorRests()
        aHeldKeyNeverFillsALogItWouldDrop()
        aJumpSettlesAtOnceAndCancelsAWaitingSettle()
        thePaneNeverMixesTwoSessions()
        theMessageFieldAndSendsTargetTheCursorsSessionWhileTheLogSettles()
        aMastersFirstConversationReadShowsTheSkeletonUntilItLands()
        hidingThePageEndsASettle()
        theFirstStepFillsTheLogsRoomWithTheNewestEntries()
    }

    private static let t0 = ISO8601DateFormatter().date(from: "2026-12-09T10:00:00Z")!

    private static func master(_ id: String, conversation: Bool = true) -> TrackerSession {
        TrackerSession(
            id: id, title: id, repoName: "A", agent: "claude", role: "master", state: "idle",
            lastMessage: TrackerMessage(text: "latest of \(id)", at: t0, isFinal: true), conversationAt: conversation ? t0 : nil
        )
    }

    private static func worker(_ id: String, of parent: String) -> TrackerSession {
        TrackerSession(id: id, title: id, repoName: "A", agent: "codex", role: "worker", state: "working", parentID: parent)
    }

    private static func key(_ character: String) -> Keymap.KeyPress {
        Keymap.KeyPress(keyCode: 0, character: character, modifiers: [])
    }

    private static func payload(_ id: String, entries: Int = 2) -> ConversationPayload {
        ConversationPayload(
            sessionID: id,
            entries: (0..<entries).map { ConversationEntry(role: $0 % 2 == 0 ? .user : .agent, text: "\(id) says \($0)", at: t0.addingTimeInterval(Double($0))) }
        )
    }

    /// The settles a store scheduled, which a test runs by hand.
    private final class Waiting {
        var settles: [(delay: TimeInterval, work: () -> Void)] = []
    }

    /// A page of masters m1, m2, m3 (m1 with workers w1 and w2), a settle the test runs by hand, and the reads it was asked for.
    private final class Fixture {
        let store: DashboardStore
        private let waiting: Waiting
        var conversationRequests: [ConversationRequest] = []
        var sends: [String] = []

        init(conversation: Bool = true) {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC")!
            let waiting = Waiting()
            self.waiting = waiting
            store = DashboardStore(calendar: calendar, scheduleAfter: { delay, work in waiting.settles.append((delay, work)) })
            store.onConversationRequest = { [unowned self] in conversationRequests.append($0) }
            store.onSendRequest = { [unowned self] id, _ in sends.append(id) }
            let sessions = [master("m1", conversation: conversation), worker("w1", of: "m1"), worker("w2", of: "m1"), master("m2", conversation: conversation), master("m3", conversation: conversation)]
            _ = store.sync(repos: [TrackerRepo(id: "a", name: "A", sessions: sessions)], isVisible: true)
            store.flushPendingRebuild()
        }

        var pending: [(delay: TimeInterval, work: () -> Void)] { waiting.settles }

        /// Runs the n-th scheduled settle.
        func runSettle(_ index: Int) {
            waiting.settles[index].work()
        }

        var cursor: String? { store.navigator.cursorID }
        var paneID: String? { store.pane?.entry.id }
        var phase: DashboardLogPhase? { store.pane?.logPhase }

        func press(_ character: String) {
            _ = store.handle(key(character))
        }

        /// ⇧⌘J or ⇧⌘K: a key move to the next or previous master, whatever the list's own j and k do with workers.
        func stepMaster(_ direction: NavigationDirection) {
            store.navigator.moveMaster(direction)
        }
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("DashboardPaneSettleTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }

    private static func theRuleSettlesKeyMovesAndNotJumps() {
        expect(DashboardPaneSettle.delay == 0.12, "the settle time is 120 ms, longer than a held key's repeat gap (30 to 90 ms)")
        expect(DashboardPaneSettle.settles(after: .key), "a key move waits for the cursor to rest")
        expect(!DashboardPaneSettle.settles(after: .jump), "a jump (a click, an Attention row, the page opening) fills at once")
    }

    private static func theNavigatorSaysWhatMovedTheCursor() {
        let nav = DashboardNavigator()
        nav.update(rows: [("m1", true), ("w1", false), ("m2", true), ("m3", true)].map { DashboardNavRow(id: $0.0, isMaster: $0.1, groupID: $0.1 ? $0.0 : "m1") }, attachedSessionID: nil)
        var moves: [DashboardCursorMove] = []
        nav.onCursorChange = { moves.append(nav.lastMove) }
        nav.open(attachedSessionID: "m2")
        nav.select("m3")
        _ = nav.click("m1", count: 1)
        expect(moves == [.jump, .jump, .jump], "opening, a select and a click are jumps, got \(moves)")
        moves = []
        _ = nav.handle(key("j"))
        _ = nav.handle(key("k"))
        _ = nav.handle(key("G"))
        nav.moveMaster(.up)
        expect(moves == [.key, .key, .key, .key], "j, k, G and ⇧⌘K are key moves, got \(moves)")
        expect(nav.lastMove == .jump, "and the next move that is not a key's is a jump again")
        nav.update(rows: [DashboardNavRow(id: "m9", isMaster: true, groupID: "m9")], attachedSessionID: nil)
        expect(moves.last == .jump, "a cursor that lands again after a rebuild is a jump")
    }

    private static func aKeyMoveSwitchesThePaneAtOnceAndFillsItsLogOnceTheCursorRests() {
        let fixture = Fixture()
        expect(fixture.paneID == "m1", "the page opens on its first master")
        fixture.store.receive(payload("m1"), for: fixture.conversationRequests[0])
        expect(fixture.phase == .ready && fixture.store.isSettled, "the first landing is settled with its Log")
        fixture.conversationRequests = []
        fixture.stepMaster(.down)
        expect(fixture.cursor == "m2" && fixture.paneID == "m2", "the cursor and the pane's plate are on the new session at once")
        expect(fixture.phase == .settling && !fixture.store.isSettled, "its Log waits: a key move has not rested")
        expect(fixture.pending.last?.delay == DashboardPaneSettle.delay, "the settle is scheduled at the named delay")
        expect(fixture.store.pane?.body == .message(nil), "nothing of a Log is built while it settles")
        expect(fixture.conversationRequests.isEmpty, "and nothing is read for it yet")
        fixture.runSettle(fixture.pending.count - 1)
        expect(fixture.phase == .awaitingConversation, "once the cursor has rested the master's Log is a skeleton while its first read is out, got \(String(describing: fixture.phase))")
        expect(fixture.conversationRequests.map(\.sessionID) == ["m2"], "the settle reads what the settled session needs")
        fixture.store.receive(payload("m2"), for: fixture.conversationRequests[0])
        expect(fixture.phase == .ready, "and its entries show when they land")

        fixture.store.navigator.select("w1")
        fixture.press("j")
        expect(fixture.cursor == "w2" && fixture.paneID == "w2" && fixture.phase == .settling, "a worker's pane switches its plate at once too")
        expect(fixture.store.pane?.body == .workerLog([]), "with no lines built")
        fixture.runSettle(fixture.pending.count - 1)
        expect(fixture.phase == .ready && fixture.store.isSettled, "its Log shows once the cursor rests")
    }

    private static func aHeldKeyNeverFillsALogItWouldDrop() {
        let fixture = Fixture()
        fixture.conversationRequests = []
        fixture.stepMaster(.down) // m2
        fixture.stepMaster(.down) // m3
        let scheduled = fixture.pending.count
        expect(scheduled == 2, "each press schedules its own settle, got \(scheduled)")
        fixture.runSettle(scheduled - 2)
        expect(fixture.phase == .settling && fixture.cursor == "m3", "an earlier press's settle does nothing: only the last press's counts")
        expect(fixture.conversationRequests.isEmpty, "and nothing was read for the sessions the cursor passed")
        fixture.runSettle(scheduled - 1)
        expect(fixture.store.isSettled && fixture.paneID == "m3", "the last settle fills the Log of the session the cursor rests on")
        expect(fixture.conversationRequests.map(\.sessionID) == ["m3"], "and reads only that one, got \(fixture.conversationRequests.map(\.sessionID))")
    }

    private static func aJumpSettlesAtOnceAndCancelsAWaitingSettle() {
        let fixture = Fixture()
        fixture.stepMaster(.down)
        expect(!fixture.store.isSettled, "a key move waits")
        let waiting = fixture.pending.count
        fixture.store.navigator.select("m3")
        expect(fixture.store.isSettled && fixture.paneID == "m3" && fixture.phase != .settling, "a select settles at once, got \(String(describing: fixture.phase))")
        fixture.stepMaster(.up)
        expect(!fixture.store.isSettled, "the next key move waits again")
        fixture.runSettle(waiting - 1)
        expect(!fixture.store.isSettled, "the settle that was waiting before the jump does nothing")
        _ = fixture.store.navigator.click("m1", count: 1)
        expect(fixture.store.isSettled && fixture.paneID == "m1", "a click settles at once too")
    }

    /// Whatever the pane shows is one session's: its header and its Log never belong to two.
    private static func thePaneNeverMixesTwoSessions() {
        let fixture = Fixture()
        fixture.store.receive(payload("m1"), for: fixture.conversationRequests[0])
        for step in 0..<6 {
            if step == 3 {
                fixture.store.navigator.select("w1")
                fixture.press("j")
            } else {
                fixture.stepMaster(step.isMultiple(of: 2) ? .down : .up)
            }
            guard let pane = fixture.store.pane else {
                expect(false, "the page has a pane")
                return
            }
            expect(pane.entry.id == fixture.cursor && pane.row.id == fixture.cursor, "the plate is the cursor's session at step \(step)")
            if case .conversation(let chat) = pane.body {
                expect(chat.items.allSatisfy { $0.text.hasPrefix(pane.entry.id) }, "a Log shows only its own session's entries, got \(chat.items.map(\.text))")
            }
            if pane.logPhase == .settling {
                expect(pane.body == (pane.isMaster ? .message(nil) : .workerLog([])), "a settling pane has no Log of any session")
            }
        }
    }

    private static func theMessageFieldAndSendsTargetTheCursorsSessionWhileTheLogSettles() {
        let fixture = Fixture()
        fixture.store.navigator.select("w1")
        fixture.press("j")
        expect(fixture.store.pane?.logPhase == .settling && fixture.store.composeSessionID == "w2", "the field's session is the cursor's while the Log settles")
        expect(fixture.store.composeSessionID == fixture.paneID, "and it is the one the pane's header names")
        fixture.press("i")
        expect(fixture.store.navigator.area == .compose && fixture.store.composeSessionID == "w2", "`i` enters the field of the cursor's session")
        fixture.store.compose.setDraft("hello", for: "w2")
        fixture.store.send()
        expect(fixture.sends == ["w2"], "a send goes to the session whose plate shows, got \(fixture.sends)")
        expect(fixture.store.pane?.showsChat == false, "a worker's pane shows no chat, so its field has its own status line")
        fixture.stepMaster(.down)
        expect(fixture.store.pane?.logPhase == .settling && fixture.store.pane?.showsChat == true, "a master's does while its Log settles, so the field does not change with it")
    }

    private static func aMastersFirstConversationReadShowsTheSkeletonUntilItLands() {
        let fixture = Fixture()
        expect(fixture.phase == .awaitingConversation, "the page opens on a master whose first read is out: the Log is a skeleton, got \(String(describing: fixture.phase))")
        expect(fixture.conversationRequests.map(\.sessionID) == ["m1"], "its read was asked for")
        fixture.store.receive(payload("m1"), for: fixture.conversationRequests[0])
        expect(fixture.phase == .ready && fixture.store.pane?.showsChat == true, "the Log shows once the conversation lands")

        fixture.store.navigator.select("m2")
        expect(fixture.phase == .awaitingConversation, "another master's first read is out")
        fixture.store.receive(ConversationPayload(sessionID: "m2", entries: []), for: fixture.conversationRequests[1])
        expect(fixture.phase == .ready, "a conversation that is truly empty is not waited for")

        fixture.store.navigator.select("m3")
        expect(fixture.phase == .awaitingConversation, "a third waits")
        fixture.store.fail(fixture.conversationRequests[2], error: ServeClientError.connect("down"))
        expect(fixture.phase == .ready, "a failed read shows what the pane has, not a skeleton for ever")

        fixture.store.navigator.select("w1")
        fixture.store.navigator.select("m1")
        expect(fixture.phase == .ready, "a master with entries held shows them (it is not waiting)")

        let none = Fixture(conversation: false)
        expect(none.phase == .ready && none.conversationRequests.isEmpty, "a master with no conversation has nothing to wait for")
        let unsupported = Fixture()
        unsupported.store.fail(unsupported.conversationRequests[0], error: ServeClientError.unknownMethod("conversation"))
        expect(unsupported.phase == .ready, "a daemon that does not know the method falls back to the latest message")

        var cache = DashboardConversationCache()
        let session = master("m1")
        expect(!cache.isAwaiting(session), "before any read, nothing is awaited")
        let request = cache.next(for: session)
        expect(cache.isAwaiting(session) && request != nil, "a read out is awaited")
        cache.reset()
        expect(!cache.isAwaiting(session), "opening the page again clears it")
    }

    private static func hidingThePageEndsASettle() {
        let fixture = Fixture()
        fixture.stepMaster(.down)
        expect(!fixture.store.isSettled, "waiting")
        _ = fixture.store.sync(repos: [TrackerRepo(id: "a", name: "A", sessions: [master("m1"), worker("w1", of: "m1")])], isVisible: false)
        expect(fixture.store.isSettled, "a hidden page has nothing to wait for")
        fixture.runSettle(fixture.pending.count - 1)
        expect(fixture.store.isSettled, "and the settle that fires later changes nothing")
    }

    private static func theFirstStepFillsTheLogsRoomWithTheNewestEntries() {
        func item(_ id: String, lines: Int, width: Int = 40) -> DashboardChatItem {
            DashboardChatItem(id: id, role: .agent, text: Array(repeating: String(repeating: "x", count: width), count: lines).joined(separator: "\n"), time: "")
        }
        let short = item("a", lines: 1)
        expect(DashboardChatFill.estimatedHeight(of: short) == 15 + 50, "one line is its pitch plus the line under it and the gaps (50)")
        expect(DashboardChatFill.estimatedHeight(of: item("b", lines: 3)) == 45 + 50, "lines add their pitch")
        expect(DashboardChatFill.estimatedHeight(of: item("c", lines: 1, width: 91)) == 30 + 50, "a line past the estimate's width wraps")
        expect(DashboardChatFill.estimatedHeight(of: DashboardChatItem(id: "d", role: .user, text: "", time: "")) == 15 + 50, "an empty text is a line")

        let items = (0..<20).map { item("i\($0)", lines: 2) }
        let each = DashboardChatFill.estimatedHeight(of: items[0])
        expect(DashboardChatFill.firstStepCount(of: items, room: 0) == 1, "at least one entry, even with no room known")
        expect(DashboardChatFill.firstStepCount(of: items, room: each) == 1, "one entry that fills the room is the first step")
        expect(DashboardChatFill.firstStepCount(of: items, room: each + 1) == 2, "a room one point more needs a second")
        expect(DashboardChatFill.firstStepCount(of: items, room: each * 3) == 3, "the room in whole entries")
        expect(DashboardChatFill.firstStepCount(of: items, room: 1_000_000) == 20, "every entry when they all fit the room")
        expect(DashboardChatFill.firstStepCount(of: items, room: .infinity) == 20, "an unknown room is every entry")
        expect(DashboardChatFill.firstStepCount(of: [], room: 500) == 0, "no entries, none built")
        let mixed = [item("old", lines: 1), item("mid", lines: 1), item("new", lines: 40)]
        expect(DashboardChatFill.firstStepCount(of: mixed, room: 500) == 1, "a long newest entry fills a room alone: the newest are counted first")
    }
}
