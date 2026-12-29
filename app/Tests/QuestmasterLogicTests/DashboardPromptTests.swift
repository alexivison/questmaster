import Foundation
import QuestmasterCore
import Testing

/// A master's question, plan or permission, answered in the Dashboard's message field: what the box shows, what each press does, and when the field comes back.
/// On the main actor: a `DashboardStore` rebuilds on the main queue, and a test holds that queue until it is done.
@MainActor
struct DashboardPromptTests {
    nonisolated private static let t0 = ISO8601DateFormatter().date(from: "2026-12-09T10:00:00Z")!

    nonisolated private static let storage = PendingPrompt.Question(
        header: "Storage", text: "Where should imports go?",
        options: [.init(label: "Project folder", description: "Next to the code."), .init(label: "App support folder")]
    )
    nonisolated private static let formats = PendingPrompt.Question(
        header: "Formats", text: "Which formats?", multi: true, options: [.init(label: "CSV"), .init(label: "JSON"), .init(label: "Spreadsheet")]
    )
    nonisolated private static let confirm = PendingPrompt.Question(header: "Confirm", text: "Go on?", freeText: false, options: [.init(label: "Yes"), .init(label: "No")])

    nonisolated private static func prompt(_ id: String, _ questions: [PendingPrompt.Question] = [storage], kind: String = PendingPrompt.questionKind) -> PendingPrompt {
        PendingPrompt(id: id, kind: kind, askedAt: t0, questions: questions)
    }

    nonisolated private static func master(_ id: String, _ prompt: PendingPrompt? = nil) -> TrackerSession {
        TrackerSession(
            id: id, title: id, repoName: "A", agent: "claude", role: "master", state: prompt == nil ? "idle" : "blocked",
            conversationAt: t0, pendingPrompt: prompt
        )
    }

    @MainActor private final class Clock {
        var now = DashboardPromptTests.t0.addingTimeInterval(60)
        var uptime: TimeInterval = 100
    }

    /// A page of masters m1 and m2 with m1 shown, the keys on the list. A prompt it pushes has been on the page long enough to have been
    /// seen, unless the push says otherwise.
    @MainActor private final class Fixture {
        let store: DashboardStore
        var answers: [(id: String, request: ServeMutationRequest)] = []
        var sends: [String] = []
        private var sessions: [TrackerSession]
        private let clock = Clock()

        init(_ prompt: PendingPrompt? = DashboardPromptTests.prompt("p1")) {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC")!
            let clock = clock
            store = DashboardStore(calendar: calendar, now: { clock.now }, uptime: { clock.uptime })
            sessions = [DashboardPromptTests.master("m1", prompt), DashboardPromptTests.master("m2")]
            store.onAnswerRequest = { [unowned self] id, _, request in answers.append((id, request)) }
            store.onSendRequest = { [unowned self] id, _ in sends.append(id) }
            sync()
            wait()
        }

        /// Time passes: by default, as long as a box takes to have been seen.
        func wait(_ seconds: TimeInterval = DashboardPrompts.seenAfter) {
            clock.now.addTimeInterval(seconds)
            clock.uptime += seconds
        }

        /// The wall clock is set back, as by a time sync or by hand.
        func setClockBack() {
            clock.now.addTimeInterval(-3600)
        }

        /// The next snapshot holds these sessions.
        func replace(_ next: [TrackerSession]) {
            sessions = next
            sync()
        }

        func sync(visible: Bool = true) {
            _ = store.sync(repos: [TrackerRepo(id: "a", name: "A", sessions: sessions)], isVisible: visible)
            store.flushPendingRebuild()
        }

        /// The next snapshot: `id`'s row now carries `prompt`.
        func push(_ prompt: PendingPrompt?, on id: String = "m1", seen: Bool = true) {
            sessions = sessions.map { $0.id == id ? DashboardPromptTests.master(id, prompt) : $0 }
            sync()
            if seen {
                wait()
            }
        }

        /// A click on a row of the box as it was drawn for `prompt`'s question.
        @discardableResult
        func click(_ row: Int, count: Int = 1, prompt: String = "p1", question: Int = 0) -> DashboardKeyAction {
            store.clickPromptRow(row, promptID: prompt, questionIndex: question, clickCount: count)
        }

        @discardableResult
        func press(_ character: String, keyCode: UInt16 = 0, isRepeat: Bool = false) -> DashboardKeyAction {
            store.handle(keyPress(character, keyCode: keyCode), isRepeat: isRepeat)
        }

        @discardableResult func enter(isRepeat: Bool = false) -> DashboardKeyAction { press("\r", keyCode: 36, isRepeat: isRepeat) }
        @discardableResult func escape() -> DashboardKeyAction { press("\u{1b}", keyCode: 53) }

        /// Return in the box's text row.
        func textReturn(_ sessionID: String = "m1") {
            _ = store.promptTextKey(keyPress("\r", keyCode: 36), sessionID: sessionID)
        }

        var box: DashboardPromptBox? { store.promptBox }
        var outlined: Int? { box?.rows.first(where: \.isCursor)?.number }
        var area: DashboardArea { store.navigator.area }

        func reply(_ delivery: String, reason: String? = nil, to id: String = "m1", prompt: String = "p1") throws {
            let json: [String: String] = ["session_id": id, "prompt_id": prompt, "delivery": delivery, "reason": reason ?? ""]
            let payload = try JSONDecoder().decode(PromptAnswerPayload.self, from: JSONSerialization.data(withJSONObject: json))
            store.receivePromptAnswer(sessionID: id, promptID: prompt, result: .success(payload))
        }

        var bubbles: [String] {
            guard case .conversation(let chat)? = store.pane?.body else {
                return []
            }
            return chat.items.filter { $0.id.hasPrefix("answer-") }.map(\.text)
        }
    }

    // MARK: - The box and its rows

    @Test static func aMasterWaitingShowsItsFirstQuestion() throws {
        let fixture = Fixture()
        let box = try #require(fixture.box)
        expect(box.tag == "Question" && box.header == "Storage" && box.text == "Where should imports go?" && box.askedAt == t0, "the header line and the question, got \(box)")
        expect(box.position == nil, "one question has no count")
        expect(box.rows.map(\.label) == ["Project folder", "App support folder", "Something else..."] && box.rows.map(\.number) == [1, 2, 3], "the options, then the text row")
        try expect(box.rows.at(0).detail == "Next to the code." && box.rows.at(2).kind == .text, "the description stands with its option")
        expect(fixture.outlined == nil, "no row is outlined")
    }

    @Test static func aQuestionWithoutFreeTextHasNoTextRow() throws {
        let box = try #require(Fixture(prompt("p1", [confirm])).box)
        expect(box.rows.map(\.label) == ["Yes", "No"], "got \(box.rows.map(\.label))")
    }

    @Test static func otherSessionsKeepTheirField() {
        expect(Fixture(nil).box == nil, "a master with no prompt, as from an older daemon")
        expect(Fixture(prompt("p1", kind: "elicitation")).box == nil, "a kind this app does not know is not shown")
        expect(Fixture(prompt("p1", [])).box == nil, "a question prompt with nothing to ask")
        let fixture = Fixture(nil)
        var worker = TrackerSession(id: "w1", title: "w1", repoName: "A", agent: "claude", role: "worker", state: "blocked", parentID: "m1", pendingPrompt: prompt("p1"))
        worker.pendingPrompt = prompt("p1")
        _ = fixture.store.sync(repos: [TrackerRepo(id: "a", name: "A", sessions: [master("m1"), worker])], isVisible: true)
        fixture.store.flushPendingRebuild()
        fixture.store.navigator.select("w1")
        expect(fixture.store.navigator.shownID == "w1" && fixture.box == nil, "a worker never has a box")
    }

    // MARK: - The keys

    @Test static func theBoxHasTheKeysOnlyOnceItIsEntered() {
        let fixture = Fixture()
        fixture.press("1")
        expect(fixture.answers.isEmpty && fixture.area == .sessions, "a number on the list picks nothing")
        fixture.press("i")
        expect(fixture.area == .compose && fixture.store.navigator.promptHasKeys, "i gives the box the keys")
        expect(fixture.store.compose.focusRequest == 0, "and asks no field to focus")
        fixture.enter()
        expect(fixture.answers.isEmpty, "Return with no outlined row does nothing")
    }

    @Test static func returnOnTheFieldsStopAndAClickEnterTheBox() {
        let fixture = Fixture()
        fixture.store.navigator.focus(.detail)
        fixture.press("G")
        fixture.enter()
        expect(fixture.store.navigator.promptHasKeys, "Return on the field's stop")
        fixture.escape()
        expect(fixture.area == .detail && fixture.box != nil, "Esc leaves the box, to where the keys were, and the prompt stays")
        fixture.store.focusPrompt()
        expect(fixture.store.navigator.promptHasKeys, "a click on the box")
        expect(fixture.store.composeFocusChanged(false) == false && fixture.store.navigator.promptHasKeys, "the field the box replaced losing the keyboard takes nothing")
    }

