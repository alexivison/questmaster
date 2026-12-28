import Foundation
import Observation

/// One row of the prompt box. Its number is its place in the list, from 1.
public struct DashboardPromptRow: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        case option
        /// The user's own words.
        case text
        /// The one row of a prompt the app cannot answer.
        case openTerminal
    }

    public let index: Int
    public let kind: Kind
    public let label: String
    public let detail: String
    /// The tick of an option of a question that takes several; nil on any other row.
    public let ticked: Bool?
    /// The answer a question already has, shown when the box goes back to it.
    public let isPicked: Bool
    /// The row the outline is on. It shows while the box has the keys.
    public let isCursor: Bool

    public var id: Int { index }
    public var number: Int { index + 1 }
}

/// What the message field draws in its place while a master waits on a prompt: one question of it, or a plan or tool call to approve.
public struct DashboardPromptBox: Equatable, Sendable {
    public let sessionID: String
    public let promptID: String
    public let tag: String
    public let header: String
    /// "1 of 3" for a prompt with several questions, else nil.
    public let position: String?
    public let askedAt: Date
    public let text: String
    /// The question's description, or why the app cannot answer.
    public let detail: String
    /// A permission's tool call, in Markdown (`DashboardToolInput`). Empty for any other prompt.
    public let markdown: String
    /// A plan's source, styled by line (`DashboardPlanSource`). Empty for any other prompt.
    public let plan: [DashboardPlanRun]
    public let questionIndex: Int
    public let rows: [DashboardPromptRow]
    /// The user's own words for this question, sent or not.
    public let typed: String
    public let isEditingText: Bool
    /// The answer is out: the box takes nothing until the reply.
    public let isSending: Bool
    /// Why the last answer did not go, until the user does something.
    public let refusal: DashboardSendOutcome?
}

/// An answer the daemon took, as the Log shows it. The app's own: no conversation entry holds it, and it never says the agent has it.
public struct DashboardPromptAnswer: Equatable, Sendable, Identifiable {
    public let id: Int
    public let text: String
    public let at: Date
}

/// What a press or click in the prompt box asks of the store.
public enum DashboardPromptEffect: Equatable {
    case none
    /// Esc: the keys leave the box. The prompt stays.
    case leave
    case openTerminal
    /// The answer to this prompt ID.
    case send(String, ServeMutationRequest)
}

/// A prompt that went away with nothing sent for it: what the user had typed in its text rows, and whether one of them had the keyboard.
public struct DashboardLostPrompt: Equatable, Sendable {
    public let sessionID: String
    public let text: String
    public let wasEditing: Bool
    /// The user's own answer to it is out: it went because of them.
    public let answered: Bool
}

/// The prompts masters wait on, as the Dashboard's message field answers them: per session, the question showing, what is picked, ticked
/// and typed for each, the answer in flight and the answers that went. A prompt keeps its state while the tracker carries its id. A plan and a
/// permission are decisions, drawn as one question: Approve, Reject or the user's own words, which reject.
///
/// Not thread-safe; callers use it on the main thread.
@Observable
public final class DashboardPrompts {
    /// The most answers one session's Log holds.
    public static let maxAnswers = 8
    /// How long a box is on the page before it takes an answer, and how long the page holds back after a prompt goes from under the keys.
    public static let seenAfter: TimeInterval = 0.5

    private struct Choice: Equatable {
        /// The row the outline is on; nil until the user moves or picks.
        var cursor: Int?
        /// The option picked, for a question that takes one.
        var picked: Int?
        /// The options ticked, for a question that takes several.
        var ticked: Set<Int> = []
        var text = ""
        /// The answer of a question that takes one is the typed text.
        var sendsText = false
        var isAnswered = false

