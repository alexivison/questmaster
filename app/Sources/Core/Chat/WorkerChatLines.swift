import Foundation

/// One run of text in a chat line; the view maps `style` to a font and colour.
public struct WorkerChatSegment: Equatable {
    public enum Style: Equatable {
        case name
        case normal
        case muted
        /// A worker's thinking: the meta grey like `muted`, and italic.
        case thinking
        case working
        case done
        case blocked
        /// The tag of a compaction line, "Compacting": the compacting colour the plates' pulse shares.
        case compacting
        /// The tag of a worker's mode line, "Possessed" or "Released": the colour the worker tag's TUI badge shares.
        case possession
        case rarity(WorkerChatRarity)
    }

    public let text: String
    public let style: Style

    public init(_ text: String, _ style: Style) {
        self.text = text
        self.style = style
    }
}

/// The RPG tier a bracketed tag is drawn in. Tool calls and sub-agents are common; the report's tag is rare and the orders' epic.
public enum WorkerChatRarity: Equatable {
    case common
    case rare
    case epic
}

/// What a line says, which sets how the compact view cuts it. A kind's `compactLimit` is how many lines it takes before it is
/// cut with a tail ellipsis; a kind with none is never cut.
public enum WorkerChatLineKind: Equatable, Sendable {
    /// A worker's narration (a say) and its closing message.
    case speech
    /// A worker's thinking.
    case thinking
    /// The master's message the worker received: "[Scroll] text".
    case orders
    /// A report the worker sent: "[Tidings] text".
    case report
    /// A Blocked status that says what the worker waits on: "[Blocked] reason".
    case blocked
    /// A run of tool calls: its tags and the newest call's detail.
    case cast
    /// A summon that says the sub-agent's task.
    case summon
    /// Status, sub-agent, mode, guard and compaction lines: short, and never cut.
    case uncut

    public var compactLimit: Int? {
        switch self {
        case .thinking, .cast, .summon: 1
        case .speech, .orders, .report, .blocked: 2
        case .uncut: nil
        }
    }
}

/// One feed entry: its HH:MM time, the agent whose logo it shows (unless `showsName` is off), and its text runs. `workerID` and `action` are what
/// the log filter matches, and `kind` is what the compact view cuts by; a line drawn outside the store (a fixture) leaves
/// them at their defaults.
public struct WorkerChatLine: Identifiable, Equatable {
    public let id: String
    public let time: String
    public let agent: String
    public let segments: [WorkerChatSegment]
    public let workerID: String
    public let action: WorkerLogAction
    public let kind: WorkerChatLineKind
    /// Whether the line leads with its agent's logo and the worker's name. False on a worker's own tab: every line there is that
    /// worker's, so the line shows its time and its text, and the text starts where the logo would.
    public let showsName: Bool

    public init(
        id: String,
        time: String,
        agent: String,
        segments: [WorkerChatSegment],
        workerID: String = "",
        action: WorkerLogAction = .message,
        kind: WorkerChatLineKind = .speech,
        showsName: Bool = true
    ) {
        self.id = id
        self.time = time
        self.agent = agent
        self.segments = segments
        self.workerID = workerID
        self.action = action
        self.kind = kind
        self.showsName = showsName
    }
}

extension WorkerChatLine {
    /// How many lines the line draws, or nil for all of them: in the full transcript, once the user has opened it, or when
    /// its kind is never cut.
    public func visibleLineLimit(fullTranscript: Bool, isOpened: Bool) -> Int? {
        guard !fullTranscript, !isOpened else {
            return nil
        }
        return kind.compactLimit
    }

    /// Whether a click opens or closes the line: a line the compact view can cut, and only while the view is compact. A line
    /// that fits its limit changes nothing on screen when clicked.
    public func opensOnClick(fullTranscript: Bool) -> Bool {
        !fullTranscript && kind.compactLimit != nil
    }
}

/// A run of consecutive feed lines that the Worker Log draws as one view, so the feed lays out the block that changed
/// and leaves the others as drawn. A block starts where a line's own id says so (a cut), never at a count from the
/// feed's start: an arriving entry changes only the last block, and lines leaving the head (a trim, the record cap)
/// only the blocks before the first cut still held.
public struct WorkerChatBlock: Identifiable, Equatable {
    /// The line the block starts at, or `head` for a first block that starts between two cuts, which keeps that name
    /// as its lines leave.
    public enum ID: Hashable {
        case head
        case line(String)
    }

