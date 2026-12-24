import Foundation
import QuestmasterCore
import Testing

/// The pane follows the session it was told to show, not the keyboard cursor: the keys move the cursor alone, and a pick (Space, a click, `i`, `a` or
/// `p` on the list, the page opening, an Attention row, a new session) shows it. The pane is always one session's, a master waiting for its first conversation shows
/// the skeleton, and the Log's first step is sized to its room.
/// On the main actor: a `DashboardStore` rebuilds on the main queue, and a test holds that queue until it is done.
@MainActor
struct DashboardShownSessionTests {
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

    private static func key(_ character: String?, keyCode: UInt16 = 0) -> Keymap.KeyPress {
        Keymap.KeyPress(keyCode: keyCode, character: character, modifiers: [])
    }

    private static func payload(_ id: String, entries: Int = 2) -> ConversationPayload {
        ConversationPayload(
            sessionID: id,
            entries: (0..<entries).map { ConversationEntry(role: $0 % 2 == 0 ? .user : .agent, text: "\(id) says \($0)", at: t0.addingTimeInterval(Double($0))) }
        )
    }

    /// A page of masters m1, m2, m3 (m1 with workers w1 and w2) and the reads and sends it was asked for.
    @MainActor private final class Fixture {
        let store: DashboardStore
        var conversationRequests: [ConversationRequest] = []
        var sends: [String] = []

        init(conversation: Bool = true) {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC")!
            store = DashboardStore(calendar: calendar)
            store.onConversationRequest = { [unowned self] in conversationRequests.append($0) }
            store.onSendRequest = { [unowned self] id, _ in sends.append(id) }
            let sessions = [master("m1", conversation: conversation), worker("w1", of: "m1"), worker("w2", of: "m1"), master("m2", conversation: conversation), master("m3", conversation: conversation)]
            _ = store.sync(repos: [TrackerRepo(id: "a", name: "A", sessions: sessions)], isVisible: true)
            store.flushPendingRebuild()
        }

        var cursor: String? { store.navigator.cursorID }
        var shown: String? { store.navigator.shownID }
        var paneID: String? { store.pane?.entry.id }
        var phase: DashboardLogPhase? { store.pane?.logPhase }

        func press(_ character: String) {
            _ = store.handle(key(character))
        }
    }

    @Test static func keysMoveTheCursorAndLeaveThePaneAlone() throws {
        let fixture = Fixture()
        expect(fixture.cursor == "m1" && fixture.shown == "m1" && fixture.paneID == "m1", "the page opens with the cursor and the pane on the first master")
        try fixture.store.receive(payload("m1"), for: fixture.conversationRequests.at(0))
        fixture.conversationRequests = []
        for (character, cursor) in [("j", "m2"), ("j", "m3"), ("k", "m2"), ("G", "m3")] {
            fixture.press(character)
            expect(fixture.cursor == cursor, "\(character) moves the cursor to \(cursor), got \(String(describing: fixture.cursor))")
            expect(fixture.shown == "m1" && fixture.paneID == "m1", "and the pane keeps showing m1 after \(character)")
        }
        fixture.press("g")
        fixture.press("g")
        expect(fixture.cursor == "m1" && fixture.shown == "m1", "gg returns to the first master")
        fixture.press("j")
        fixture.press("l")
        expect(fixture.cursor == "m2", "l on a master with no workers does nothing")
        fixture.store.navigator.moveMaster(.up)
        fixture.press("l")
        expect(fixture.cursor == "w1" && fixture.shown == "m1", "l into a group's first worker moves the cursor only")
        fixture.press("h")
        expect(fixture.cursor == "m1" && fixture.shown == "m1", "h back to the master too")
        fixture.store.navigator.moveMaster(.down)
        expect(fixture.cursor == "m2" && fixture.shown == "m1" && fixture.paneID == "m1", "⇧⌘J moves the cursor only")
        expect(fixture.conversationRequests.isEmpty, "and nothing was read for the sessions the cursor passed")
        expect(fixture.store.pane?.logPhase == .ready, "the pane's Log stays built: no skeleton while the cursor walks")
    }