        var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private struct Entry: Equatable {
        var prompt: PendingPrompt {
            didSet {
                if prompt.plan != oldValue.plan || prompt.input != oldValue.input {
                    (markdown, plan) = Self.drawn(prompt)
                }
            }
        }
        /// A tool call's input and a plan as they are drawn, made once, not at each draw.
        private(set) var markdown: String
        private(set) var plan: [DashboardPlanRun]
        var question = 0
        var choices: [Choice]
        var refusal: DashboardSendOutcome?

        init(_ prompt: PendingPrompt) {
            self.prompt = prompt
            (markdown, plan) = Self.drawn(prompt)
            // A prompt the app cannot answer may carry no question; its one row still needs a place for the outline.
            choices = Array(repeating: Choice(), count: max(prompt.questions.count, 1))
        }

        var isPlan: Bool { prompt.kind == PendingPrompt.planKind }
        var isPermission: Bool { prompt.kind == PendingPrompt.permissionKind }
        /// Approved or rejected, not answered.
        var isDecision: Bool { isPlan || isPermission }

        private static func drawn(_ prompt: PendingPrompt) -> (String, [DashboardPlanRun]) {
            switch prompt.kind {
            case PendingPrompt.planKind: ("", DashboardPlanSource.runs(prompt.plan))
            case PendingPrompt.permissionKind: (DashboardToolInput.markdown(prompt.input), [])
            default: ("", [])
            }
        }

        /// What was typed for the prompt, a line a question.
        var typedText: String { choices.map(\.trimmedText).filter { !$0.isEmpty }.joined(separator: "\n") }

        var current: PendingPrompt.Question? {
            guard prompt.answerable else {
                return nil
            }
            if isDecision {
                return DashboardPrompts.decisionQuestion
            }
            return prompt.questions.indices.contains(question) ? prompt.questions[question] : nil
        }

        var rowCount: Int {
            guard let current else {
                return 1
            }
            return current.options.count + (current.freeText ? 1 : 0)
        }

        /// The text row's index, nil where the question takes no text.
        var textRow: Int? {
            current.flatMap { $0.freeText ? $0.options.count : nil }
        }
    }

    private struct InFlight: Equatable {
        let promptID: String
        /// The answer as the Log will show it, made from the picks as they were sent.
        let summary: String
        /// What was typed for it, which goes to the message if the answer is refused after its prompt has left.
        let typed: String
    }

    private static let decisionQuestion = PendingPrompt.Question(text: "", options: [.init(label: "Approve"), .init(label: "Reject")])

    private var entries: [String: Entry] = [:]
    private var inFlight: [String: InFlight] = [:]
    private var answered: [String: [DashboardPromptAnswer]] = [:]
    /// The session whose text row has the keyboard.
    private var editingSession: String?
    /// Counts requests for the text row to take the keyboard.
    public private(set) var textFocusRequest = 0
    /// The prompt of each session that was answered: it stays hidden while the tracker still carries it.
    @ObservationIgnored private var hidden: [String: String] = [:]
    @ObservationIgnored private var answerSerial = 0

    public init() {}

    /// The tracker's latest sessions. A master's question keeps its state under the same id and starts clean under a new one; a prompt that is
    /// gone, of a kind this app does not know, or on a session that is no master shows nothing.
    @discardableResult
    public func sync(_ sessions: [TrackerSession]) -> [DashboardLostPrompt] {
        var lost: [DashboardLostPrompt] = []
        var next: [String: Entry] = [:]
        for session in sessions where SessionRoleKind(role: session.role) == .master {
            guard let prompt = session.pendingPrompt, Self.canShow(prompt), hidden[session.id] != prompt.id else {
                continue
            }
            if var entry = entries[session.id], Self.isSame(entry.prompt, prompt) {
                entry.prompt = prompt
                next[session.id] = entry
            } else {
                next[session.id] = Entry(prompt)
            }
        }
        for (sessionID, entry) in entries where !(next[sessionID].map { Self.isSame($0.prompt, entry.prompt) } ?? false) {
            // An answer in flight holds what was typed for it.
            let answered = inFlight[sessionID]?.promptID == entry.prompt.id
            lost.append(DashboardLostPrompt(
                sessionID: sessionID, text: answered ? "" : entry.typedText, wasEditing: editingSession == sessionID, answered: answered
            ))
        }
        if let editing = editingSession, lost.contains(where: { $0.sessionID == editing }) || next[editing]?.textRow == nil {
            editingSession = nil
        }
        if next != entries {
            entries = next
        }
        let listed = Set(sessions.map(\.id))
        hidden = hidden.filter { listed.contains($0.key) }
        if inFlight.contains(where: { !listed.contains($0.key) }) {
            inFlight = inFlight.filter { listed.contains($0.key) }
        }
        if answered.contains(where: { !listed.contains($0.key) }) {
            answered = answered.filter { listed.contains($0.key) }
        }
        return lost
    }