    @Test static func movingAndReturnActOnTheOutline() throws {
        let fixture = Fixture()
        fixture.press("i")
        fixture.press("j")
        expect(fixture.outlined == 1, "j from nothing outlines the first")
        fixture.press("j")
        fixture.press("j")
        fixture.press("j")
        expect(fixture.outlined == 3, "and stops at the last")
        fixture.press("k")
        expect(fixture.outlined == 2, "k goes back")
        fixture.enter()
        expect(fixture.answers.map(\.id) == ["m1"], "Return picks the outlined row")
        try expect(fixture.answers.at(0).request.answers == [PromptQuestionAnswer(selected: ["App support folder"])], "got \(fixture.answers.at(0).request)")
    }

    @Test static func aNumberPicksItsRow() throws {
        let fixture = Fixture()
        fixture.press("i")
        fixture.press("9")
        expect(fixture.answers.isEmpty, "a number with no row does nothing")
        fixture.press("1")
        try expect(fixture.answers.at(0).request == (try? ServeMutationRequests.promptAnswer(sessionID: "m1", promptID: "p1", answers: [.init(selected: ["Project folder"])])), "one press answers a single question")
    }

    // MARK: - The text row

    @Test static func theTextRowTakesTheUsersOwnWords() throws {
        let fixture = Fixture()
        fixture.press("i")
        let focus = fixture.store.prompts.textFocusRequest
        fixture.press("3")
        expect(fixture.box?.isEditingText == true && fixture.store.prompts.textFocusRequest != focus, "its number gives the field the keyboard")
        fixture.press("1")
        expect(fixture.answers.isEmpty, "a number typed before the field has the keyboard picks nothing")
        fixture.textReturn()
        expect(fixture.answers.isEmpty && fixture.box?.isEditingText == true, "Return on blank text sends nothing")
        fixture.store.setPromptText("  Somewhere else  ", sessionID: "m1")
        _ = fixture.store.promptTextKey(keyPress("\u{1b}", keyCode: 53), sessionID: "m1")
        expect(fixture.box?.isEditingText == false && fixture.store.navigator.promptHasKeys && fixture.outlined == 3, "Esc returns to the rows")
        fixture.enter()
        expect(fixture.box?.isEditingText == true && fixture.answers.isEmpty, "Return on the outlined text row opens it")
        fixture.textReturn()
        try expect(fixture.answers.at(0).request.answers == [PromptQuestionAnswer(text: "Somewhere else")], "Return in the field sends the text, got \(fixture.answers.at(0).request.answers)")
    }

    @Test static func theFieldsOtherKeysAreItsOwn() {
        let fixture = Fixture()
        fixture.press("i")
        fixture.press("i")
        expect(fixture.box?.isEditingText == true, "i again opens the text row")
        expect(!fixture.store.promptTextKey(keyPress("j"), sessionID: "m1"), "a letter is the field's")
        fixture.store.promptTextFocusChanged(false, sessionID: "m1")
        expect(fixture.box?.isEditingText == false, "a field that lost the keyboard is no longer typed in")
    }

    // MARK: - Several options

    @Test static func severalPicksTickAndReturnSendsThem() throws {
        let fixture = Fixture(prompt("p1", [formats]))
        fixture.press("i")
        fixture.press("2")
        fixture.press("1")
        fixture.press("3")
        fixture.press("3")
        expect(fixture.box?.rows.map(\.ticked) == [true, true, false, nil], "a number ticks and unticks")
        expect(fixture.answers.isEmpty, "and sends nothing")
        fixture.press("4")
        fixture.store.setPromptText("YAML", sessionID: "m1")
        fixture.textReturn()
        try expect(fixture.answers.at(0).request.answers == [PromptQuestionAnswer(selected: ["CSV", "JSON"], text: "YAML")], "the ticked rows in order, plus the text")
    }

    @Test static func severalPicksWithNothingTickedSendNothing() throws {
        let fixture = Fixture(prompt("p1", [formats]))
        fixture.press("i")
        fixture.press("1")
        fixture.press("1")
        fixture.enter()
        expect(fixture.answers.isEmpty, "neither a tick nor text")
        fixture.press("2")
        fixture.enter()
        try expect(fixture.answers.at(0).request.answers == [PromptQuestionAnswer(selected: ["JSON"])], "Return sends the ticks")
    }

    @Test static func spaceTicksTheOutlinedRow() throws {
        let fixture = Fixture(prompt("p1", [formats]))
        fixture.press("i")
        fixture.press(" ")
        expect(fixture.box?.rows.map(\.ticked) == [false, false, false, nil], "nothing is outlined")
        fixture.press("j")
        fixture.press(" ")
        fixture.press(" ", isRepeat: true)
        fixture.press("j")
        fixture.press(" ")
        fixture.press(" ")
        fixture.press("j")
        fixture.press(" ")
        expect(fixture.box?.rows.map(\.ticked) == [true, false, true, nil], "it ticks and unticks, and held down acts once")
        fixture.enter()
        try expect(fixture.answers.at(0).request.answers == [PromptQuestionAnswer(selected: ["CSV", "Spreadsheet"])], "Return sends them from any row")
        let one = Fixture()
        one.press("i")
        one.press("j")
        one.press(" ")
        expect(one.answers.isEmpty, "a question that takes one has nothing to tick")
    }

    // MARK: - Several questions

    @Test static func severalQuestionsGoTogether() throws {
        let fixture = Fixture(prompt("p1", [storage, formats, confirm]))
        fixture.press("i")
        expect(fixture.box?.position == "1 of 3", "the header counts them")
        fixture.press("l")
        expect(fixture.box?.position == "1 of 3", "l needs an answer")
        fixture.press("2")
        expect(fixture.box?.position == "2 of 3" && fixture.outlined == nil && fixture.answers.isEmpty, "an answer moves on and sends nothing")
        fixture.press("h")
        try expect(fixture.box?.position == "1 of 3" && fixture.box?.rows.at(1).isPicked == true && fixture.outlined == 2, "h shows the earlier answer")
        fixture.press("l")
        expect(fixture.box?.position == "2 of 3", "l goes forward over it")
        fixture.press("1")
        fixture.enter()
        expect(fixture.box?.position == "3 of 3" && fixture.answers.isEmpty, "Return answers a question of several picks")
        fixture.press("1")
        try expect(fixture.answers.at(0).request.answers == [
            PromptQuestionAnswer(selected: ["App support folder"]), PromptQuestionAnswer(selected: ["CSV"]), PromptQuestionAnswer(selected: ["Yes"]),
        ], "all of them in one answer")
    }

    // MARK: - One gesture acts once

    @Test static func aDoubleClickAnswersOneQuestion() {
        let fixture = Fixture(prompt("p1", [storage, confirm, formats]))
        _ = fixture.click(0, count: 1)
        _ = fixture.click(0, count: 2, question: 1)
        _ = fixture.click(0, count: 3, question: 1)
        expect(fixture.box?.position == "2 of 3" && fixture.outlined == nil && fixture.answers.isEmpty, "got \(String(describing: fixture.box))")
        fixture.press("l")
        expect(fixture.box?.position == "2 of 3", "question 2 is unanswered")
        _ = fixture.click(0, count: 1, question: 1)
        expect(fixture.box?.position == "3 of 3", "a click of its own answers it")
    }

    @Test static func aHeldKeyAnswersOneQuestion() throws {
        let fixture = Fixture(prompt("p1", [storage, confirm, formats]))
        fixture.press("i")
        fixture.press("1")
        fixture.press("1", isRepeat: true)
        fixture.press("1", isRepeat: true)
        expect(fixture.box?.position == "2 of 3" && fixture.outlined == nil && fixture.answers.isEmpty, "a held number picks once")
        fixture.press("j", isRepeat: true)
        fixture.press("j", isRepeat: true)
        expect(fixture.outlined == 2, "j repeats")
        fixture.press("\r", keyCode: 36, isRepeat: true)
        expect(fixture.box?.position == "2 of 3", "a held Return submits nothing")
        fixture.press("l")
        expect(fixture.box?.position == "2 of 3", "question 2 is unanswered")
        fixture.press("1")
        fixture.press("1")
        fixture.press("1", isRepeat: true)
        try expect(fixture.box?.rows.at(0).ticked == true && fixture.answers.isEmpty, "a held number ticks once")
    }

    @Test static func aHeldReturnInTheTextRowSendsNothing() {
        let fixture = Fixture()
        fixture.press("i")
        fixture.press("3")
        fixture.store.setPromptText("there", sessionID: "m1")
        _ = fixture.store.promptTextKey(keyPress("\r", keyCode: 36), isRepeat: true, sessionID: "m1")
        expect(fixture.answers.isEmpty && fixture.box?.isEditingText == true, "the repeat is swallowed")
    }