    public let id: ID
    public let lines: [WorkerChatLine]

    /// A run with no cut in it is cut every `size` times this many lines, counted from the cut before it.
    public static let longRun = 3

    /// `lines` in order, cut at the lines whose ids are cuts (`isCut`): `size` lines to a block on average.
    public static func blocks(of lines: [WorkerChatLine], size: Int) -> [WorkerChatBlock] {
        let size = max(size, 1)
        var blocks: [WorkerChatBlock] = []
        var id = ID.head
        var run: [WorkerChatLine] = []
        for line in lines {
            if run.isEmpty {
                id = blocks.isEmpty && !isCut(line.id, size: size) ? .head : .line(line.id)
            } else if isCut(line.id, size: size) || run.count >= size * longRun {
                blocks.append(WorkerChatBlock(id: id, lines: run))
                run = []
                id = .line(line.id)
            }
            run.append(line)
        }
        if !run.isEmpty {
            blocks.append(WorkerChatBlock(id: id, lines: run))
        }
        return blocks
    }

    /// Whether a block starts at the line with this id: one id in `size`, by a hash of the id alone (the same in every
    /// run of the app).
    public static func isCut(_ id: String, size: Int) -> Bool {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in id.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        // FNV-1a alone puts the cuts of counted ids ("e41", "e42") in clumps with long gaps between; the 64-bit
        // finishing mix of MurmurHash3 spreads them.
        hash ^= hash >> 33
        hash = hash &* 0xff51_afd7_ed55_8ccd
        hash ^= hash >> 33
        hash = hash &* 0xc4ce_b9fe_1a85_ec53
        hash ^= hash >> 33
        return hash % UInt64(max(size, 1)) == 0
    }
}

/// How a compaction line reads, from the feed entry's text: `compacting` at the start; at the end `compacted` (the harness said it
/// finished), `failed` (Pi said it failed or was cancelled) or `ended` (a later event showed it was over, with no claim how it went).
public enum WorkerCompactPhase: Equatable {
    case started, compacted, failed, ended

    init?(entryText: String) {
        switch entryText {
        case "compacting": self = .started
        case "compacted": self = .compacted
        case "failed": self = .failed
        case "ended": self = .ended
        default: return nil
        }
    }
}

/// One feed entry the store keeps; `sequence` is its arrival order and gives its line a stable id.
struct WorkerChatRecord: Equatable {
    enum Kind: Equatable {
        /// A Working or Blocked status.
        case status(WorkerChatSegment.Style)
        /// A Done status, with the worker's closing words once `WorkerChatPairs` has given it them ("" with none).
        case done(closing: String)
        case action(tool: String)
        case say
        case message
        /// A completed thinking block (Claude, Pi or Codex): speech like a say, drawn dim and italic.
        case thinking
        case report
        case instructions
        /// A sub-agent started or finished; `text` is its familiar name.
        case summon
        case dismiss
        /// A sub-agent's task learned apart from its summon; `text` is the task. It draws no line: `WorkerChatPairs` puts it
        /// on the summon with its `subagentID`.
        case subagentTask
        /// The worker switched between headless and a TUI. `idle` marks a return to headless the backend made because
        /// the user had left the TUI idle.
        case mode(toTUI: Bool, idle: Bool)
        /// A call the guard blocked: `text` is the command, `rule` the guard rule it broke ("" when the entry names none).
        /// It is a line of its own on every tab. Like a status line, it ends the worker's open Cast run and orders fold, and
        /// on the All tab it cuts another worker's run.
        case guardBlock(rule: String)
        /// A compaction began or ended. `trigger` is `manual` or `auto` (as the entry's reason says it, "" when it names none), and
        /// `durationMS` is set only on a finish the harness reported (`compacted`, `failed`). One line with its end on every tab.
        case compact(phase: WorkerCompactPhase, trigger: String, durationMS: Int?)
    }

    let sequence: Int
    let timestamp: Date
    let workerID: String
    var kind: Kind
    let text: String
    /// An action's command, file or pattern (`WorkerChatLineBuilder.castDetail`), what a Blocked status waits on, or the
    /// task a summon's sub-agent was given; "" with none, and on every other kind.
    var detail = ""
    /// Ties a summon, its dismiss and its task; "" on every other kind and on older entries.
    var subagentID = ""
    /// The time the line notes: the turn a Done ends, or how long a dismissed sub-agent ran.
    var elapsedMS: Int?
    /// The record paired into this one, which draws no line of its own (`WorkerChatPairs`).
    var pairedSequence: Int?
    /// The task record folded into this summon, apart from its dismiss.
    var taskSequence: Int?

