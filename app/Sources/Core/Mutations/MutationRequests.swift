import Foundation

/// How long the app waits for a mutation's reply before giving up on the socket.
public enum ServeMutationTimeout {
    /// Every mutation but `tui`: the daemon bounds one at 30 s.
    public static let standard: TimeInterval = 35
    /// The daemon bounds the `tui` mutation at 60 s: the launcher's stop and the wait for the TUI's inbox can pass
    /// the usual 30. Keep this equal to that bound plus a margin (`internal/serve/mutations.go`).
    public static let tuiBackendBound: TimeInterval = 60
    /// The wait for the `tui` mutation's reply: the daemon's bound with a 10 s margin.
    public static let tui: TimeInterval = tuiBackendBound + 10

    public static func seconds(forMethod method: String) -> TimeInterval {
        method == "tui" ? tui : standard
    }
}

public struct ServeMutationRequest: Equatable {
    public let method: String
    public let data: [String: String]
    /// List-valued fields, such as a reorder's project IDs, sent as JSON arrays.
    public let lists: [String: [String]]
    /// Switch fields, sent as JSON booleans.
    public let flags: [String: Bool]
    /// Whole-number fields, sent as JSON numbers, such as the session health limit.
    public let numbers: [String: Int]
    /// Text fields sent exactly as given, with no trimming: a document's text keeps its leading and trailing whitespace.
    public let verbatim: [String: String]
    /// `prompt.answer`'s answers, one per question, sent exactly as given: a label must match the prompt's own.
    public let answers: [PromptQuestionAnswer]

    public init(
        method: String,
        data: [String: String] = [:],
        lists: [String: [String]] = [:],
        flags: [String: Bool] = [:],
        numbers: [String: Int] = [:],
        verbatim: [String: String] = [:],
        answers: [PromptQuestionAnswer] = []
    ) {
        self.method = method
        self.data = data.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var normalizedLists = lists.mapValues { $0.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } }
        // A file name may end in whitespace; file-picker paths must reach the daemon verbatim.
        normalizedLists["attach_paths"] = lists["attach_paths"]
        self.lists = normalizedLists
        self.flags = flags
        self.numbers = numbers
        self.verbatim = verbatim
        self.answers = answers
    }

    /// How long to wait for this request's reply.
    public var responseTimeout: TimeInterval {
        ServeMutationTimeout.seconds(forMethod: method)
    }

    public func jsonObject(id: String) -> [String: Any] {
        var object: [String: Any] = ["id": id, "method": method]
        var payload: [String: Any] = [:]
        for (key, value) in data {
            payload[key] = value
        }
        for (key, values) in lists {
            payload[key] = values
        }
        for (key, flag) in flags {
            payload[key] = flag
        }
        for (key, number) in numbers {
            payload[key] = number
        }
        for (key, text) in verbatim {
            payload[key] = text
        }
        if !answers.isEmpty {
            payload["answers"] = answers.map(\.jsonObject)
        }
        if !payload.isEmpty {
            object["data"] = payload
        }
        return object
    }
}

public enum ServeMutationRequestError: Error, Equatable, LocalizedError {
    case missing(String)
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .missing(let field):
            return "\(field) is required"
        case .invalid(let message):
            return message
        }
    }
}

public enum ServeMutationRequests {
    public static func delete(sessionID: String) throws -> ServeMutationRequest {
        ServeMutationRequest(method: "delete", data: ["session_id": try required("session_id", sessionID)])
    }

    public static func `continue`(sessionID: String) throws -> ServeMutationRequest {
        ServeMutationRequest(method: "continue", data: ["session_id": try required("session_id", sessionID)])
    }

    /// Switches a headless worker to its TUI; a worker that already is one is left alone. It returns to headless on its own
    /// once left idle with nobody attached.
    public static func tui(sessionID: String) throws -> ServeMutationRequest {
        ServeMutationRequest(method: "tui", data: ["session_id": try required("session_id", sessionID)])
    }

    public static func renameSession(sessionID: String, title: String) throws -> ServeMutationRequest {
        ServeMutationRequest(method: "rename", data: [
            "session_id": try required("session_id", sessionID),
            "title": try required("title", title),
        ])
    }

    /// A master's class. Workers show their master's, so the backend refuses them.
    public static func reclass(sessionID: String, to sessionClass: SessionClass) throws -> ServeMutationRequest {
        ServeMutationRequest(method: "reclass", data: [
            "session_id": try required("session_id", sessionID),
            "class": sessionClass.rawValue,
        ])
    }

    public static func recolorSession(sessionID: String, color: String) throws -> ServeMutationRequest {
        ServeMutationRequest(
            method: "recolor",
            data: [
                "scope": "session",
                "session_id": try required("session_id", sessionID),
                "color": color.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            ]
        )
    }