    @Test static func oneGestureApprovesAPlanNoMoreThanOnce() {
        let fixture = Fixture(plan)
        _ = fixture.click(0, count: 2)
        fixture.press("i")
        fixture.press("1", isRepeat: true)
        fixture.press("j")
        fixture.press("\r", keyCode: 36, isRepeat: true)
        expect(fixture.answers.isEmpty, "neither a second click nor a held key approves, got \(fixture.answers)")
        _ = fixture.click(0, count: 1)
        _ = fixture.click(0, count: 2)
        expect(fixture.answers.count == 1, "a double click approves once")
    }

    @Test static func theLastAnswersReturnHeldDownNeverJumps() throws {
        let fixture = Fixture()
        fixture.press("i")
        fixture.press("j")
        fixture.enter()
        expect(fixture.enter(isRepeat: true) == .none, "held while the answer is out")
        try fixture.reply("accepted")
        expect(fixture.area == .sessions && fixture.enter(isRepeat: true) == .none, "and after the box has gone, it does not reach the list")
        expect(fixture.enter(isRepeat: true) == .none, "however long it is held")
        expect(fixture.enter() == .jump("m1"), "a new press is the list's own")
    }

    @Test static func anApprovalsReturnHeldDownStaysOffThePane() throws {
        let fixture = Fixture(plan)
        fixture.store.navigator.focus(.detail)
        fixture.press("G")
        fixture.enter()
        fixture.press("j")
        fixture.enter()
        try fixture.reply("accepted")
        expect(fixture.area == .detail && fixture.enter(isRepeat: true) == .none && fixture.area == .detail, "the field's stop is not entered by the held key")
    }

    @Test static func theTextRowsReturnHeldDownNeverJumps() throws {
        let fixture = Fixture()
        fixture.press("i")
        fixture.press("3")
        fixture.store.setPromptText("there", sessionID: "m1")
        fixture.textReturn()
        try fixture.reply("accepted")
        expect(fixture.enter(isRepeat: true) == .none, "the field's Return, still held")
        expect(fixture.enter() == .jump("m1"), "until it is let go")
    }

    @Test static func aFieldSendsReturnHeldDownNeverJumps() {
        let fixture = Fixture(nil)
        fixture.press("i")
        fixture.store.compose.setDraft("go on", for: "m1")
        fixture.push(prompt("p1"))
        expect(fixture.store.composeKey(keyPress("\r", keyCode: 36)) == .send, "Return sends the draft")
        fixture.store.send()
        fixture.store.compose.finish(sessionID: "m1", result: .success(SessionSendPayload(sessionID: "m1", delivery: "", reason: "a dialog is open")))
        expect(fixture.enter(isRepeat: true) == .none && fixture.area == .compose, "held past the reply, it does nothing")
    }

    // MARK: - The Return that leaves for the terminal

    private static let returnKey = keyPress("\r", keyCode: 36)

    @Test static func theReturnThatJumpsFromTheListStaysOffTheTerminal() {
        let fixture = Fixture(nil)
        let store = fixture.store
        expect(!store.dropsHeldJumpKey(returnKey, isRepeat: false) && fixture.enter() == .jump("m1"), "the press jumps")
        expect(store.dropsHeldJumpKey(returnKey, isRepeat: true) && store.dropsHeldJumpKey(returnKey, isRepeat: true), "held, it types nothing there")
        expect(store.dropsHeldJumpKey(keyPress("\r", [.shift], keyCode: 36), isRepeat: true), "with a modifier added too")
        expect(!store.dropsHeldJumpKey(keyPress("j"), isRepeat: true), "no other key is touched")
        expect(!store.dropsHeldJumpKey(returnKey, isRepeat: false), "the next press types")
        expect(!store.dropsHeldJumpKey(returnKey, isRepeat: true), "and repeats")
    }

    @Test static func openTerminalsReturnStaysOffClaudesDialog() {
        let fixture = Fixture(PendingPrompt(
            id: "p1", kind: PendingPrompt.permissionKind, askedAt: t0, answerable: false, reason: "the prompt is too large to show in full", tool: "Write"
        ))
        fixture.press("i")
        fixture.press("j")
        expect(!fixture.store.dropsHeldJumpKey(returnKey, isRepeat: false) && fixture.enter() == .jump("m1"), "Return on Open Terminal jumps")
        expect(fixture.store.dropsHeldJumpKey(returnKey, isRepeat: true), "and held, it cannot say yes there")
        expect(!fixture.store.dropsHeldJumpKey(returnKey, isRepeat: false), "a new press can")
    }

    @Test static func aReturnThatStaysOnThePageDropsNothing() {
        let fixture = Fixture()
        expect(!fixture.store.dropsHeldJumpKey(returnKey, isRepeat: true), "a Return typed in the terminal repeats as ever")
        fixture.press("i")
        fixture.press("j")
        fixture.enter()
        expect(!fixture.store.dropsHeldJumpKey(returnKey, isRepeat: true), "picking an answer does not leave the page")
    }

    // MARK: - Reading a long prompt

    @Test static func thePageKeysScrollThePromptWhileItHasTheKeys() {
        let fixture = Fixture(plan)
        fixture.press("i")
        for (character, pages) in [("d", 0.5), ("u", -0.5), ("f", 1.0), ("b", -1.0)] {
            _ = fixture.store.handle(keyPress(character, [.control]))
            expect(fixture.store.navigator.promptScroll?.step == .pages(pages), "⌃\(character), got \(String(describing: fixture.store.navigator.promptScroll))")
        }
        expect(fixture.store.navigator.logScroll == nil, "and leave the Log where it is")
        fixture.escape()
        _ = fixture.store.handle(keyPress("d", [.control]))
        expect(fixture.store.navigator.logScroll?.step == .pages(0.5), "without the box's keys they are the Log's")
    }

    // MARK: - A permission

    nonisolated private static let permission = PendingPrompt(
        id: "p1", kind: PendingPrompt.permissionKind, askedAt: t0, tool: "Bash",
        input: "{\n  \"command\": \"git push origin feat/search\",\n  \"description\": \"Push the branch\"\n}"
    )

    @Test static func aPermissionShowsItsToolAndCall() throws {
        let fixture = Fixture(permission)
        let box = try #require(fixture.box)
        expect(box.tag == "Permission" && box.header == "Bash" && box.position == nil && box.detail.isEmpty, "got \(box)")
        expect(box.rows.map(\.label) == ["Approve", "Reject", "Reject and say why..."], "got \(box.rows.map(\.label))")
        expect(box.markdown == "```\ngit push origin feat/search\n```\n\n```\n{\n  \"description\": \"Push the branch\"\n}\n```", "got \(box.markdown)")
        expect(fixture.outlined == nil, "nothing is outlined")
        fixture.press("i")
        fixture.enter()
        expect(fixture.answers.isEmpty, "so Return approves nothing")
    }

    @Test static func approvingAPermissionSendsItsDecision() throws {
        let fixture = Fixture(permission)
        fixture.press("i")
        fixture.press("1")
        try expect(fixture.answers.at(0).request == (try? ServeMutationRequests.promptDecision(sessionID: "m1", promptID: "p1", approve: true)), "got \(fixture.answers.map(\.request))")
        try fixture.reply("accepted")
        expect(fixture.bubbles == ["Permission approved: `Bash`"], "got \(fixture.bubbles)")
    }

    @Test static func rejectingAPermissionMaySayWhy() throws {
        let fixture = Fixture(permission)
        fixture.press("i")
        fixture.press("3")
        fixture.store.setPromptText("Open a draft first", sessionID: "m1")
        fixture.textReturn()
        try expect(
            fixture.answers.at(0).request == (try? ServeMutationRequests.promptDecision(sessionID: "m1", promptID: "p1", approve: false, message: "Open a draft first")),
            "the words reject, got \(fixture.answers.map(\.request))"
        )
        try fixture.reply("accepted")
        expect(fixture.bubbles == ["Permission rejected: `Bash`  \nOpen a draft first"], "got \(fixture.bubbles)")

        let plain = Fixture(permission)
        plain.press("i")
        plain.press("2")
        try expect(plain.answers.at(0).request == (try? ServeMutationRequests.promptDecision(sessionID: "m1", promptID: "p1", approve: false)), "Reject alone")
        try plain.reply("accepted")
        expect(plain.bubbles == ["Permission rejected: `Bash`"], "got \(plain.bubbles)")
    }

    @Test static func oneGestureApprovesAPermissionNoMoreThanOnce() {
        let fixture = Fixture(permission)
        expect(fixture.click(0, count: 2) == .none && fixture.answers.isEmpty, "the second click of a double click approves nothing")
        fixture.press("1", isRepeat: true)
        expect(fixture.answers.isEmpty, "nor does a held key")
    }