    /// The records the line shows.
    var sources: [Int] {
        [sequence] + [pairedSequence, taskSequence].compactMap { $0 }
    }

    /// The kind of the line the record draws: its own kind's, but a Blocked status with a reason, and a summon with a task,
    /// are long enough to cut.
    var lineKind: WorkerChatLineKind {
        switch kind {
        case .status(.blocked) where !detail.isEmpty: .blocked
        case .summon where !detail.isEmpty: .summon
        default: kind.lineKind
        }
    }
}

extension WorkerChatRecord.Kind {
    var lineKind: WorkerChatLineKind {
        switch self {
        case .say, .message: .speech
        case .thinking: .thinking
        case .report: .report
        case .instructions: .orders
        case .done(let closing): closing.isEmpty ? .uncut : .speech
        case .action: .cast
        case .status, .summon, .dismiss, .subagentTask, .mode, .guardBlock, .compact: .uncut
        }
    }
}

/// Lines built from a record list. `sources[i]` lists the sequences of the records that line `i` shows.
struct WorkerChatLineBuild {
    var lines: [WorkerChatLine]
    var sources: [[Int]]

    /// The newest `count` lines, with the records they show.
    func newest(_ count: Int) -> WorkerChatLineBuild {
        WorkerChatLineBuild(lines: Array(lines.suffix(count)), sources: Array(sources.suffix(count)))
    }
}

public enum WorkerChatLineBuilder {
    static let maxNameLength = 16
    /// The tag of the master's message to a worker.
    public static let ordersItem = "Scroll"
    /// The tag of a worker's report.
    public static let reportItem = "Tidings"

    private struct Tool {
        let name: String
        var count: Int
    }

    private enum Body {
        case record(WorkerChatRecord)
        /// `detail` is the newest call's.
        case run([Tool], detail: String)
    }

    private struct Draft {
        let id: String
        let timestamp: Date
        let workerID: String
        var sequence: Int
        var sources: [Int]
        var body: Body

        var action: WorkerLogAction {
            switch body {
            case .run: .cast
            case .record(let record): record.kind.logAction
            }
        }

        var kind: WorkerChatLineKind {
            switch body {
            case .run: .cast
            case .record(let record): record.lineKind
            }
        }
    }

    /// `records` must already be in chronological order. `WorkerChatPairs` folds its pairs over all of them first, then
    /// `allows` cuts the ones the filter hides, then `newestRecords` keeps that many of the rest. Same-worker actions in one minute fold
    /// unless a same-worker non-action or earlier-arriving other-worker line follows the run. An `instructions`
    /// record absorbs the same worker's next record when that is a `working` status (the turn the orders started), so
    /// the two show as one line; other workers' lines in between leave the fold open, and any other record of the
    /// worker, a status other than working included, closes it. A blocked call (`guardBlock`) is an ordinary non-action
    /// line: it closes the worker's fold and breaks another worker's run, as a status line does.
    /// `home` is the folder every line shows as `~`. `showsNames` is false on a worker's own tab, where every line is that worker's:
    /// a line then leads with its verb or text, not the worker's name.
    static func build(
        from records: [WorkerChatRecord],
        showing allows: ((WorkerChatRecord) -> Bool)? = nil,
        newestRecords: Int? = nil,
        names: [String: String],
        agents: [String: String],
        calendar: Calendar,
        home: String,
        showsNames: Bool = true
    ) -> WorkerChatLineBuild {
        var drafts: [Draft] = []
        var openRuns: [String: Int] = [:]
        var openOrders: [String: Int] = [:]
        var shown = WorkerChatPairs.folding(records)
        if let allows {
            shown = shown.filter(allows)
        }
        if let newestRecords {
            shown = Array(shown.suffix(newestRecords))
        }
        for record in shown {
            if let index = openOrders.removeValue(forKey: record.workerID), case .status(.working) = record.kind {
                drafts[index].sources += record.sources
                continue
            }
            guard case .action(let tool) = record.kind else {
                openRuns[record.workerID] = nil
                if record.kind == .instructions {
                    openOrders[record.workerID] = drafts.count
                }
                drafts.append(recordDraft(record))
                continue
            }
            if let index = openRuns[record.workerID],
               case .run(var tools, _) = drafts[index].body,
               calendar.isDate(record.timestamp, equalTo: drafts[index].timestamp, toGranularity: .minute),
               !drafts.dropFirst(index + 1).contains(where: { $0.workerID != record.workerID && $0.sequence < record.sequence }) {
                if let toolIndex = tools.firstIndex(where: { $0.name == tool }) {
                    tools[toolIndex].count += 1
                } else {
                    tools.append(Tool(name: tool, count: 1))
                }
                drafts[index].sequence = min(drafts[index].sequence, record.sequence)
                drafts[index].sources.append(record.sequence)
                drafts[index].body = .run(tools, detail: record.detail)
                continue
            }
            openRuns[record.workerID] = drafts.count
            drafts.append(Draft(id: "e\(record.sequence)", timestamp: record.timestamp, workerID: record.workerID, sequence: record.sequence, sources: [record.sequence], body: .run([Tool(name: tool, count: 1)], detail: record.detail)))
        }

        return WorkerChatLineBuild(
            lines: drafts.map { draft in
                WorkerChatLine(
                    id: draft.id,
                    time: timeLabel(draft.timestamp, calendar: calendar),
                    agent: agents[draft.workerID] ?? "",
                    segments: abbreviatingHome(
                        lead(name: displayName(names[draft.workerID] ?? draft.workerID), shown: showsNames, then: segments(for: draft.body)),
                        home: home
                    ),
                    workerID: draft.workerID,
                    action: draft.action,
                    kind: draft.kind,
                    showsName: showsNames
                )
            },
            sources: drafts.map(\.sources)
        )
    }