    public static func recolorRepo(repoIdentity: String, color: String) throws -> ServeMutationRequest {
        ServeMutationRequest(
            method: "recolor",
            data: [
                "scope": "repo",
                "repo_identity": try required("repo_identity", repoIdentity),
                "color": color.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            ]
        )
    }

    public static func agentAvailability() -> ServeMutationRequest {
        ServeMutationRequest(method: "agent_availability")
    }

    public static func setAgentEnabled(agent: String, enabled: Bool) throws -> ServeMutationRequest {
        ServeMutationRequest(method: "agent_availability.set", data: [
            "agent": try required("agent", agent),
            "enabled": enabled ? "true" : "false",
        ])
    }

    /// Persists a default model and/or reasoning effort for one agent+role
    /// pair. At least one of `model`/`reasoningEffort` must be non-empty —
    /// Settings is the sole source of a default, so there is no "clear the
    /// override" convention anymore (unlike `recolorRepo`'s repo scope): the
    /// backend rejects both fields empty rather than deleting the entry.
    public static func setRoleDefault(
        agent: String,
        role: String,
        model: String,
        reasoningEffort: String
    ) throws -> ServeMutationRequest {
        ServeMutationRequest(
            method: "role_default.set",
            data: [
                "agent": try required("agent", agent),
                "role": try required("role", role),
                "model": model,
                "reasoning_effort": reasoningEffort,
            ]
        )
    }

    public static func start(
        title: String?,
        cwd: String,
        agent: String,
        color: String,
        prompt: String?,
        model: String = "",
        reasoningEffort: String = "",
        sessionClass: SessionClass? = nil
    ) throws -> ServeMutationRequest {
        var data: [String: String] = [
            "cwd": try required("cwd", cwd),
            "agent": try required("agent", agent),
        ]
        // No class leaves the pick to the backend (Random).
        if let sessionClass {
            data["class"] = sessionClass.rawValue
        }
        // An omitted model leaves the harness's role default in place; a value
        // is sent verbatim, listed by the models topic or not.
        if let model = trimmedOrNil(model) {
            data["model"] = model
        }
        // Same as model: an omitted effort leaves the harness's own reasoning
        // default in place, listed by the reasoning_efforts topic or not.
        if let reasoningEffort = trimmedOrNil(reasoningEffort) {
            data["reasoning_effort"] = reasoningEffort
        }
        if let color = trimmedOrNil(color) {
            data["color"] = color
        }
        if let title = trimmedOrNil(title) {
            data["title"] = title
        }
        if let prompt = trimmedOrNil(prompt) {
            data["prompt"] = prompt
        }
        return ServeMutationRequest(method: "start", data: data)
    }

    public static func startShell(cwd: String, title: String?) throws -> ServeMutationRequest {
        var data: [String: String] = [
            "cwd": try required("cwd", cwd),
            "shell": "true",
        ]
        if let title = trimmedOrNil(title) {
            data["title"] = title
        }
        return ServeMutationRequest(method: "start", data: data)
    }

    /// Stops the session's running turn, as Esc in its terminal does; `includeWorkers` does the same for a master's workers.
    public static func sessionInterrupt(sessionID: String, includeWorkers: Bool) throws -> ServeMutationRequest {
        ServeMutationRequest(
            method: "session.interrupt",
            data: ["session_id": try required("session_id", sessionID)],
            flags: includeWorkers ? ["include_workers": true] : [:]
        )
    }

    /// The Battle Report's own tmux session: the reply is its route (`TmuxRoute`). The backend makes the session in `cwd` when it is not there.
    public static func dashboardTerminal(cwd: String) throws -> ServeMutationRequest {
        ServeMutationRequest(method: "dashboard.terminal", data: ["cwd": try required("cwd", cwd)])
    }

    public static func questAdd(_ payload: NewQuestSubmitPayload, sessionID: String = "") throws -> ServeMutationRequest {
        var data: [String: String] = [
            "content": try required("content", payload.content),
        ]
        if let projectID = trimmedOrNil(payload.projectID) {
            data["project_id"] = projectID
        }
        if let projectPath = trimmedOrNil(payload.projectPath) {
            data["project_path"] = projectPath
        }
        if let projectName = trimmedOrNil(payload.projectName) {
            data["project_name"] = projectName
        }
        if let sessionID = trimmedOrNil(sessionID) {
            data["session_id"] = sessionID
        }
        return ServeMutationRequest(method: "quest.add", data: data, lists: attachmentLists(payload))
    }