    @Test static func spaceShowsTheCursorsSession() throws {
        let fixture = Fixture()
        try fixture.store.receive(payload("m1"), for: fixture.conversationRequests.at(0))
        fixture.conversationRequests = []
        fixture.press("j")
        expect(fixture.shown == "m1", "the cursor is on m2, the pane on m1")
        expect(fixture.store.handle(key(" ")) == .none, "Space is taken by the page")
        expect(fixture.shown == "m2" && fixture.paneID == "m2" && fixture.cursor == "m2", "Space shows the cursor's session in the pane at once")
        expect(fixture.conversationRequests.map(\.sessionID) == ["m2"], "and reads what that session needs, with no wait, got \(fixture.conversationRequests.map(\.sessionID))")
        expect(fixture.phase == .awaitingConversation, "its Log is a skeleton while the first read is out, got \(String(describing: fixture.phase))")
        try fixture.store.receive(payload("m2"), for: fixture.conversationRequests.at(0))
        expect(fixture.phase == .ready, "and its entries show when they land")
        fixture.press("j")
        fixture.press("j")
        expect(fixture.cursor == "m3" && fixture.shown == "m2", "the cursor stops at the last master while the pane stays")
        fixture.press("k")
        _ = fixture.store.handle(key(" "))
        expect(fixture.shown == fixture.cursor && fixture.paneID == fixture.cursor, "Space on the shown row changes nothing")
    }

    @Test static func picksMoveTheCursorAndThePaneTogether() {
        let fixture = Fixture()
        expect(fixture.store.navigator.click("m3", count: 1) == .none, "a click selects")
        expect(fixture.cursor == "m3" && fixture.shown == "m3" && fixture.paneID == "m3", "a single click moves the cursor and the pane together")
        fixture.press("k")
        expect(fixture.cursor == "m2" && fixture.shown == "m3", "keys then move the cursor away from it")
        expect(fixture.store.navigator.click("m1", count: 2) == .jump("m1"), "a double click jumps")
        expect(fixture.shown == "m1" && fixture.cursor == "m1", "and shows it")
        fixture.store.navigator.select("w2")
        expect(fixture.cursor == "w2" && fixture.shown == "w2" && fixture.paneID == "w2", "a programmatic select is a pick")
        fixture.press("k")
        expect(fixture.store.handle(key(nil, keyCode: 36)) == .jump("w1"), "Return jumps to the cursor's row, which the pane need not show")
        expect(fixture.shown == "w2", "and shows nothing new itself")
        fixture.store.navigator.open(attachedSessionID: "m3")
        expect(fixture.cursor == "m3" && fixture.shown == "m3", "opening the page puts both on the attached session")
    }

    @Test static func rowActionsActOnTheCursorsRow() {
        let fixture = Fixture()
        fixture.press("j")
        expect(fixture.shown == "m1" && fixture.cursor == "m2", "the cursor is on m2, the pane on m1")
        expect(fixture.store.handle(key("e")) == .sessionAction(.edit, "m2"), "e edits the cursor's session")
        expect(fixture.store.handle(key("y")) == .sessionAction(.copyID, "m2"), "y copies the cursor's ID")
        expect(fixture.store.handle(key("d")) == .sessionAction(.delete, "m2"), "d deletes the cursor's session")
        expect(fixture.store.handle(key("E")) == .sessionAction(.editRepo, "m2"), "E edits the cursor's repo")
    }

