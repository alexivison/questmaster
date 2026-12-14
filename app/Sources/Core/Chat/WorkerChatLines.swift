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
        /// The tag of a worker's mode line, "Summoner's Will": the colour the worker tag's TUI badge shares.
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

/// The RPG tier a bracketed tag is drawn in. Tool calls are common; item tags carry their own tier, and a familiar's tag is epic.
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
    /// An order the worker received. The line draws no text of its own today, so the cap is for a line that later does.
    case orders
    /// A report the worker sent: "Used [Debriefing Stone]: text".
    case report
    /// Status, cast, possession and summon lines: short, and never cut.
    case uncut

    public var compactLimit: Int? {
        switch self {
        case .thinking: 1
        case .speech, .orders, .report: 2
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

    /// A compaction's length as the log's note shows it: `41s`, `1m05s`, `1h02m`, and `<1s` under a second.
    public static func durationText(milliseconds: Int) -> String {
        let seconds = (max(milliseconds, 0) + 500) / 1000
        switch seconds {
        case 0: return "<1s"
        case ..<60: return "\(seconds)s"
        case ..<3600: return "\(seconds / 60)m" + String(format: "%02d", seconds % 60) + "s"
        default: return "\(seconds / 3600)h" + String(format: "%02d", (seconds / 60) % 60) + "m"
        }
    }
}

/// One feed entry the store keeps; `sequence` is its arrival order and gives its line a stable id.
struct WorkerChatRecord: Equatable {
    enum Kind: Equatable {
        case status(WorkerChatSegment.Style)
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
        /// The worker switched between headless and a TUI. `idle` marks a return to headless the backend made because
        /// the user had left the TUI idle.
        case mode(toTUI: Bool, idle: Bool)
        /// A call the guard blocked: `text` is the command, `rule` the guard rule it broke ("" when the entry names none).
        /// It is a line of its own on every tab. Like a status line, it ends the worker's open Cast run and orders fold, and
        /// on the All tab it cuts another worker's run.
        case guardBlock(rule: String)
        /// A compaction began or ended. `trigger` is `manual` or `auto` (as the entry's reason says it, "" when it names none), and
        /// `durationMS` is set only on a finish the harness reported (`compacted`, `failed`). Its own line on every tab, like a status.
        case compact(phase: WorkerCompactPhase, trigger: String, durationMS: Int?)
    }

    let sequence: Int
    let timestamp: Date
    let workerID: String
    let kind: Kind
    let text: String
}

extension WorkerChatRecord.Kind {
    var lineKind: WorkerChatLineKind {
        switch self {
        case .say, .message: .speech
        case .thinking: .thinking
        case .report: .report
        case .instructions: .orders
        case .status, .action, .summon, .dismiss, .mode, .guardBlock, .compact: .uncut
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
    private static let actionVerb = "Cast"

    private struct Tool {
        let name: String
        var count: Int
    }

    private enum Body {
        case record(WorkerChatRecord)
        case run([Tool])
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
            case .run: .uncut
            case .record(let record): record.kind.lineKind
            }
        }
    }

    /// `records` must already be in chronological order. Same-worker actions in one minute fold
    /// unless a same-worker non-action or earlier-arriving other-worker line follows the run. An `instructions`
    /// record absorbs the same worker's next record when that is a `working` status (the turn the orders started), so
    /// the two show as one line; other workers' lines in between leave the fold open, and any other record of the
    /// worker, a status other than working included, closes it. A blocked call (`guardBlock`) is an ordinary non-action
    /// line: it closes the worker's fold and breaks another worker's run, as a status line does.
    /// `home` is the folder every line shows as `~`. `showsNames` is false on a worker's own tab, where every line is that worker's:
    /// a line then leads with its verb or text, not the worker's name.
    static func build(
        from records: [WorkerChatRecord],
        names: [String: String],
        agents: [String: String],
        calendar: Calendar,
        home: String,
        showsNames: Bool = true
    ) -> WorkerChatLineBuild {
        var drafts: [Draft] = []
        var openRuns: [String: Int] = [:]
        var openOrders: [String: Int] = [:]
        for record in records {
            if let index = openOrders.removeValue(forKey: record.workerID), case .status(.working) = record.kind {
                drafts[index].sources.append(record.sequence)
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
               case .run(var tools) = drafts[index].body,
               calendar.isDate(record.timestamp, equalTo: drafts[index].timestamp, toGranularity: .minute),
               !drafts.dropFirst(index + 1).contains(where: { $0.workerID != record.workerID && $0.sequence < record.sequence }) {
                if let toolIndex = tools.firstIndex(where: { $0.name == tool }) {
                    tools[toolIndex].count += 1
                } else {
                    tools.append(Tool(name: tool, count: 1))
                }
                drafts[index].sequence = min(drafts[index].sequence, record.sequence)
                drafts[index].sources.append(record.sequence)
                drafts[index].body = .run(tools)
                continue
            }
            openRuns[record.workerID] = drafts.count
            drafts.append(Draft(id: "e\(record.sequence)", timestamp: record.timestamp, workerID: record.workerID, sequence: record.sequence, sources: [record.sequence], body: .run([Tool(name: tool, count: 1)])))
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
        Draft(id: "e\(record.sequence)", timestamp: record.timestamp, workerID: record.workerID, sequence: record.sequence, sources: [record.sequence], body: .record(record))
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

    private static func timeLabel(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    private static func segments(for body: Body) -> [WorkerChatSegment] {
        switch body {
        case .run(let tools):
            let calls = tools.map { callLabel(name: $0.name, count: $0.count) }
            return [
                WorkerChatSegment(" \(actionVerb) ", .muted),
                WorkerChatSegment(calls.joined(separator: " "), .rarity(.common)),
            ]
        case .record(let record):
            return segments(for: record)
        }
    }

    private static func segments(for record: WorkerChatRecord) -> [WorkerChatSegment] {
        let text = record.text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch record.kind {
        case .status(let style):
            // A turn starts; any other status is something the worker became.
            return [
                WorkerChatSegment(style == .working ? " Started " : " Became ", .muted),
                WorkerChatSegment("[\(text.capitalized)]", style),
            ]
        case .report:
            return itemSegments(verb: "Used", item: "Debriefing Stone", rarity: .rare) + [
                WorkerChatSegment(":", .muted),
                WorkerChatSegment(" " + text, .normal),
            ]
        case .instructions:
            return itemSegments(verb: "Received", item: "Scroll of Orders", rarity: .epic)
        case .summon:
            return itemSegments(verb: "Summoned", item: text, rarity: .common)
        case .dismiss:
            return itemSegments(verb: "Dismissed", item: text, rarity: .common)
        case .mode(let toTUI, let idle):
            let line = [
                WorkerChatSegment(toTUI ? " Possessed by " : " Released from ", .muted),
                WorkerChatSegment("[Summoner's Will]", .possession),
            ]
            return idle ? line + [WorkerChatSegment(" (idle)", .muted)] : line
        case .guardBlock(let rule):
            // A blocked call: a muted verb, the guard's tag in the Blocked colour, the command, then the rule as a muted note.
            let line = [
                WorkerChatSegment(" Blocked by ", .muted),
                WorkerChatSegment("[Guard]", .blocked),
                WorkerChatSegment(":", .muted),
                WorkerChatSegment(" " + text, .normal),
            ]
            return rule.isEmpty ? line : line + [WorkerChatSegment(" (\(rule))", .muted)]
        case .compact(let phase, let trigger, let durationMS):
            // A muted verb, the tag, then a muted note: the trigger at the start, the time at the end. A finish that claims no
            // success (`ended`) says only that it is over.
            let verb: String
            switch phase {
            case .started: verb = " Started "
            case .compacted: verb = " Finished "
            case .failed: verb = " Failed "
            case .ended: verb = " Ended "
            }
            let note: String?
            switch phase {
            case .started: note = ["auto", "manual"].contains(trigger) ? trigger : nil
            case .compacted, .failed: note = durationMS.map { WorkerCompactPhase.durationText(milliseconds: $0) }
            case .ended: note = nil
            }
            let line = [
                WorkerChatSegment(verb, .muted),
                WorkerChatSegment("[Compacting]", phase == .failed ? .blocked : .compacting),
            ]
            return note.map { line + [WorkerChatSegment(" (\($0))", .muted)] } ?? line
        case .say, .message, .action:
            return [WorkerChatSegment(" " + text, .normal)]
        case .thinking:
            // Speech, so no verb or tag; dim and italic, so it reads behind what the worker says.
            return [WorkerChatSegment(" " + text, .thinking)]
        }
    }

    /// A muted verb and a bracketed tag. Report and instruction entries show a fixed item name (a report's text follows
    /// it, an instruction's is never drawn); summon and dismiss entries show the familiar's name.
    private static func itemSegments(verb: String, item: String, rarity: WorkerChatRarity) -> [WorkerChatSegment] {
        [
            WorkerChatSegment(" \(verb) ", .muted),
            WorkerChatSegment("[\(item)]", .rarity(rarity)),
        ]
    }
}