    public static func questEdit(questID: String, payload: NewQuestSubmitPayload) throws -> ServeMutationRequest {
        var data = [
            "quest_id": try required("quest_id", questID),
            "content": try required("content", payload.content),
        ]
        // An absent field leaves the quest's tags as they were; an empty one clears them.
        var lists = attachmentLists(payload)
        if let types = payload.types {
            lists["types"] = types
        }
        if let size = payload.size {
            data["size"] = size
        }
        guard payload.projectChanged else {
            return ServeMutationRequest(method: "quest.edit", data: data, lists: lists)
        }
        data["project_changed"] = "true"
        data["project_id"] = payload.projectID
        data["project_path"] = payload.projectPath
        data["project_name"] = payload.projectName
        return ServeMutationRequest(method: "quest.edit", data: data, lists: lists)
    }

    private static func attachmentLists(_ payload: NewQuestSubmitPayload) -> [String: [String]] {
        var lists: [String: [String]] = [:]
        if !payload.attachPaths.isEmpty { lists["attach_paths"] = payload.attachPaths }
        if !payload.detachIDs.isEmpty { lists["detach_ids"] = payload.detachIDs }
        return lists
    }

    public static func questDetachAttachment(questID: String, attachmentID: String) throws -> ServeMutationRequest {
        ServeMutationRequest(method: "quest.edit", data: ["quest_id": try required("quest_id", questID)],
                             lists: ["detach_ids": [try required("attachment_id", attachmentID)]])
    }

    public static func questDelete(questID: String) throws -> ServeMutationRequest {
        ServeMutationRequest(method: "quest.delete", data: ["quest_id": try required("quest_id", questID)])
    }

    public static func artifactDelete(id: String) throws -> ServeMutationRequest {
        ServeMutationRequest(method: "artifact.delete", data: ["id": try required("id", id)])
    }

    /// Adds a folder as a project, or returns the project it already is. A nil or blank name or color adds none;
    /// the backend applies a given one to the project either way.
    public static func projectAdd(path: String, name: String? = nil, color: String? = nil) throws -> ServeMutationRequest {
        var data: [String: String] = ["path": try required("path", path)]
        if let name = trimmedOrNil(name) {
            data["name"] = name
        }
        if let color = trimmedOrNil(color) {
            data["color"] = color.lowercased()
        }
        return ServeMutationRequest(method: "project.add", data: data)
    }

    /// Renames and/or recolors a project. A nil name or color leaves it unchanged; an empty one clears the override
    /// (the name reverts to the folder's, the color to none), so an empty string is sent and a nil is omitted.
    public static func projectUpdate(projectID: String, name: String? = nil, color: String? = nil) throws -> ServeMutationRequest {
        var data: [String: String] = ["project_id": try required("project_id", projectID)]
        if let name {
            data["name"] = name
        }
        if let color {
            data["color"] = color.lowercased()
        }
        return ServeMutationRequest(method: "project.update", data: data)
    }

    /// The projects in the order given. The backend keeps any project left out after them, in its current order.
    public static func projectReorder(projectIDs: [String]) throws -> ServeMutationRequest {
        let ids = try projectIDs.map { try required("project_ids", $0) }
        guard !ids.isEmpty else {
            throw ServeMutationRequestError.missing("project_ids")
        }
        return ServeMutationRequest(method: "project.reorder", lists: ["project_ids": ids])
    }

    /// Deletes a project from the user's view: the backend hides it and forgets its name, order and color. It
    /// refuses a project the tracker does not list, and one with a session running.
    public static func projectDelete(projectID: String) throws -> ServeMutationRequest {
        ServeMutationRequest(method: "project.delete", data: ["project_id": try required("project_id", projectID)])
    }

    /// Sends the user's own message to a managed agent session, master or worker, without attaching: `session.send`. The text goes as
    /// typed (surrounding whitespace trimmed, line breaks inside kept). The daemon refuses an empty text, an unknown session and one
    /// that is not running; a screen that is not at its prompt is a reply that says so, not an error.
    public static func sessionSend(sessionID: String, text: String) throws -> ServeMutationRequest {
        ServeMutationRequest(method: "session.send", data: ["session_id": try required("session_id", sessionID), "text": try required("text", text)])
    }

    /// Answers the prompt a master is blocked on: `prompt.answer`, with one answer per question in the prompt's order. A prompt
    /// that is gone or already answered is a reply that says so (`PromptAnswerPayload`), not an error.
    public static func promptAnswer(sessionID: String, promptID: String, answers: [PromptQuestionAnswer]) throws -> ServeMutationRequest {
        ServeMutationRequest(method: "prompt.answer", data: ["session_id": try required("session_id", sessionID), "prompt_id": try required("prompt_id", promptID)], answers: answers)
    }

    /// Approves or rejects the plan or the tool call a master is waiting on: `prompt.answer` with a decision. A rejection may say why.
    public static func promptDecision(sessionID: String, promptID: String, approve: Bool, message: String = "") throws -> ServeMutationRequest {
        ServeMutationRequest(
            method: "prompt.answer",
            data: ["session_id": try required("session_id", sessionID), "prompt_id": try required("prompt_id", promptID), "decision": approve ? "approve" : "reject"],
            verbatim: approve || message.isEmpty ? [:] : ["message": message]
        )
    }