    @Test static func theMessageFieldAndSendsTargetTheShownSession() {
        let fixture = Fixture()
        fixture.store.navigator.select("w1")
        fixture.press("j")
        expect(fixture.cursor == "w2" && fixture.shown == "w1", "the cursor is on w2, the pane on w1")
        expect(fixture.store.composeSessionID == "w1" && fixture.store.composeSessionID == fixture.paneID, "the field's session is the one the pane's header names")
        fixture.store.navigator.focus(.detail)
        fixture.press("i")
        expect(fixture.store.navigator.area == .compose && fixture.store.composeSessionID == "w1" && fixture.cursor == "w2", "`i` in the pane enters the field of the shown session, not the cursor's")
        fixture.store.compose.setDraft("hello", for: "w1")
        fixture.store.send()
        expect(fixture.sends == ["w1"], "a send goes to the session whose plate shows, got \(fixture.sends)")
        expect(fixture.store.pane?.showsChat == false, "a worker's pane shows no chat, so its field has its own status line")
        fixture.store.navigator.leaveCompose()
        fixture.store.navigator.select("m2")
        expect(fixture.store.pane?.showsChat == true, "a master's pane does, while its Log is not drawn too, so the field does not change with it")
    }

    /// Decided 2026-12-24: `i` on the list writes to the highlighted session, as the other row keys act on it.
    @Test static func iOnTheListWritesToTheCursorsSession() {
        let fixture = Fixture()
        fixture.store.compose.setDraft("for m1", for: "m1")
        fixture.press("j")
        expect(fixture.cursor == "m2" && fixture.shown == "m1", "the cursor is on m2, the pane on m1")
        let requested = fixture.store.compose.focusRequest
        fixture.press("i")
        expect(fixture.store.navigator.area == .compose && fixture.store.compose.focusRequest == requested + 1, "`i` puts the keys in the field")
        expect(fixture.store.composeSessionID == "m2" && fixture.paneID == "m2" && fixture.cursor == "m2", "of the cursor's session, which the pane now shows")
        fixture.store.compose.setDraft("hello", for: "m2")
        fixture.store.send()
        expect(fixture.sends == ["m2"] && fixture.store.compose.draft(for: "m1") == "for m1", "the send goes there, and m1 keeps its draft, got \(fixture.sends)")
        fixture.store.navigator.leaveCompose()
        expect(fixture.store.navigator.area == .sessions && fixture.cursor == "m2", "leaving the field returns to the list, on that row")

        fixture.press("j")
        fixture.store.navigator.toggleArtifacts()
        for character in ["i", "a", "p"] {
            fixture.press(character)
            expect(fixture.store.navigator.area == .sessions && fixture.shown == "m2", "\(character) with the Artifacts panel in the pane's place changes nothing")
        }
        fixture.store.navigator.toggleArtifacts()
        fixture.store.navigator.toggleColumn()
        for character in ["i", "a", "p"] {
            fixture.press(character)
            expect(fixture.store.navigator.area == .sessions && fixture.shown == "m2", "nor does \(character) with the column closed")
        }
    }

    @Test static func aShownSessionThatLeavesTheListHandsThePaneToTheCursor() {
        let fixture = Fixture()
        fixture.press("j")
        expect(fixture.shown == "m1" && fixture.cursor == "m2", "the cursor is on m2, the pane on m1")
        let rest = [worker("w1", of: "m1"), worker("w2", of: "m1"), master("m2"), master("m3")]
        _ = fixture.store.sync(repos: [TrackerRepo(id: "a", name: "A", sessions: rest)], isVisible: true)
        fixture.store.flushPendingRebuild()
        expect(fixture.cursor == "m2" && fixture.shown == "m2" && fixture.paneID == "m2", "m1 left the list: the pane shows the cursor's row, which stays where it was")
        fixture.press("j")
        let none = [worker("w1", of: "m1"), worker("w2", of: "m1"), master("m3")]
        _ = fixture.store.sync(repos: [TrackerRepo(id: "a", name: "A", sessions: none)], isVisible: true)
        fixture.store.flushPendingRebuild()
        expect(fixture.cursor == "m3" && fixture.shown == "m3", "when the cursor's row and the shown one are both gone, the pane follows the cursor's recovery")
        let alone = Fixture()
        alone.store.navigator.select("m3")
        let without = [master("m1"), worker("w1", of: "m1"), worker("w2", of: "m1"), master("m2")]
        _ = alone.store.sync(repos: [TrackerRepo(id: "a", name: "A", sessions: without)], isVisible: true)
        alone.store.flushPendingRebuild()
        expect(alone.cursor == alone.shown && alone.shown != nil && alone.shown != "m3", "a cursor on the shown row that leaves hands both to its neighbour, got \(String(describing: alone.shown))")
    }