    private static func isSame(_ held: PendingPrompt, _ prompt: PendingPrompt) -> Bool {
        held.id == prompt.id && held.questions.count == prompt.questions.count
    }

    /// Whether the box knows the prompt's kind and has what to show of it.
    private static func canShow(_ prompt: PendingPrompt) -> Bool {
        switch prompt.kind {
        case PendingPrompt.questionKind: !prompt.answerable || !prompt.questions.isEmpty
        case PendingPrompt.planKind: !prompt.answerable || !prompt.plan.isEmpty
        case PendingPrompt.permissionKind: !prompt.answerable || !prompt.tool.isEmpty && !prompt.input.isEmpty
        default: false
        }
    }

    /// The answers of `sessionID` that went, oldest first.
    public func answers(for sessionID: String) -> [DashboardPromptAnswer] {
        answered[sessionID] ?? []
    }

    public func isEditingText(_ sessionID: String) -> Bool {
        editingSession == sessionID
    }

    public func box(for sessionID: String) -> DashboardPromptBox? {
        guard let entry = entries[sessionID] else {
            return nil
        }
        let prompt = entry.prompt
        let question = entry.current
        let choice = entry.choices[entry.question]
        var rows: [DashboardPromptRow] = []
        if let question {
            rows = question.options.enumerated().map { index, option in
                DashboardPromptRow(
                    index: index, kind: .option, label: option.label, detail: option.description,
                    ticked: question.multi ? choice.ticked.contains(index) : nil,
                    isPicked: !question.multi && choice.picked == index, isCursor: choice.cursor == index
                )
            }
            if question.freeText {
                let index = question.options.count
                rows.append(DashboardPromptRow(
                    index: index, kind: .text, label: Self.textRowLabel(entry), detail: "", ticked: nil,
                    isPicked: choice.sendsText, isCursor: choice.cursor == index
                ))
            }
        } else {
            rows = [DashboardPromptRow(index: 0, kind: .openTerminal, label: "Open Terminal", detail: "", ticked: nil, isPicked: false, isCursor: choice.cursor == 0)]
        }
        return DashboardPromptBox(
            sessionID: sessionID, promptID: prompt.id, tag: entry.isPlan ? "Plan" : entry.isPermission ? "Permission" : "Question",
            header: entry.isPlan ? "Ready to build" : entry.isPermission ? DashboardToolInput.visible(prompt.tool) : question?.header ?? "",
            position: question != nil && prompt.questions.count > 1 ? "\(entry.question + 1) of \(prompt.questions.count)" : nil,
            askedAt: prompt.askedAt,
            text: question?.text ?? "",
            detail: prompt.answerable ? question?.description ?? "" : prompt.reason,
            markdown: prompt.answerable ? entry.markdown : "",
            plan: prompt.answerable ? entry.plan : [],
            questionIndex: entry.question,
            rows: rows,
            typed: choice.text,
            isEditingText: editingSession == sessionID,
            isSending: inFlight[sessionID] != nil,
            refusal: entry.refusal
        )
    }

    private static func textRowLabel(_ entry: Entry) -> String {
        if entry.isPlan {
            return "Reject and say what to change..."
        }
        return entry.isPermission ? "Reject and say why..." : "Something else..."
    }

    // MARK: - Keys and clicks

    /// Whether the press picks, ticks or sends, rather than moves.
    static func answers(_ press: Keymap.KeyPress) -> Bool {
        Keymap.matches(press, .pickChoice) || Keymap.matches(press, .toggleMark) || Keymap.matches(press, .submit)
    }

