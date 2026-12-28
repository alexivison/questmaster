import Foundation

/// The prompt a master is blocked on: a tracker row's `pending_prompt`. `prompt.answer` answers it, and its terminal dialog stays usable.
public struct PendingPrompt: Decodable, Equatable, Sendable {
    public static let questionKind = "question"
    public static let planKind = "plan"
    public static let permissionKind = "permission"

    public struct Option: Decodable, Equatable, Sendable {
        public let label: String
        public let description: String

        private enum CodingKeys: String, CodingKey {
            case label, description
        }

        public init(label: String, description: String = "") {
            self.label = label
            self.description = description
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            label = try container.decode(String.self, forKey: .label)
            description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        }
    }

    public struct Question: Decodable, Equatable, Sendable {
        public let header: String
        public let text: String
        public let description: String
        /// Takes several options, and free text beside them.
        public let multi: Bool
        /// Takes an answer in the user's own words.
        public let freeText: Bool
        public let options: [Option]

        private enum CodingKeys: String, CodingKey {
            case header, text, description, multi, options
            case freeText = "free_text"
        }

        public init(header: String = "", text: String, description: String = "", multi: Bool = false, freeText: Bool = true, options: [Option] = []) {
            self.header = header
            self.text = text
            self.description = description
            self.multi = multi
            self.freeText = freeText
            self.options = options
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            header = try container.decodeIfPresent(String.self, forKey: .header) ?? ""
            text = try container.decode(String.self, forKey: .text)
            description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
            multi = try container.decode(Bool.self, forKey: .multi)
            freeText = try container.decode(Bool.self, forKey: .freeText)
            options = try container.decode([Option].self, forKey: .options)
        }
    }

    public let id: String
    public let kind: String
    public let askedAt: Date
    /// False when the app cannot answer: `reason` says why, and only the terminal can.
    public let answerable: Bool
    public let reason: String
    /// Every question of the call, answered together in this order.
    public let questions: [Question]
    /// A plan prompt's whole plan, in Markdown.
    public let plan: String
    /// A permission prompt's tool call: its name, and its whole input as indented JSON.
    public let tool: String
    public let input: String

    private enum CodingKeys: String, CodingKey {
        case id, kind, answerable, reason, questions, plan, tool, input
        case askedAt = "asked_at"
    }

    public init(id: String, kind: String = PendingPrompt.questionKind, askedAt: Date, answerable: Bool = true, reason: String = "", questions: [Question] = [], plan: String = "",
                tool: String = "", input: String = "") {
        self.id = id
        self.kind = kind
        self.askedAt = askedAt
        self.answerable = answerable
        self.reason = reason
        self.questions = questions
        self.plan = plan
        self.tool = tool
        self.input = input
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        kind = try container.decode(String.self, forKey: .kind)
        guard let asked = TrackerSession.parseInstant(try container.decode(String.self, forKey: .askedAt)) else {
            throw DecodingError.dataCorruptedError(forKey: .askedAt, in: container, debugDescription: "asked_at is not a time")
        }
        askedAt = asked
        answerable = try container.decode(Bool.self, forKey: .answerable)
        reason = try container.decodeIfPresent(String.self, forKey: .reason) ?? ""
        questions = try container.decodeIfPresent([Question].self, forKey: .questions) ?? []
        plan = try container.decodeIfPresent(String.self, forKey: .plan) ?? ""
        tool = try container.decodeIfPresent(String.self, forKey: .tool) ?? ""
        input = try container.decodeIfPresent(String.self, forKey: .input) ?? ""
    }
}

/// The answer to one question: picked option labels, the user's own words, or both where the question takes several.
public struct PromptQuestionAnswer: Equatable, Sendable {
    public var selected: [String]
    public var text: String

    public init(selected: [String] = [], text: String = "") {
        self.selected = selected
        self.text = text
    }

    var jsonObject: [String: Any] {
        var object: [String: Any] = [:]
        if !selected.isEmpty {
            object["selected"] = selected
        }
        if !text.isEmpty {
            object["text"] = text
        }
        return object
    }
}

/// The daemon's reply to `prompt.answer`. `delivery` is `accepted` (the harness's waiting hook took the answer; never that the agent
/// received it) or empty (nothing was delivered, `reason` says why).
public struct PromptAnswerPayload: Decodable, Equatable, Sendable {
    public let sessionID: String
    public let promptID: String
    public let delivery: String
    public let reason: String?

    private enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case promptID = "prompt_id"
        case delivery, reason
    }
}