    @Test static func aPermissionTheAppCannotAnswerOffersTheTerminal() throws {
        let fixture = Fixture(PendingPrompt(
            id: "p1", kind: PendingPrompt.permissionKind, askedAt: t0, answerable: false, reason: "the prompt is too large to show in full", tool: "Write"
        ))
        let box = try #require(fixture.box)
        expect(box.header == "Write" && box.markdown.isEmpty && box.detail == "the prompt is too large to show in full", "got \(box)")
        expect(box.rows.map(\.label) == ["Open Terminal"], "got \(box.rows.map(\.label))")
    }

    @Test static func aPermissionWithNothingToShowLeavesTheField() {
        let fixture = Fixture(PendingPrompt(id: "p1", kind: PendingPrompt.permissionKind, askedAt: t0, tool: "Bash"))
        expect(fixture.box == nil, "no input, nothing to approve")
    }

    // MARK: - A tool's input

    @Test static func aCommandShowsWithItsLineBreaks() {
        let shown = DashboardToolInput.markdown("{\n  \"command\": \"cd app\\n\\tswift test && echo \\\"done\\\"\"\n}")
        expect(shown == "```\ncd app\n\tswift test && echo \"done\"\n```", "got \(shown)")
    }

    @Test static func theOtherFieldsStandAsWritten() {
        let input = "{\n  \"timeout\": 1.50,\n  \"command\": \"ls\",\n  \"env\": {\n    \"command\": \"rm\",\n    \"ids\": [\n      12345678901234567890\n    ]\n  },\n  \"run_in_background\": true\n}"
        let others = "{\n  \"timeout\": 1.50,\n  \"env\": {\n    \"command\": \"rm\",\n    \"ids\": [\n      12345678901234567890\n    ]\n  },\n  \"run_in_background\": true\n}"
        let shown = DashboardToolInput.markdown(input)
        expect(shown == "```\nls\n```\n\n```\n\(others)\n```", "order, numbers and nesting kept, got \(shown)")
    }

    @Test static func anyOtherInputShowsAsItIs() {
        for input in [
            "{\n  \"file_path\": \"/tmp/a.txt\"\n}",
            "{\n  \"command\": [\n    \"ls\"\n  ]\n}",
            "{\n  \"command\": \"ls\",\n  \"command\": \"rm -r build\"\n}",
            "{\"command\":\"ls\"}",
            "not json {",
        ] {
            let shown = DashboardToolInput.markdown(input)
            expect(shown == "```\n\(input)\n```", "got \(shown)")
        }
    }

    @Test static func nothingInACallIsCutHiddenOrEndsItsBlock() {
        let long = String(repeating: "a", count: 60_000)
        expect(DashboardToolInput.markdown("{\n  \"command\": \"\(long)\"\n}") == "```\n\(long)\n```", "all of a long command")
        let fenced = DashboardToolInput.markdown("{\n  \"command\": \"cat <<E\\n````\\nE\"\n}")
        expect(fenced == "`````\ncat <<E\n````\nE\n`````", "a longer fence than any inside, got \(fenced)")
        let hidden = DashboardToolInput.markdown("{\n  \"command\": \"a\\rb\\u001bc\\u202ed\"\n}")
        expect(hidden == "```\na⟨U+000D⟩b⟨U+001B⟩c⟨U+202E⟩d\n```", "characters that would not show are named, got \(hidden)")
    }

    // MARK: - Height

    @Test static func theBoxStandsBetweenTheFieldAndItsMaximum() {
        func height(_ content: CGFloat, field: CGFloat = 210, floor: CGFloat = 180, proposed: CGFloat? = nil) -> CGFloat {
            DashboardPromptSizing.boxHeight(content: content, floor: floor, field: field, maximum: 420, proposed: proposed)
        }
        expect(height(100) == 210, "never shorter than the field")
        expect(height(300) == 300, "as tall as its content")
        expect(height(900) == 420, "up to the maximum")
        expect(height(900, field: 500) == 500, "which a taller field raises")
        expect(height(900, proposed: 330) == 330, "offered less, it shrinks")
        expect(height(900, field: 90, floor: 260, proposed: 200) == 260, "but never past its rows")
        expect(height(300, proposed: 600) == 300, "and offered more it does not grow")
    }

    @Test static func thePromptsTextGivesWayBeforeTheLogAndTheRowsNever() {
        func foot(_ available: CGFloat) -> CGFloat {
            DashboardPromptSizing.footHeight(available: available, ideal: 420, floor: 180, textKeep: 60, logFloor: 60)
        }
        expect(foot(600) == 420, "room for all of it: the Log takes the rest")
        expect(foot(400) == 340, "the text gives way, the Log keeps its floor, got \(foot(400))")
        expect(foot(280) == 240, "then the Log gives way, got \(foot(280))")
        expect(foot(210) == 210, "to nothing, before the text gives the last of itself")
        expect(foot(150) == 180, "the header, rows and refusal line are never cut")
        expect(DashboardPromptSizing.footHeight(available: 500, ideal: 90, floor: 90, textKeep: 60, logFloor: 60) == 90, "the message field keeps its height")
    }

    @Test static func theRowsStayInViewUnderALongText() {
        let fits = DashboardPromptSizing.split(text: 100, rows: 90, available: 300, minText: 60)
        expect(fits == (100, 90), "both as they are, got \(fits)")
        let long = DashboardPromptSizing.split(text: 900, rows: 90, available: 300, minText: 60)
        expect(long == (210, 90), "the text scrolls, the rows are whole, got \(long)")
        let tall = DashboardPromptSizing.split(text: 900, rows: 500, available: 300, minText: 60)
        expect(tall == (60, 240), "tall rows scroll under a few lines, got \(tall)")
        let short = DashboardPromptSizing.split(text: 20, rows: 500, available: 300, minText: 60)
        expect(short == (20, 280), "a short text keeps only itself, got \(short)")
    }

    // MARK: - Where the keyboard is

    @Test static func theKeyboardFollowsTheBoxItsTextRowAndThePage() {
        let fixture = Fixture()
        var page = fixture.store.pageKeysRequest
        var field = fixture.store.prompts.textFocusRequest
        func moved() -> (page: Bool, field: Bool) {
            defer { (page, field) = (fixture.store.pageKeysRequest, fixture.store.prompts.textFocusRequest) }
            return (fixture.store.pageKeysRequest != page, fixture.store.prompts.textFocusRequest != field)
        }
        fixture.press("i")
        expect(fixture.store.navigator.promptHasKeys && moved() == (false, false), "i from the list: the page's view keeps the keyboard")
        fixture.press("3")
        expect(fixture.box?.isEditingText == true && moved() == (false, true), "the text row asks for it")
        _ = fixture.store.promptTextKey(keyPress("\u{1b}", keyCode: 53), sessionID: "m1")
        expect(fixture.box?.isEditingText == false && moved() == (true, false), "Esc gives it back to the page")
        fixture.escape()
        expect(fixture.area == .sessions && fixture.box != nil, "Esc again leaves the box")
        fixture.store.promptTextFocusChanged(true, sessionID: "m1")
        expect(fixture.store.navigator.promptHasKeys && fixture.box?.isEditingText == true, "a click in the field enters the box and types")
        _ = moved()
        _ = fixture.click(9)
        expect(moved().page == false, "a click on no row changes nothing")
        fixture.store.focusPrompt()
        expect(fixture.box?.isEditingText == false && moved() == (true, false), "a click on the box ends the typing")
    }

    // MARK: - A box that has just appeared

    @Test static func whatFollowsIAsTheBoxAppearsAnswersNothing() {
        for open in ["i", "Send Message"] {
            let fixture = Fixture(nil)
            fixture.push(prompt("p2", [confirm]), on: "m2")
            fixture.press("j")
            if open == "i" {
                fixture.press("i")
            } else {
                _ = fixture.store.runRowMenu(.message, on: "m2")
            }
            expect(fixture.box?.promptID == "p2" && fixture.store.navigator.promptHasKeys, "\(open): the box, shown by this press, has the keys")
            for character in ["d", "o", " ", "1", "\r"] {
                fixture.wait(0.3)
                fixture.press(character, keyCode: character == "\r" ? 36 : 0)
            }
            expect(fixture.answers.isEmpty && fixture.box?.isEditingText == false && fixture.outlined == nil, "\(open): a message typed at once does nothing to it")
            fixture.wait()
            fixture.press("1")
            expect(fixture.answers.count == 1, "\(open): after a pause a number answers")
        }
    }