    /// The line's segments: the worker's name, then `body`, or with no name `body` alone, whose first run drops the space the name
    /// would have been followed by.
    private static func lead(name: String, shown: Bool, then body: [WorkerChatSegment]) -> [WorkerChatSegment] {
        guard !shown else {
            return [WorkerChatSegment(name + ":", .name)] + body
        }
        guard let first = body.first, first.text.hasPrefix(" ") else {
            return body
        }
        return [WorkerChatSegment(String(first.text.dropFirst()), first.style)] + body.dropFirst()
    }

    private static func recordDraft(_ record: WorkerChatRecord) -> Draft {
        Draft(id: "e\(record.sequence)", timestamp: record.timestamp, workerID: record.workerID, sequence: record.sequence, sources: record.sources, body: .record(record))
    }

    /// The segments with the home folder shown as `~` (`WorkerChatHomePath`). Display only: the records keep their text.
    private static func abbreviatingHome(_ segments: [WorkerChatSegment], home: String) -> [WorkerChatSegment] {
        segments.map { WorkerChatSegment(WorkerChatHomePath.abbreviate($0.text, home: home), $0.style) }
    }

    static func displayName(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxNameLength else {
            return trimmed
        }
        return String(trimmed.prefix(maxNameLength)) + "…"
    }

    /// One tool call as the chat shows it: `[Bash]`, or `[Bash](x3)` for repeats folded into one line. The tracker's
    /// cast bar labels its tool with the same text.
    public static func callLabel(name: String, count: Int = 1) -> String {
        count > 1 ? "[\(name)](x\(count))" : "[\(name)]"
    }

    /// An action entry's detail: its summary ("Bash: go test ./...") without the `Word: ` prefix, the same for all three
    /// harnesses. "" when the summary is empty, is only the tool's name, or has nothing after the prefix.
    static func castDetail(summary: String, tool: String) -> String {
        let summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard summary.caseInsensitiveCompare(tool) != .orderedSame else {
            return ""
        }
        guard let colon = summary.firstIndex(of: ":"), colon > summary.startIndex, summary[..<colon].allSatisfy(\.isLetter) else {
            return summary
        }
        let rest = summary[summary.index(after: colon)...]
        // A colon with no space after it is part of the text ("https://..."), not a prefix.
        guard rest.isEmpty || rest.first == " " else {
            return summary
        }
        return rest.trimmingCharacters(in: .whitespaces)
    }