    @Test static func aSessionStartedFromThePageIsShown() {
        let fixture = Fixture()
        fixture.press("j")
        fixture.store.selectWhenListed("m4")
        expect(fixture.cursor == "m2" && fixture.shown == "m1", "until its row is listed nothing moves")
        let sessions = [master("m1"), worker("w1", of: "m1"), worker("w2", of: "m1"), master("m2"), master("m3"), master("m4")]
        _ = fixture.store.sync(repos: [TrackerRepo(id: "a", name: "A", sessions: sessions)], isVisible: true)
        fixture.store.flushPendingRebuild()
        expect(fixture.cursor == "m4" && fixture.shown == "m4" && fixture.paneID == "m4", "a new session's row takes the cursor and the pane, as a deliberate pick")
    }

    @Test static func movingIntoThePaneChangesNothing() {
        let fixture = Fixture()
        fixture.press("j")
        fixture.store.navigator.focus(.detail)
        expect(fixture.store.navigator.area == .detail && fixture.shown == "m1" && fixture.cursor == "m2", "entering the pane changes neither the cursor nor what the pane shows")
        fixture.store.navigator.moveArea(.left)
        expect(fixture.store.navigator.area == .sessions && fixture.cursor == "m2" && fixture.shown == "m1", "and back to the list leaves the cursor where it was")
    }

    @Test static func theLooksMarkTheShownRowAndTheCursor() {
        func look(cursor: Bool, shown: Bool, focused: Bool = true) -> RowLook {
            DashboardLook.row(isCursor: cursor, isShown: shown, areaFocused: focused)
        }
        let fill = DashboardLook.highlightFill
        expect(look(cursor: false, shown: false).fill == nil && look(cursor: false, shown: false).outline == nil, "an ordinary row is at rest")
        expect(look(cursor: false, shown: true) == RowLook.highlighted.filled(fill), "the shown row takes the highlight fill")
        expect(look(cursor: true, shown: false) == RowLook.hovered, "the cursor is the shared hover outline alone, no fill")
        expect(look(cursor: true, shown: true) == RowLook.shownCursor.filled(fill) && look(cursor: true, shown: true).outline == .controlBorder, "a row that is both wears both")
        expect(look(cursor: true, shown: false, focused: false).fill == nil && look(cursor: true, shown: false, focused: false).outline == nil, "the cursor hides while the list does not have the keys")
        expect(look(cursor: true, shown: true, focused: false) == RowLook.highlighted.filled(fill), "the shown fill stays when it does")
        expect(look(cursor: false, shown: true, focused: false) == RowLook.highlighted.filled(fill), "even with the cursor elsewhere")
        expect(DashboardLook.groupIsLit(containsShown: true, modalDrawn: false), "the shown session's group is lit")
        expect(!DashboardLook.groupIsLit(containsShown: true, modalDrawn: true), "and not while a modal is drawn")
        expect(!DashboardLook.groupIsLit(containsShown: false, modalDrawn: false), "the cursor's group is not lit for the cursor's sake")
    }