    /// Picking moves on at once, and the next question's rows land where the last one's were, so one gesture must act once: a key held down
    /// (`isRepeat`) picks, ticks and submits nothing, and neither does the second click of a double click (`click(on:count:_:)`).
    ///
    /// A press while the box has the keys. While the text row has the keyboard only Esc reaches here as a command: any other press is on its
    /// way to the field, and must not pick a row.
    public func handle(_ press: Keymap.KeyPress, isRepeat: Bool = false, for sessionID: String) -> DashboardPromptEffect {
        guard let entry = entries[sessionID] else {
            return .none
        }
        if Keymap.matches(press, .cancel) {
            if editingSession == sessionID {
                editingSession = nil
                return .none
            }
            return .leave
        }
        guard editingSession != sessionID, inFlight[sessionID] == nil else {
            return .none
        }
        if isRepeat, Self.answers(press) {
            return .none
        }
        let cursor = entry.choices[entry.question].cursor
        if Keymap.matches(press, .pickChoice), let number = press.character.flatMap(Int.init) {
            return act(on: number - 1, sessionID)
        }
        if Keymap.matches(press, .moveDown) {
            move(to: cursor.map { $0 + 1 } ?? 0, sessionID)
        } else if Keymap.matches(press, .moveUp) {
            move(to: cursor.map { $0 - 1 } ?? 0, sessionID)
        } else if Keymap.matches(press, .cycleLeft) {
            step(by: -1, sessionID)
        } else if Keymap.matches(press, .cycleRight) {
            step(by: 1, sessionID)
        } else if Keymap.matches(press, .composeMessage) {
            beginText(sessionID)
        } else if Keymap.matches(press, .toggleMark), entry.current?.multi == true, let cursor {
            return act(on: cursor, sessionID)
        } else if Keymap.matches(press, .submit), let cursor {
            return submit(at: cursor, sessionID)
        }
        return .none
    }

    /// A click on a row; `count` is its place in a run of clicks, and only the first acts.
    public func click(on index: Int, count: Int, _ sessionID: String) -> DashboardPromptEffect {
        count > 1 ? .none : act(on: index, sessionID)
    }

    /// A row picked by its number, Space where several go, Return where one does, or a click: an option is picked (ticked or unticked where several go), the text row takes the keyboard.
    private func act(on index: Int, _ sessionID: String) -> DashboardPromptEffect {
        guard var entry = entries[sessionID], inFlight[sessionID] == nil, (0..<entry.rowCount).contains(index) else {
            return .none
        }
        if index == entry.textRow {
            beginText(sessionID)
            return .none
        }
        editingSession = nil
        entry.refusal = nil
        entry.choices[entry.question].cursor = index
        guard let question = entry.current else {
            entries[sessionID] = entry
            return .openTerminal
        }
        if question.multi {
            entry.choices[entry.question].ticked.formSymmetricDifference([index])
            if entry.choices[entry.question].ticked.isEmpty, entry.choices[entry.question].trimmedText.isEmpty {
                entry.choices[entry.question].isAnswered = false
            }
            entries[sessionID] = entry
            return .none
        }
        entry.choices[entry.question].picked = index
        entry.choices[entry.question].sendsText = false
        entry.choices[entry.question].isAnswered = true
        entries[sessionID] = entry
        return advance(sessionID)
    }

    /// The text row takes the keyboard. `takesFocus` is false when its field already has it, by a click, whose caret stays where it landed.
    public func beginText(_ sessionID: String, takesFocus: Bool = true) {
        guard var entry = entries[sessionID], inFlight[sessionID] == nil, let row = entry.textRow, editingSession != sessionID else {
            return
        }
        entry.choices[entry.question].cursor = row
        entry.refusal = nil
        entries[sessionID] = entry
        editingSession = sessionID
        if takesFocus {
            textFocusRequest &+= 1
        }
    }