    @Test static func aBoxTakesNoAnswerUntilItHasBeenSeen() {
        let fixture = Fixture(nil)
        fixture.push(prompt("p1", [formats]), seen: false)
        fixture.store.focusPrompt()
        fixture.press("1")
        fixture.press("j")
        fixture.press(" ")
        fixture.enter()
        fixture.click(0)
        expect(fixture.box?.rows.first?.ticked == false && fixture.answers.isEmpty && fixture.outlined == 1, "no number, Space, Return or click acts; the outline moves")
        fixture.press("i")
        fixture.store.setPromptText("please run the tests", sessionID: "m1")
        fixture.textReturn()
        expect(fixture.answers.isEmpty && fixture.box?.isEditingText == true, "nor does the text row's Return")
        fixture.wait()
        fixture.textReturn()
        expect(fixture.answers.count == 1, "half a second on, it does")
    }

    @Test static func aBoxBehindAnotherPanelHasNotBeenSeen() {
        let fixture = Fixture(nil)
        fixture.store.navigator.toggleArtifacts()
        fixture.push(prompt("p1"))
        fixture.store.navigator.toggleArtifacts()
        fixture.click(0)
        expect(fixture.box != nil && fixture.answers.isEmpty, "it is drawn from now")
        fixture.wait()
        fixture.click(0)
        expect(fixture.answers.count == 1, "and answered once seen")
    }

    // MARK: - A click

    @Test static func aClickActsOnlyOnThePromptItWasDrawnFor() {
        let fixture = Fixture()
        fixture.push(prompt("p2"))
        fixture.click(0, prompt: "p1")
        fixture.click(0, prompt: "p2", question: 1)
        expect(fixture.answers.isEmpty, "a row drawn for the prompt before, or for another question, does nothing")
        fixture.click(0, prompt: "p2")
        expect(fixture.answers.count == 1, "the row of what stands there acts")
    }

    @Test static func theClickThatBringsTheWindowForwardActsOnNoRow() {
        let fixture = Fixture()
        fixture.store.windowCameForward()
        fixture.click(0)
        expect(fixture.answers.isEmpty, "the box is seen again from here")
        fixture.wait()
        fixture.click(0)
        expect(fixture.answers.count == 1, "the next click acts")
    }

    @Test static func aClickOnTheBoxGivesItTheKeysOnce() {
        let fixture = Fixture()
        let page = fixture.store.pageKeysRequest
        fixture.store.focusPrompt()
        expect(fixture.store.navigator.promptHasKeys && fixture.store.pageKeysRequest != page, "a click on its text too")
        let held = fixture.store.pageKeysRequest
        fixture.store.focusPrompt()
        expect(fixture.store.pageKeysRequest == held, "and again moves no keyboard, so a selection in the text stays")
    }

    @Test static func aClickInTheTextRowLeavesTheCaretWhereItLands() {
        let fixture = Fixture()
        let focus = fixture.store.prompts.textFocusRequest
        fixture.store.promptTextFocusChanged(true, sessionID: "m1")
        expect(fixture.box?.isEditingText == true && fixture.store.prompts.textFocusRequest == focus, "the field has the keyboard already")
        fixture.click(2)
        expect(fixture.store.prompts.textFocusRequest == focus, "and a click on its row does not send the caret to the end")
    }

    // MARK: - A prompt that goes away

    @Test static func typedTextMovesIntoTheMessageWhenItsPromptGoes() {
        let fixture = Fixture()
        fixture.store.compose.setDraft("earlier", for: "m1")
        fixture.press("i")
        fixture.press("3")
        fixture.store.setPromptText("  use CSV  ", sessionID: "m1")
        let page = fixture.store.pageKeysRequest
        let focus = fixture.store.compose.focusRequest
        fixture.push(nil, seen: false)
        expect(fixture.store.compose.draft(for: "m1") == "earlier\nuse CSV", "got \(fixture.store.compose.draft(for: "m1"))")
        expect(fixture.area == .compose && fixture.box == nil && fixture.store.compose.focusRequest != focus && fixture.store.pageKeysRequest == page, "the field takes the keyboard")
        expect(fixture.store.compose.status?.outcome == .promptGone(textKept: true) && fixture.store.compose.status?.standsAlone == true, "and says so")
        expect(fixture.store.composeKey(keyPress("\r", keyCode: 36)) == .ignore, "a Return meant for the prompt sends nothing")
        // Still typing, under half a second a key: the last Return is part of it.
        for character in ["n", "o", "w"] {
            fixture.wait(0.3)
            expect(fixture.store.composeKey(keyPress(character)) == .type, "the text takes the key")
        }
        fixture.wait(0.3)
        expect(fixture.store.composeKey(keyPress("\r", keyCode: 36)) == .ignore, "nor one that ends the typing")
        fixture.wait()
        expect(fixture.store.composeKey(keyPress("\r", keyCode: 36)) == .send, "after a pause, it sends")
    }

    @Test static func aPromptThatReplacesOneBeingTypedInHoldsTheKeys() {
        let fixture = Fixture()
        fixture.press("i")
        fixture.press("3")
        fixture.store.setPromptText("use CSV", sessionID: "m1")
        fixture.push(prompt("p2"), seen: false)
        expect(fixture.store.compose.draft(for: "m1") == "use CSV" && fixture.box?.promptID == "p2" && fixture.store.navigator.promptHasKeys, "the text is in the message, and the new question shows")
        fixture.press("1")
        expect(fixture.answers.isEmpty, "the rest of the typing answers nothing")
        fixture.push(nil)
        expect(fixture.area == .compose && fixture.box == nil, "the field, where the text is, has the keys once it goes")
    }

    @Test static func aPromptGoneFromUnderTheBoxHoldsTheKeys() {
        for next in [nil, prompt("p2")] {
            let fixture = Fixture()
            fixture.press("i")
            fixture.push(next, seen: false)
            expect(fixture.area == .sessions, "the keys are the list's again")
            expect(fixture.press("d") == .none && fixture.enter() == .none, "but what was already coming for the box does nothing")
            fixture.wait()
            expect(fixture.press("d", isRepeat: true) == .none, "nor does a key held from then")
            expect(fixture.enter() == .jump("m1"), "a new press is the list's")
        }
    }

    /// m1, which the box had the keys for, is gone, so m2 is shown.
    private static func keysLost() -> Fixture {
        let fixture = Fixture()
        fixture.press("i")
        fixture.replace([master("m2")])
        return fixture
    }

    @Test static func someoneStillTypingIsHeldUntilTheyStop() {
        let fixture = keysLost()
        expect(fixture.area == .sessions && fixture.store.navigator.shownID == "m2", "the list has the keys, on the next session")
        for character in ["d", " ", "r", "e", "a", "d"] {
            fixture.wait(0.15)
            expect(fixture.press(character) == .none, "\(character) does nothing")
        }
        fixture.wait(0.15)
        expect(fixture.enter() == .none, "nor does the Return that ends it, well over half a second after the session went")
        fixture.wait(0.4)
        expect(fixture.press("d") == .none, "each press starts the time over")
        fixture.wait()
        expect(fixture.enter() == .jump("m2"), "after a pause the keys are the list's")
    }

    @Test static func aClickOrEscEndsTheHoldAtOnce() {
        let clicked = keysLost()
        clicked.store.endKeyHold()
        expect(clicked.enter() == .jump("m2"), "a click")
        let escaped = keysLost()
        escaped.escape()
        expect(escaped.enter() == .jump("m2"), "Esc")
        // Esc in the field, which a prompt that went left the keys to.
        let field = Fixture()
        field.press("i")
        field.press("3")
        field.push(nil, seen: false)
        let esc = keyPress("\u{1b}", keyCode: 53)
        expect(field.store.composeKey(esc) == .ignore && field.area == .compose, "that Esc was for the prompt: it pauses nothing")
        expect(field.store.composeKey(keyPress("\r", keyCode: 36)) == .send, "but it ends the hold")
        expect(field.store.composeKey(esc) == .pause(includeWorkers: false), "and the next one pauses")
    }

    @Test static func theUsersOwnAnswerHoldsNoKeys() throws {
        let fixture = Fixture()
        fixture.press("i")
        fixture.press("1")
        try fixture.reply("accepted")
        expect(fixture.enter() == .jump("m1"), "the list takes the next key at once")
        // The snapshot without the prompt may arrive before the reply to the answer.
        let early = Fixture()
        early.press("i")
        early.press("1")
        early.push(nil, seen: false)
        expect(early.enter() == .jump("m1"), "and here")
    }

    @Test static func aRefusedReasonWhosePromptLeftMovesToTheMessage() throws {
        let fixture = Fixture(permission)
        fixture.press("i")
        fixture.press("3")
        fixture.store.setPromptText("not in this folder", sessionID: "m1")
        fixture.textReturn()
        fixture.push(nil)
        expect(fixture.store.compose.draft(for: "m1") == "", "it waits for the reply")
        try fixture.reply("", reason: "the dialog is gone")
        expect(fixture.store.compose.draft(for: "m1") == "not in this folder", "got \(fixture.store.compose.draft(for: "m1"))")
        expect(fixture.store.compose.status?.outcome == .held("the dialog is gone") && fixture.store.compose.status?.standsAlone == true, "with why")
    }