    /// The time a line notes, a compaction's, a turn's or a sub-agent's: `41s`, `1m05s`, `1h02m`, and `<1s` under a second.
    public static func durationText(milliseconds: Int) -> String {
        let seconds = (max(milliseconds, 0) + 500) / 1000
        switch seconds {
        case 0: return "<1s"
        case ..<60: return "\(seconds)s"
        case ..<3600: return "\(seconds / 60)m" + String(format: "%02d", seconds % 60) + "s"
        default: return "\(seconds / 3600)h" + String(format: "%02d", (seconds / 60) % 60) + "m"
        }
    }

    private static func timeLabel(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// Every line but speech and thinking: a bracketed tag, then an optional muted note, then optional text in the speech
    /// style. No verb.
    private static func segments(for body: Body) -> [WorkerChatSegment] {
        switch body {
        case .run(let tools, let detail):
            let calls = tools.map { callLabel(name: $0.name, count: $0.count) }
            return [WorkerChatSegment(" " + calls.joined(separator: " "), .rarity(.common))] + speech(detail)
        case .record(let record):
            return segments(for: record)
        }
    }

    private static func segments(for record: WorkerChatRecord) -> [WorkerChatSegment] {
        let text = record.text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch record.kind {
        case .status(let style):
            // A Working that draws its own line had no orders before it: something else woke the worker.
            return [tag(style == .working ? "Awoken" : text.capitalized, style)] + speech(record.detail)
        case .done(let closing):
            let words = closing.trimmingCharacters(in: .whitespacesAndNewlines)
            var line = [tag("Rest", .done)]
            if let turn = record.elapsedMS {
                line.append(WorkerChatSegment(" " + durationText(milliseconds: turn), .muted))
                if !words.isEmpty {
                    line.append(WorkerChatSegment(" ·", .muted))
                }
            }
            return line + speech(words)
        case .report:
            return [tag(reportItem, .rarity(.rare))] + speech(text)
        case .instructions:
            return [tag(ordersItem, .rarity(.epic))] + speech(droppingHeadingMarks(text))
        case .summon:
            var line = [tag("Summon", .rarity(.common))] + speech(text)
            line += note(record.elapsedMS.map { durationText(milliseconds: $0) })
            if !record.detail.isEmpty {
                line += [WorkerChatSegment(" ·", .muted)] + speech(record.detail)
            }
            return line
        case .dismiss:
            // A dismiss with no summon held; a paired one draws nothing (`WorkerChatPairs`).
            return [tag("Banish", .rarity(.common))] + speech(text)
        case .mode(let toTUI, let idle):
            return [tag(toTUI ? "Possessed" : "Released", .possession)] + note(idle ? "idle" : nil)
        case .guardBlock(let rule):
            return [tag("Ward", .blocked)] + speech(text) + note(rule.isEmpty ? nil : "(\(rule))")
        case .compact(let phase, let trigger, let durationMS):
            let trigger = ["auto", "manual"].contains(trigger) ? trigger : nil
            let time = durationMS.map { durationText(milliseconds: $0) }
            let notes: [String?] = switch phase {
            case .started: [trigger]
            case .compacted: [trigger, time]
            case .failed: ["failed", time]
            // It claims no success and no time, only that it is over.
            case .ended: [trigger, "ended"]
            }
            let joined = notes.compactMap { $0 }.joined(separator: ", ")
            return [tag("Compacting", phase == .failed ? .blocked : .compacting)] + note(joined.isEmpty ? nil : joined)
        case .say, .message, .action, .subagentTask:
            return speech(text)
        case .thinking:
            // Speech, so no tag; dim and italic, so it reads behind what the worker says.
            return [WorkerChatSegment(" " + text, .thinking)]
        }
    }

    private static func tag(_ name: String, _ style: WorkerChatSegment.Style) -> WorkerChatSegment {
        WorkerChatSegment(" [\(name)]", style)
    }

    /// Text in the speech style; nothing for none.
    private static func speech(_ text: String) -> [WorkerChatSegment] {
        text.isEmpty ? [] : [WorkerChatSegment(" " + text, .normal)]
    }

    private static func note(_ text: String?) -> [WorkerChatSegment] {
        text.map { [WorkerChatSegment(" " + $0, .muted)] } ?? []
    }

    /// The text without the Markdown heading marks its first line starts with ("## Title" reads "Title"). A `#` with no space
    /// after it (an issue number) stays.
    private static func droppingHeadingMarks(_ text: String) -> String {
        let marked = text.drop { $0 == "#" }
        guard marked.startIndex != text.startIndex, marked.first == " " else {
            return text
        }
        return marked.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