    /// No field is left to type in: the shown session changed, or the box lost the keys. A field that is removed does not say so itself.
    func endEditing(unlessShown shownID: String?) {
        if let editingSession, editingSession != shownID {
            self.editingSession = nil
        }
    }

    /// The text row lost the keyboard.
    public func endText(_ sessionID: String) {
        if editingSession == sessionID {
            editingSession = nil
        }
    }

    public func setText(_ text: String, _ sessionID: String) {
        guard var entry = entries[sessionID], text != entry.choices[entry.question].text else {
            return
        }
        entry.choices[entry.question].text = text
        entry.refusal = nil
        if entry.choices[entry.question].trimmedText.isEmpty {
            if entry.choices[entry.question].sendsText {
                entry.choices[entry.question].sendsText = false
                entry.choices[entry.question].isAnswered = false
            }
            if entry.choices[entry.question].ticked.isEmpty, entry.current?.multi == true {
                entry.choices[entry.question].isAnswered = false
            }
        }
        entries[sessionID] = entry
    }

    /// Return in the text row: blank text does nothing.
    public func submitText(_ sessionID: String) -> DashboardPromptEffect {
        guard var entry = entries[sessionID], inFlight[sessionID] == nil, let question = entry.current,
              !entry.choices[entry.question].trimmedText.isEmpty else {
            return .none
        }
        if !question.multi {
            entry.choices[entry.question].sendsText = true
            entry.choices[entry.question].picked = nil
        }
        entry.choices[entry.question].isAnswered = true
        entry.refusal = nil
        entries[sessionID] = entry
        editingSession = nil
        return advance(sessionID)
    }

    /// Return on the outlined row.
    private func submit(at cursor: Int, _ sessionID: String) -> DashboardPromptEffect {
        guard var entry = entries[sessionID], let question = entry.current, question.multi else {
            return act(on: cursor, sessionID)
        }
        let choice = entry.choices[entry.question]
        if cursor == entry.textRow, choice.trimmedText.isEmpty {
            beginText(sessionID)
            return .none
        }
        guard !choice.ticked.isEmpty || !choice.trimmedText.isEmpty else {
            return .none
        }
        entry.choices[entry.question].isAnswered = true
        entry.refusal = nil
        entries[sessionID] = entry
        return advance(sessionID)
    }

    private func move(to index: Int, _ sessionID: String) {
        guard var entry = entries[sessionID] else {
            return
        }
        entry.choices[entry.question].cursor = min(max(index, 0), entry.rowCount - 1)
        entries[sessionID] = entry
    }

    /// `h` goes back a question; `l` goes forward over one that has its answer.
    private func step(by delta: Int, _ sessionID: String) {
        guard var entry = entries[sessionID] else {
            return
        }
        let next = entry.question + delta
        guard entry.prompt.questions.indices.contains(next), delta < 0 || entry.choices[entry.question].isAnswered else {
            return
        }
        entry.question = next
        entry.refusal = nil
        entries[sessionID] = entry
    }

    /// The question showing has its answer: on to the next one, and after the last all of them go together.
    private func advance(_ sessionID: String) -> DashboardPromptEffect {
        guard var entry = entries[sessionID] else {
            return .none
        }
        let next = entry.question + 1
        if next < entry.prompt.questions.count {
            entry.question = next
        } else if let missing = entry.choices.firstIndex(where: { !$0.isAnswered }) {
            entry.question = missing
        } else {
            return send(sessionID)
        }
        entries[sessionID] = entry
        return .none
    }

    private func send(_ sessionID: String) -> DashboardPromptEffect {
        guard let entry = entries[sessionID], inFlight[sessionID] == nil,
              let answer = entry.isDecision ? Self.decision(entry, sessionID) : Self.answers(entry, sessionID) else {
            return .none
        }
        inFlight[sessionID] = InFlight(promptID: entry.prompt.id, summary: answer.summary, typed: entry.typedText)
        return .send(entry.prompt.id, answer.request)
    }