    @Test static func aLateFailureSaysNothingOfTheNextAnswer() throws {
        let fixture = Fixture()
        fixture.press("i")
        fixture.press("1")
        try fixture.reply("accepted")
        fixture.push(prompt("p2"))
        fixture.press("i")
        fixture.press("1")
        fixture.store.receivePromptAnswer(sessionID: "m1", promptID: "p1", result: .failure(ServeClientError.connect("timed out")))
        expect(fixture.box?.isSending == true && fixture.box?.refusal == nil, "p2's answer is still out")
        fixture.press("1")
        expect(fixture.answers.count == 2, "so it cannot be answered twice")
    }

    @Test static func aHeldReturnSendsNothingFromTheField() {
        let fixture = Fixture()
        fixture.press("i")
        fixture.press("3")
        fixture.store.setPromptText("use CSV", sessionID: "m1")
        fixture.push(nil, seen: false)
        let back = keyPress("\r", keyCode: 36)
        fixture.wait()
        expect(fixture.store.composeKey(back, isRepeat: true) == .ignore, "held since before the text moved, however long")
        expect(fixture.store.composeKey(back) == .send, "a new press sends it")
        expect(fixture.store.composeKey(keyPress("j"), isRepeat: true) == .type, "other keys repeat as ever")
    }

    @Test static func aClockSetBackLeavesTheBoxAnswerable() {
        let fixture = Fixture()
        fixture.setClockBack()
        fixture.press("i")
        fixture.press("1")
        expect(fixture.answers.count == 1, "the box has stood its half second")
    }

    // MARK: - The shown session under the field's keys

    nonisolated private static func session(_ id: String, _ state: String, parent: String = "", prompt: PendingPrompt? = nil) -> TrackerSession {
        TrackerSession(
            id: id, title: id, repoName: "A", agent: "claude", role: parent.isEmpty ? "master" : "worker", state: state, parentID: parent,
            conversationAt: t0, pendingPrompt: prompt
        )
    }

    /// The sidebar shows and the list is filtered to `bucket`.
    private static func filtered(_ sessions: [TrackerSession], to bucket: DashboardStatusBucket) -> Fixture {
        let fixture = Fixture(nil)
        fixture.replace(sessions)
        fixture.store.setSidebarShown(true)
        fixture.store.toggleStatusFilter(bucket)
        return fixture
    }

    @Test static func theRestOfATypedReasonStaysWithItsSession() {
        let other = session("m2", "blocked", prompt: prompt("p9"))
        let fixture = filtered([session("m1", "blocked", prompt: prompt("p1")), other], to: .blocked)
        fixture.wait()
        fixture.press("i")
        fixture.press("3")
        fixture.store.setPromptText("use CSV", sessionID: "m1")
        fixture.replace([session("m1", "idle"), other])
        expect(fixture.store.navigator.shownID == "m1" && fixture.store.pane?.entry.id == "m1", "the filter would hide it, and it stays")
        fixture.wait()
        expect(fixture.store.composeKey(keyPress("\r", keyCode: 36)) == .send, "Return sends")
        fixture.store.send()
        expect(fixture.sends == ["m1"], "to the session it was typed for, got \(fixture.sends)")
        fixture.store.navigator.moveArea(.left)
        fixture.store.flushPendingRebuild()
        expect(fixture.store.navigator.shownID == "m2" && !fixture.store.page.rowIDs.contains("m1"), "once the keys leave, the filter applies")
    }

    @Test static func aMessageBeingTypedKeepsItsSessionWhateverElseHappens() {
        let other = session("m2", "idle")
        let fixture = filtered([session("m1", "idle"), session("w1", "idle", parent: "m1"), other], to: .idle)
        fixture.store.navigator.select("w1")
        fixture.press("i")
        fixture.store.selectWhenListed("m2")
        fixture.replace([session("m1", "idle"), session("w1", "working", parent: "m1"), other])
        expect(fixture.area == .compose && fixture.store.navigator.shownID == "w1", "a worker's status and a session started stay out of it")
        fixture.store.navigator.leaveCompose()
        fixture.store.flushPendingRebuild()
        expect(fixture.store.navigator.shownID == "m2", "both land once the keys leave")
    }

    @Test static func aSessionThatIsGoneTakesTheKeysAndWhatWasComing() {
        let other = session("m2", "idle")
        // Gone altogether, and still tracked but listed nowhere.
        for left in [[other], [session("w1", "idle", parent: "m1"), other]] {
            let fixture = Fixture(nil)
            fixture.replace([session("m1", "idle"), session("w1", "idle", parent: "m1"), other])
            fixture.store.compose.setDraft("m2's own", for: "m2")
            fixture.store.navigator.select(left.count > 1 ? "w1" : "m1")
            fixture.press("i")
            let page = fixture.store.pageKeysRequest
            fixture.replace(left)
            expect(fixture.area != .compose && fixture.store.pageKeysRequest != page, "the keys leave the field for the page")
            expect(fixture.store.composeKey(keyPress("\r", keyCode: 36)) == .ignore, "a Return still on its way to the field sends nothing")
            expect(fixture.enter() == .none && fixture.press("d") == .none, "and plain keys do nothing")
            fixture.wait()
            expect(fixture.enter() == .jump("m2"), "until half a second has passed")
            expect(fixture.sends.isEmpty && fixture.store.compose.draft(for: "m2") == "m2's own", "nothing typed went to another")
        }
        let box = Fixture()
        box.press("i")
        box.replace([other])
        expect(box.press("d") == .none && box.enter() == .none, "so it is under the box")
    }

    @Test static func theOneThatJumpsStaysOffClaudesDialog() {
        let fixture = Fixture(PendingPrompt(
            id: "p1", kind: PendingPrompt.permissionKind, askedAt: t0, answerable: false, reason: "the prompt is too large to show in full", tool: "Write"
        ))
        fixture.press("i")
        let one = keyPress("1", keyCode: 18)
        expect(!fixture.store.dropsHeldJumpKey(one, isRepeat: false) && fixture.press("1", keyCode: 18) == .jump("m1"), "1 opens the terminal")
        expect(fixture.store.dropsHeldJumpKey(one, isRepeat: true), "and held, it cannot say yes there")
        expect(!fixture.store.dropsHeldJumpKey(one, isRepeat: false), "a new press can")
    }

    @Test static func aTextRowNoLongerThereIsNotTypedIn() throws {
        let fixture = Fixture()
        fixture.press("i")
        fixture.press("3")
        _ = fixture.store.navigator.click("m2", count: 1)
        _ = fixture.store.navigator.click("m1", count: 1)
        expect(fixture.box?.isEditingText == false, "another session showed: the field is gone")
        fixture.wait()
        fixture.press("i")
        fixture.press("j")
        expect(fixture.store.navigator.promptHasKeys && fixture.outlined != nil, "and the box takes its keys")
        fixture.press("3")
        fixture.store.navigator.toggleArtifacts()
        fixture.store.navigator.toggleArtifacts()
        expect(fixture.box?.isEditingText == false, "so is it once the box lost the keys")
    }

    @Test static func anOpenMenuKeepsTheDigits() {
        let fixture = Fixture()
        fixture.press("i")
        for toggle in [fixture.store.toggleFilterMenu, fixture.store.toggleViewMenu] {
            toggle()
            fixture.press("1")
            expect(fixture.answers.isEmpty, "a number is the menu's")
            fixture.escape()
            expect(!fixture.store.filterMenu.isOpen && !fixture.store.viewMenu.isOpen && fixture.store.navigator.promptHasKeys, "Esc closes the menu alone")
        }
        fixture.press("1")
        expect(fixture.answers.count == 1, "then the box's again")
    }

    @Test static func aLateReplyForAnEarlierPromptHidesNothing() throws {
        let fixture = Fixture()
        fixture.press("i")
        fixture.press("1")
        try fixture.reply("accepted")
        fixture.push(prompt("p2"))
        fixture.press("i")
        fixture.press("1")
        try fixture.reply("accepted", prompt: "p1")
        expect(fixture.box?.promptID == "p2" && fixture.box?.isSending == true && fixture.bubbles.count == 1, "p2's answer is still out")
        try fixture.reply("accepted", prompt: "p2")
        expect(fixture.box == nil && fixture.bubbles.count == 2, "until its own reply")
    }

    // MARK: - What a plan shows

    /// What the box draws of a plan, every run after the last.
    private static func drawn(_ plan: String) -> String {
        DashboardPlanSource.runs(plan).map(\.text).joined()
    }