    /// Asks the daemon to read Claude's plan usage from the account: `usage.refresh`. The figures come with the next snapshot; a read
    /// that failed is an error reply that says why.
    public static func usageRefresh() -> ServeMutationRequest {
        ServeMutationRequest(method: "usage.refresh")
    }

    /// Opens one audience's instructions in an editor window of the attached session, which may be in any project. A nil
    /// `projectID` edits the general instructions; a project's must name one. The backend refuses a project the tracker does
    /// not list, an unknown audience and a session it does not know.
    public static func instructionsEdit(audience: String, projectID: String?, sessionID: String) throws -> ServeMutationRequest {
        var data = ["audience": try required("audience", audience)]
        if let projectID {
            data["project_id"] = try required("project_id", projectID)
        }
        data["session_id"] = try required("session_id", sessionID)
        return ServeMutationRequest(method: "instructions.edit", data: data)
    }

    /// Reads one slot's text, its rev and whether the text is the built-in default. A nil `projectID` reads the general slot.
    public static func instructionsRead(audience: String, projectID: String?) throws -> ServeMutationRequest {
        var data = ["audience": try required("audience", audience)]
        if let projectID {
            data["project_id"] = try required("project_id", projectID)
        }
        return ServeMutationRequest(method: "instructions.read", data: data)
    }

    /// Saves one slot's text if its file still has `baseRev`, the rev the text was read at ("" when it had no file). The text
    /// is sent as typed; the backend refuses a changed file with the `instructions_conflict` code, and text over 8 KiB or with
    /// control characters.
    public static func instructionsWrite(audience: String, projectID: String?, text: String, baseRev: String) throws -> ServeMutationRequest {
        var data = ["audience": try required("audience", audience)]
        if let projectID {
            data["project_id"] = try required("project_id", projectID)
        }
        return ServeMutationRequest(method: "instructions.write", data: data, verbatim: ["text": text, "base_rev": baseRev])
    }

    /// Removes one audience's saved instructions file: a general master or worker slot returns to its default, any other slot
    /// becomes empty. A nil `projectID` resets the general slot.
    public static func instructionsReset(audience: String, projectID: String?) throws -> ServeMutationRequest {
        var data = ["audience": try required("audience", audience)]
        if let projectID {
            data["project_id"] = try required("project_id", projectID)
        }
        return ServeMutationRequest(method: "instructions.reset", data: data)
    }

    /// The session health settings: the hand-off limit in tokens (the size of one full context) and the budget in full
    /// contexts, either alone or both. The backend refuses a limit that is not positive and a budget outside
    /// `HealthBudgetSetting.range`, and so does this; a request that sets neither is refused too.
    public static func healthSettings(contextLimitTokens: Int? = nil, budgetContexts: Int? = nil) throws -> ServeMutationRequest {
        var numbers: [String: Int] = [:]
        if let contextLimitTokens {
            guard contextLimitTokens > 0 else {
                throw ServeMutationRequestError.invalid("The health limit must be positive")
            }
            numbers["context_limit_tokens"] = contextLimitTokens
        }
        if let budgetContexts {
            guard HealthBudgetSetting.range.contains(budgetContexts) else {
                throw ServeMutationRequestError.invalid(
                    "The health budget must be from \(HealthBudgetSetting.range.lowerBound) to \(HealthBudgetSetting.range.upperBound) contexts"
                )
            }
            numbers["budget_contexts"] = budgetContexts
        }
        guard !numbers.isEmpty else {
            throw ServeMutationRequestError.invalid("Health settings need a limit or a budget")
        }
        return ServeMutationRequest(method: "health.settings", numbers: numbers)
    }

    public static func startFromQuests(
        _ quests: [QuestItem],
        title: String?,
        agent: String,
        color: String = ""
    ) throws -> ServeMutationRequest {
        guard let first = quests.first else {
            throw ServeMutationRequestError.missing("quest")
        }
        let projectID = try required("project_id", first.projectID)
        let path = try required("project_path", first.projectPath)
        for quest in quests where quest.projectID != projectID || trimmedOrNil(quest.projectPath) == nil {
            throw ServeMutationRequestError.invalid("selected quests must share one project")
        }
        let questIDs = try quests.map { QuestLogCopyText.argument(for: try required("quest_id", $0.id)) }.joined(separator: " ")
        let prompt = "Quest IDs: \(questIDs)\nRead them with: questmaster quest ls -- \(questIDs)"
        return try start(title: title, cwd: path, agent: agent, color: color, prompt: prompt)
    }

    private static func required(_ field: String, _ value: String) throws -> String {
        guard let clean = trimmedOrNil(value) else {
            throw ServeMutationRequestError.missing(field)
        }
        return clean
    }
}