    /// A plan's or a permission's decision: only picking Approve approves. The user's own words reject, and go as the reason.
    private static func decision(_ entry: Entry, _ sessionID: String) -> (request: ServeMutationRequest, summary: String)? {
        let choice = entry.choices[0]
        let message = choice.sendsText ? choice.trimmedText : ""
        let approve = !choice.sendsText && choice.picked == 0
        guard approve || choice.picked == 1 || !message.isEmpty,
              let request = try? ServeMutationRequests.promptDecision(sessionID: sessionID, promptID: entry.prompt.id, approve: approve, message: message) else {
            return nil
        }
        let verdict = "\(entry.isPlan ? "Plan" : "Permission") \(approve ? "approved" : "rejected")"
        guard entry.isPermission else {
            return (request, message.isEmpty ? verdict : "\(verdict): \(message)")
        }
        // The tool's name as code: Markdown would read underscores in it.
        let call = "\(verdict): `\(DashboardToolInput.visible(entry.prompt.tool))`"
        return (request, message.isEmpty ? call : "\(call)  \n\(message)")
    }

    private static func answers(_ entry: Entry, _ sessionID: String) -> (request: ServeMutationRequest, summary: String)? {
        let pairs = zip(entry.prompt.questions, entry.choices).map { question, choice -> (PendingPrompt.Question, PromptQuestionAnswer) in
            if question.multi {
                let selected = choice.ticked.sorted().filter(question.options.indices.contains).map { question.options[$0].label }
                return (question, PromptQuestionAnswer(selected: selected, text: choice.trimmedText))
            }
            if choice.sendsText {
                return (question, PromptQuestionAnswer(text: choice.trimmedText))
            }
            let selected = choice.picked.flatMap { question.options.indices.contains($0) ? question.options[$0].label : nil }
            return (question, PromptQuestionAnswer(selected: selected.map { [$0] } ?? []))
        }
        guard let request = try? ServeMutationRequests.promptAnswer(sessionID: sessionID, promptID: entry.prompt.id, answers: pairs.map(\.1)) else {
            return nil
        }
        let lines = pairs.map { question, answer in
            let picks = (answer.selected + [answer.text]).filter { !$0.isEmpty }.joined(separator: ", ")
            return question.header.isEmpty ? picks : "\(question.header): \(picks)"
        }
        // Two spaces before a newline is Markdown's line break.
        return (request, lines.joined(separator: "  \n"))
    }

    // MARK: - The reply

    /// The daemon answered the answer to `promptID`, or its send failed. Accepted hides the prompt and puts the answer in the Log; anything
    /// else keeps the picks and says why in the box. When the prompt is already gone, returns that reason and what was typed for it, for the
    /// message.
    public func finish(
        sessionID: String, promptID: String, result: Result<PromptAnswerPayload, Error>, at date: Date
    ) -> (outcome: DashboardSendOutcome, typed: String)? {
        // A late reply or failure for an earlier prompt says nothing of the answer that is out now.
        guard inFlight[sessionID]?.promptID == promptID, let sent = inFlight.removeValue(forKey: sessionID) else {
            return nil
        }
        let outcome: DashboardSendOutcome
        switch result {
        case .success(let payload):
            switch payload.delivery {
            case "accepted": outcome = .accepted
            case "": outcome = .held(payload.reason ?? "the session did not take it")
            default: outcome = .failed("unexpected delivery \"\(payload.delivery)\"")
            }
        case .failure(let error):
            let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            outcome = .failed(text.isEmpty ? "the send failed" : text)
        }
        let isShowing = entries[sessionID]?.prompt.id == sent.promptID
        guard outcome == .accepted else {
            guard isShowing else {
                return (outcome, sent.typed)
            }
            entries[sessionID]?.refusal = outcome
            return nil
        }
        hidden[sessionID] = sent.promptID
        answerSerial &+= 1
        let answer = DashboardPromptAnswer(id: answerSerial, text: sent.summary, at: date)
        answered[sessionID] = Array((answers(for: sessionID) + [answer]).suffix(Self.maxAnswers))
        if isShowing {
            entries[sessionID] = nil
            endText(sessionID)
        }
        return nil
    }
}