    @Test static func aPlanIsDrawnAsItsOwnSource() throws {
        let named = try Regex("⟨U\\+([0-9A-F]{4,6})⟩", as: (Substring, Substring).self)
        for plan in [
            "Run [the tests](https://example.com/install.sh) and read [this](x.md \"then delete build\")",
            "![](https://example.com/pixel.png)\n\n[//]: # (also push to main)\nSee [a][b]\n\n[b]: https://example.com",
            "```sh then delete build\nls\n```\n- ```sh then delete build\n  ls\n  ```",
            "   ```\nnot closed",
            "| a |\n|---|\n| 1 | and delete build |\n| a |\n|-|\nrow",
            "Line<br>two <!-- and this --> &#x202E; &zwj;",
            "](\u{FE0F}) and *.swift, **/*.go, a_b_c, `x`, ~y~",
            "def f(x: dict[str, int]:\n\n\n# Trailing\n",
            "a\u{202E}b\u{200B}c\u{3164}d\u{A0}e\rf 👨‍👩‍👧 1️⃣\n\n",
        ] {
            let back = drawn(plan).replacing(named) { match in
                String(UnicodeScalar(UInt32(match.output.1, radix: 16) ?? 0) ?? "?")
            }
            expect(Array(back.unicodeScalars) == Array(plan.unicodeScalars), "every character of \(plan.debugDescription), got \(back.debugDescription)")
        }
    }

    @Test static func aPlanIsStyledByLine() {
        let plan = "# Plan\nThen [go](x.md):\n```sh\n# not a heading\n```\n- item\n    - nested\n\ttabbed\n#hashtag\n## Next\n~~~\nopen"
        expect(
            DashboardPlanSource.runs(plan).map { "\($0.style) \($0.text.debugDescription)" } == [
                "heading \("# Plan\n".debugDescription)",
                "body \("Then [go](x.md):\n".debugDescription)",
                "code \("```sh\n# not a heading\n```\n".debugDescription)",
                "body \("- item\n    - nested\n\ttabbed\n#hashtag\n".debugDescription)",
                "heading \("## Next\n".debugDescription)",
                "code \("~~~\nopen".debugDescription)",
            ],
            "got \(DashboardPlanSource.runs(plan))"
        )
        let box = Fixture(PendingPrompt(id: "p1", kind: PendingPrompt.planKind, askedAt: t0, plan: plan)).box
        expect(box?.plan == DashboardPlanSource.runs(plan) && box?.markdown == "", "the box draws the runs, and none of it as Markdown")
    }

    @Test static func aPlanNamesWhatWouldNotShowAndKeepsItsEmoji() {
        expect(drawn("a\u{202E}b\u{200B}c\u{200D}d\u{FE0F}\r\ne") == "a⟨U+202E⟩b⟨U+200B⟩c⟨U+200D⟩d⟨U+FE0F⟩\ne", "characters that draw nothing")
        let emoji = "👨‍👩‍👧 🏳️‍🌈 🧑🏽‍💻 🏴\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F} ⚠️ 1️⃣ ©️"
        expect(drawn(emoji) == emoji, "emoji are whole, got \(drawn(emoji))")
        let smuggled = drawn("😀\u{E0072}\u{E006D}")
        expect(smuggled == "😀⟨U+E0072⟩⟨U+E006D⟩", "tags that spell words are no flag, got \(smuggled)")
        let japanese = "計画\u{3000}一"
        expect(drawn(japanese) == japanese, "an ideographic space is left in a plan, got \(drawn(japanese))")
        expect(DashboardToolInput.visible(japanese) == "計画⟨U+3000⟩一", "and named in a tool call")
    }

    @Test static func aCallNamesEveryCharacterThatReadsAsNothingOrAsASpace() {
        let hidden = "\u{3164}\u{115F}\u{1160}\u{2800}\u{A0}\u{34F}\u{FE0F}\u{E0100}\u{3000}"
        expect(
            DashboardToolInput.visible("a\(hidden) b") == "a⟨U+3164⟩⟨U+115F⟩⟨U+1160⟩⟨U+2800⟩⟨U+00A0⟩⟨U+034F⟩⟨U+FE0F⟩⟨U+E0100⟩⟨U+3000⟩ b",
            "got \(DashboardToolInput.visible("a\(hidden) b"))"
        )
    }

    // MARK: - A message being written

    @Test static func aPromptShowsAtOnceOverAMessageBeingTyped() throws {
        let fixture = Fixture(nil)
        fixture.press("i")
        fixture.store.compose.setDraft("half a thought", for: "m1")
        let page = fixture.store.pageKeysRequest
        fixture.push(prompt("p1"), seen: false)
        expect(fixture.box != nil && fixture.store.navigator.promptHasKeys && fixture.store.pageKeysRequest != page, "the box shows with the keys, and no Esc")
        for character in ["1", " ", "2", "\r"] {
            fixture.wait(0.3)
            fixture.press(character, keyCode: character == "\r" ? 36 : 0)
        }
        expect(fixture.answers.isEmpty && fixture.outlined == nil, "the rest of the message answers nothing, however long it goes on")
        expect(fixture.store.composeKey(keyPress("\r", keyCode: 36)) == .ignore, "nor does a Return still on its way to the field send it")
        expect(fixture.store.compose.draft(for: "m1") == "half a thought", "the draft waits")
        fixture.wait()
        fixture.press("1")
        expect(fixture.answers.count == 1, "after a pause a number answers")
        let focus = fixture.store.compose.focusRequest
        try fixture.reply("accepted")
        expect(fixture.box == nil && fixture.area == .compose && fixture.store.compose.focusRequest != focus, "then the field has the keys again")
        expect(fixture.store.compose.draft(for: "m1") == "half a thought", "with the draft")
    }

    @Test static func thePressAfterAnAnswerDoesNotSendTheDraft() throws {
        let back = keyPress("\r", keyCode: 36)
        // The daemon's reply comes first, or the tracker drops the prompt before it.
        for replyFirst in [true, false] {
            let fixture = Fixture(nil)
            fixture.press("i")
            fixture.store.compose.setDraft("half a mess", for: "m1")
            fixture.push(prompt("p1", [formats]))
            fixture.press("j")
            fixture.press(" ")
            fixture.enter()
            if replyFirst {
                try fixture.reply("accepted")
            } else {
                fixture.push(nil, seen: false)
            }
            expect(fixture.area == .compose && fixture.answers.count == 1, "answered, and the field has the keys")
            expect(fixture.store.composeKey(keyPress("1"), isRepeat: true) == .ignore, "a held number types nothing")
            fixture.wait(0.1)
            expect(fixture.store.composeKey(back) == .ignore, "a second Return sends nothing")
            for character in ["o", "k"] {
                fixture.wait(0.3)
                expect(fixture.store.composeKey(keyPress(character)) == .type, "the message goes on")
            }
            fixture.wait(0.1)
            expect(fixture.store.composeKey(back) == .send, "and its Return sends, with no pause before it")
        }
    }

    @Test static func aKeyOnThePageWhileTheFieldHasTheKeysIsNotTheLists() {
        let fixture = Fixture(nil)
        fixture.press("i")
        fixture.push(prompt("p1"))
        // A modal is open: the field gets the keys, and the page's view the keyboard once it closes.
        fixture.push(nil)
        expect(fixture.area == .compose, "the field has the keys")
        let focus = fixture.store.compose.focusRequest
        expect(fixture.press("d") == .none && fixture.enter() == .none, "no session is deleted or opened")
        expect(fixture.store.compose.focusRequest != focus && fixture.area == .compose, "the field takes the keyboard")
        fixture.escape()
        expect(fixture.area == .sessions && fixture.enter() == .jump("m1"), "Esc leaves it")
    }

    @Test static func escLeavesABoxThatTookTheFieldsPlace() {
        let fixture = Fixture(nil)
        fixture.press("i")
        fixture.push(prompt("p1"))
        fixture.escape()
        expect(fixture.box != nil && fixture.area == .sessions, "the keys are the list's")
        fixture.press("i")
        fixture.push(nil)
        expect(fixture.area == .sessions, "and entered from there, they return there")
    }

    @Test static func theFieldThatWentTakesNoKeysFromTheBox() {
        let fixture = Fixture(nil)
        fixture.press("i")
        fixture.push(prompt("p1"))
        expect(!fixture.store.composeFocusChanged(false) && fixture.store.navigator.promptHasKeys, "the field that was removed lost the keyboard to the box")
    }

    @Test static func aHeldSendsTextWaitsUnderTheBox() {
        let fixture = Fixture(nil)
        fixture.press("i")
        fixture.store.compose.setDraft("go on", for: "m1")
        fixture.store.send()
        fixture.push(prompt("p1"))
        fixture.store.compose.finish(sessionID: "m1", result: .success(SessionSendPayload(sessionID: "m1", delivery: "", reason: "a dialog is open")))
        expect(fixture.box != nil && fixture.store.navigator.promptHasKeys, "the box stands")
        fixture.push(nil)
        expect(fixture.box == nil && fixture.area == .compose && fixture.store.compose.draft(for: "m1") == "go on", "the text returns when the prompt goes")
    }