    /// Whatever the pane shows is one session's: its header and its Log never belong to two.
    @Test static func thePaneNeverMixesTwoSessions() throws {
        let fixture = Fixture()
        try fixture.store.receive(payload("m1"), for: fixture.conversationRequests.at(0))
        for step in 0..<6 {
            if step.isMultiple(of: 2) {
                fixture.press("j")
            } else {
                fixture.press(" ")
            }
            guard let pane = fixture.store.pane else {
                expect(false, "the page has a pane")
                return
            }
            expect(pane.entry.id == fixture.shown && pane.row.id == fixture.shown, "the plate is the shown session at step \(step)")
            if case .conversation(let chat) = pane.body {
                expect(chat.items.allSatisfy { $0.text.hasPrefix(pane.entry.id) }, "a Log shows only its own session's entries, got \(chat.items.map(\.text))")
            }
        }
    }

    @Test static func aMastersFirstConversationReadShowsTheSkeletonUntilItLands() throws {
        let fixture = Fixture()
        expect(fixture.phase == .awaitingConversation, "the page opens on a master whose first read is out: the Log is a skeleton, got \(String(describing: fixture.phase))")
        expect(fixture.conversationRequests.map(\.sessionID) == ["m1"], "its read was asked for")
        try fixture.store.receive(payload("m1"), for: fixture.conversationRequests.at(0))
        expect(fixture.phase == .ready && fixture.store.pane?.showsChat == true, "the Log shows once the conversation lands")

        fixture.store.navigator.select("m2")
        expect(fixture.phase == .awaitingConversation, "another master's first read is out")
        try fixture.store.receive(ConversationPayload(sessionID: "m2", entries: []), for: fixture.conversationRequests.at(1))
        expect(fixture.phase == .ready, "a conversation that is truly empty is not waited for")

        fixture.store.navigator.select("m3")
        expect(fixture.phase == .awaitingConversation, "a third waits")
        try fixture.store.fail(fixture.conversationRequests.at(2), error: ServeClientError.connect("down"))
        expect(fixture.phase == .ready, "a failed read shows what the pane has, not a skeleton for ever")

        fixture.store.navigator.select("w1")
        fixture.store.navigator.select("m1")
        expect(fixture.phase == .ready, "a master with entries held shows them (it is not waiting)")

        let none = Fixture(conversation: false)
        expect(none.phase == .ready && none.conversationRequests.isEmpty, "a master with no conversation has nothing to wait for")
        let unsupported = Fixture()
        try unsupported.store.fail(unsupported.conversationRequests.at(0), error: ServeClientError.unknownMethod("conversation"))
        expect(unsupported.phase == .ready, "a daemon that does not know the method falls back to the latest message")

        var cache = DashboardConversationCache()
        let session = master("m1")
        expect(!cache.isAwaiting(session), "before any read, nothing is awaited")
        let request = cache.next(for: session)
        expect(cache.isAwaiting(session) && request != nil, "a read out is awaited")
        cache.reset()
        expect(!cache.isAwaiting(session), "opening the page again clears it")
    }

    @Test static func theFirstStepFillsTheLogsRoomWithTheNewestEntries() {
        func item(_ id: String, lines: Int, width: Int = 40) -> DashboardChatItem {
            DashboardChatItem(id: id, role: .agent, text: Array(repeating: String(repeating: "x", count: width), count: lines).joined(separator: "\n"), time: "")
        }
        let short = item("a", lines: 1)
        expect(DashboardChatFill.estimatedHeight(of: short) == 15 + 35, "one line is its pitch plus the line under it and the gaps (35)")
        expect(DashboardChatFill.estimatedHeight(of: item("b", lines: 3)) == 45 + 35, "lines add their pitch")
        expect(DashboardChatFill.estimatedHeight(of: item("c", lines: 1, width: 91)) == 30 + 35, "a line past the estimate's width wraps")
        expect(DashboardChatFill.estimatedHeight(of: DashboardChatItem(id: "d", role: .user, text: "", time: "")) == 15 + 35, "an empty text is a line")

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