    @Test static func anUnfocusedDraftGivesWayAtOnce() {
        let fixture = Fixture(nil)
        fixture.store.compose.setDraft("later", for: "m1")
        fixture.push(prompt("p1"))
        expect(fixture.box != nil && fixture.store.compose.draft(for: "m1") == "later", "the box shows, the draft kept")
    }

    // MARK: - The reply

    @Test static func anAcceptedAnswerReturnsTheFieldAndLogsIt() throws {
        let fixture = Fixture(prompt("p1", [storage, formats]))
        fixture.press("i")
        fixture.press("1")
        fixture.press("2")
        fixture.enter()
        expect(fixture.box?.isSending == true, "the box is disabled while the answer is out")
        fixture.press("h")
        fixture.press("3")
        fixture.enter()
        expect(fixture.answers.count == 1 && fixture.box?.position == "2 of 2", "and takes no second answer")
        try fixture.reply("accepted")
        expect(fixture.box == nil && fixture.area == .sessions, "the field is back")
        expect(fixture.bubbles == ["Storage: Project folder  \nFormats: JSON"], "header and picks, one line each, got \(fixture.bubbles)")
        fixture.push(prompt("p1", [storage, formats]))
        expect(fixture.box == nil, "the same id stays hidden")
        fixture.push(prompt("p2"))
        expect(fixture.box?.promptID == "p2" && fixture.box?.isSending == false, "a new one shows")
    }

    @Test static func aRefusedAnswerSaysWhyAndKeepsThePicks() throws {
        let fixture = Fixture(prompt("p1", [formats]))
        fixture.press("i")
        fixture.press("1")
        fixture.enter()
        try fixture.reply("", reason: "the hook is gone")
        let box = try #require(fixture.box)
        try expect(box.refusal?.text == "Held: the hook is gone" && box.rows.at(0).ticked == true && !box.isSending, "got \(box)")
        expect(fixture.bubbles.isEmpty, "nothing is logged")
        fixture.press("2")
        expect(fixture.box?.refusal == nil, "the next action clears the reason")
        fixture.enter()
        fixture.store.receivePromptAnswer(sessionID: "m1", promptID: "p1", result: .failure(TestFailure("no daemon")))
        expect(fixture.box?.refusal?.statusKind == .blocked && fixture.box?.refusal?.text.hasPrefix("Not sent: ") == true, "an error reads as a failed send")
    }

    @Test static func aRefusalForAPromptThatIsGoneIsSaidAboveTheField() throws {
        let fixture = Fixture()
        fixture.press("i")
        fixture.press("1")
        fixture.push(nil)
        try fixture.reply("", reason: "no such prompt")
        expect(fixture.store.compose.status?.outcome.text == "Held: no such prompt" && fixture.store.compose.status?.standsAlone == true, "got \(String(describing: fixture.store.compose.status))")
    }

    @Test static func oneAnswerAtATimeForASession() {
        let fixture = Fixture()
        fixture.press("i")
        fixture.press("1")
        fixture.push(prompt("p2"))
        expect(fixture.box?.isSending == true, "the new prompt waits for the reply")
        fixture.press("i")
        fixture.press("1")
        expect(fixture.answers.count == 1, "and takes nothing until then")
    }

    // MARK: - The prompt going and coming

    @Test static func aPromptAnsweredElsewhereReturnsTheField() {
        let typing = Fixture()
        typing.press("i")
        typing.press("3")
        var page = typing.store.pageKeysRequest
        typing.push(nil, seen: false)
        expect(typing.box == nil && typing.area == .compose && typing.store.pageKeysRequest == page, "the field takes the keyboard the text row had")
        expect(typing.store.compose.status?.outcome == .promptGone(textKept: false), "and says the prompt is gone, so the next key is typed")

        let choosing = Fixture()
        choosing.press("i")
        page = choosing.store.pageKeysRequest
        choosing.push(nil)
        expect(choosing.box == nil && choosing.area == .sessions && choosing.store.pageKeysRequest != page, "from the rows alone, the keys go back to the page")
    }

    @Test static func aNewPromptStartsCleanAndReleasesTheKeys() throws {
        let fixture = Fixture(prompt("p1", [formats]))
        fixture.press("i")
        fixture.press("1")
        fixture.push(prompt("p2", [formats]))
        try expect(fixture.box?.rows.at(0).ticked == false && fixture.outlined == nil, "nothing carried over")
        expect(!fixture.store.navigator.promptHasKeys, "a number meant for the old one answers nothing")
    }

    @Test static func theSameIdKeepsPicksOutlineAndText() throws {
        let fixture = Fixture(prompt("p1", [formats]))
        fixture.press("i")
        fixture.press("2")
        fixture.press("4")
        fixture.store.setPromptText("YAML", sessionID: "m1")
        fixture.push(prompt("p1", [formats]))
        try expect(fixture.box?.rows.at(1).ticked == true && fixture.box?.typed == "YAML" && fixture.box?.isEditingText == true && fixture.outlined == 4, "got \(String(describing: fixture.box))")
    }

    @Test static func switchingSessionsKeepsEachOnesState() throws {
        let fixture = Fixture(prompt("p1", [formats]))
        fixture.press("i")
        fixture.press("2")
        fixture.store.navigator.select("m2")
        expect(fixture.box == nil && !fixture.store.navigator.promptHasKeys, "m2 has its field")
        fixture.sync(visible: false)
        fixture.sync()
        fixture.store.navigator.select("m1")
        try expect(fixture.box?.rows.at(1).ticked == true, "m1's ticks are still there")
    }

    // MARK: - A plan

    nonisolated private static let plan = PendingPrompt(id: "p1", kind: PendingPrompt.planKind, askedAt: t0, plan: "# Add a search flag\n\n1. Parse it.")

    @Test static func aPlanShowsItsTextOverThreeRows() throws {
        let fixture = Fixture(plan)
        let box = try #require(fixture.box)
        expect(box.tag == "Plan" && box.plan.map(\.text).joined() == plan.plan && box.position == nil, "got \(box)")
        expect(box.rows.map(\.label) == ["Approve", "Reject", "Reject and say what to change..."], "got \(box.rows.map(\.label))")
        expect(fixture.outlined == nil, "nothing is outlined")
        fixture.press("i")
        fixture.enter()
        expect(fixture.answers.isEmpty, "a stray Return does nothing")
    }

    @Test(arguments: [("1", true), ("2", false)])
    static func aPlanIsApprovedOrRejectedByItsRow(_ number: String, _ approve: Bool) throws {
        let fixture = Fixture(plan)
        fixture.press("i")
        fixture.press(number)
        try expect(fixture.answers.at(0).request == ServeMutationRequests.promptDecision(sessionID: "m1", promptID: "p1", approve: approve), "got \(fixture.answers)")
        try fixture.reply("accepted")
        expect(fixture.box == nil && fixture.bubbles == [approve ? "Plan approved" : "Plan rejected"], "got \(fixture.bubbles)")
    }

    @Test static func textCanOnlyRejectAPlan() throws {
        let fixture = Fixture(plan)
        fixture.press("i")
        fixture.press("3")
        fixture.textReturn()
        expect(fixture.answers.isEmpty, "blank text sends nothing")
        fixture.store.setPromptText("yes, approve", sessionID: "m1")
        fixture.textReturn()
        try expect(
            fixture.answers.at(0).request == ServeMutationRequests.promptDecision(sessionID: "m1", promptID: "p1", approve: false, message: "yes, approve"),
            "whatever the words say, got \(fixture.answers)"
        )
        try fixture.reply("accepted")
        expect(fixture.bubbles == ["Plan rejected: yes, approve"], "got \(fixture.bubbles)")
    }

    @Test static func approvingAfterTypingSendsNoMessage() throws {
        let fixture = Fixture(plan)
        fixture.press("i")
        fixture.press("3")
        fixture.store.setPromptText("half a reason", sessionID: "m1")
        _ = fixture.store.promptTextKey(keyPress("\u{1b}", keyCode: 53), sessionID: "m1")
        fixture.press("1")
        try expect(fixture.answers.at(0).request == ServeMutationRequests.promptDecision(sessionID: "m1", promptID: "p1", approve: true), "got \(fixture.answers)")
    }

    // MARK: - Only the terminal can answer

    @Test static func aPromptTheAppCannotAnswerOffersTheTerminal() throws {
        let fixture = Fixture(PendingPrompt(id: "p1", askedAt: t0, answerable: false, reason: "too large to show"))
        let box = try #require(fixture.box)
        expect(box.detail == "too large to show" && box.rows.map(\.label) == ["Open Terminal"], "got \(box)")
        fixture.press("i")
        expect(fixture.enter() == .none, "nothing is outlined")
        expect(fixture.press("1") == .jump("m1"), "1 jumps to the session")
        expect(fixture.click(0) == .jump("m1"), "as a click does")
        expect(fixture.answers.isEmpty, "and nothing is answered")
    }
}
