import Foundation

/// One timestamped text block of a Dashboard row: a line as the Worker Log draws it (`WorkerChatLine`: its time column, then
/// its runs), and the most text lines it may take.
public struct DashboardTextLine: Equatable, Identifiable {
    public let line: WorkerChatLine
    public let lineLimit: Int

    public var id: String { line.id }

    public init(line: WorkerChatLine, lineLimit: Int) {
        self.line = line
        self.lineLimit = lineLimit
    }
}

public enum DashboardRowKind: Equatable {
    case master
    case worker
}

/// One session's row: its plate's session, the text beside it, the model it runs on, and the pull requests it watches.
///
/// Two rows are equal when they would draw the same: `session` is compared through what the row, its plate and the pane draw of it
/// (`Drawn`), so a push that changes only the rest of the tracker row (its activity, the tool it runs, its counters) leaves the page equal
/// and nothing observing it runs again. `session` itself may therefore be older than the tracker's in those fields; a reader that wants one
/// of them reads the tracker's row (`DashboardStore.session(for:)`).
public struct DashboardRow: Equatable, Identifiable {
    let session: TrackerSession
    /// The session's state as the tracker classifies it, which the ring, the state tag and the summary draw.
    public let status: TrackerStatusClassification
    /// A compaction overlays the status (`TrackerCompactingOverlay`).
    public let isCompacting: Bool
    /// What the group's colour is chosen from; the same for every row of a group.
    public let groupColor: DashboardGroupColor
    public let kind: DashboardRowKind
    /// A worker's newest feed entries (at most `DashboardModel.workerEntryLimit`), oldest first, as the Worker Log draws them; empty for a master.
    /// The row decides how many lines each takes once it knows its width (`DashboardModel.workerTextLines(from:naturalLines:)`).
    public let lines: [WorkerChatLine]
    /// A master's latest message (else its narration) as plain text, whole; the row clamps it to `DashboardModel.masterLineLimit` lines.
    /// Empty for a worker and for a master that has said nothing.
    public let message: String
    /// Whether `message` is the master's turn-end reply (drawn upright, in the body grey) and not a mid-turn message or the narration (italic and dimmer).
    public let messageIsFinal: Bool
    /// The model and then the effort the Worker Log's worker tag names (`WorkerTag.runtime`): what the harness reported,
    /// else what the launch asked for. Empty when neither is known.
    public let runtime: [String]
    /// The pull requests the session owns, which the row draws as its pull request column (`pullRequestColumn`) and the pane lists.
    public let pullRequests: [PullRequestDisplayRow]
    /// How many of the pull requests of a master's group (a worker's own) have a failing CI: the one count of the chips the daemon's
    /// `pull_request_counts` lacks.
    public let ciFailing: Int

    public var id: String { session.id }

    /// A worker that folds into its group's quiet line: done, idle or stopped (`DashboardRowFold`). Never a master.
    public var isFolded: Bool { kind == .worker && DashboardRowFold.folds(status.kind) }

    /// The pull request column the row draws: a line for each pull request the session owns (its own watch, master's or worker's alike).
    public var pullRequestColumn: DashboardPullRequestColumn {
        DashboardPullRequestColumn(rows: pullRequests)
    }

    /// The count chips a narrow list draws in the header in place of the column: a master's from the daemon's counts of its group, a worker's
    /// from the pull requests it owns.
    public var pullRequestChips: DashboardPullRequestChips {
        kind == .master
            ? DashboardPullRequestChips(counts: session.pullRequestCounts, ciFailing: ciFailing)
            : DashboardPullRequestChips(rows: pullRequests)
    }

    public init(
        session: TrackerSession, kind: DashboardRowKind, lines: [WorkerChatLine] = [], message: String = "", messageIsFinal: Bool = false,
        runtime: [String], pullRequests: [PullRequestDisplayRow], ciFailing: Int? = nil, groupColor: DashboardGroupColor = DashboardGroupColor()
    ) {
        self.session = session
        self.status = TrackerStatusClassifier.classify(session)
        self.isCompacting = TrackerCompactingOverlay.isShown(for: session)
        self.groupColor = groupColor
        self.kind = kind
        self.lines = lines
        self.message = message
        self.messageIsFinal = messageIsFinal
        self.runtime = runtime
        self.pullRequests = pullRequests
        self.ciFailing = ciFailing ?? DashboardPullRequestChips.ciFailing(in: pullRequests)
    }

    /// The pill's text: model and effort, `·` between.
    public var runtimeLabel: String { runtime.joined(separator: " \u{00B7} ") }

    /// The same row for the tracker's newer `session`, which the page has not drawn differently.
    public func replacing(session next: TrackerSession) -> DashboardRow {
        DashboardRow(
            session: next, kind: kind, lines: lines, message: message, messageIsFinal: messageIsFinal,
            runtime: runtime, pullRequests: pullRequests, ciFailing: ciFailing, groupColor: groupColor
        )
    }

    /// Whether the two rows draw the same: `==` less the pull requests, which the row draws only as `pullRequestColumn` (in `drawn`). The list's views compare
    /// this, so a change to a pull request's review or diff that moves no line redraws no row (the pane still sees it through `==`).
    public func drawsSameAs(_ other: DashboardRow) -> Bool {
        kind == other.kind
            && drawn == other.drawn
            && lines == other.lines
            && message == other.message
            && messageIsFinal == other.messageIsFinal
            && runtime == other.runtime
    }

    public static func == (lhs: DashboardRow, rhs: DashboardRow) -> Bool {
        lhs.kind == rhs.kind
            && lhs.drawn == rhs.drawn
            && lhs.lines == rhs.lines
            && lhs.message == rhs.message
            && lhs.messageIsFinal == rhs.messageIsFinal
            && lhs.runtime == rhs.runtime
            && lhs.pullRequests == rhs.pullRequests
            && lhs.ciFailing == rhs.ciFailing
    }

    /// The fields of `session` that the row, its plate, the pane's plate and state line draw, each one a view reads (the model and effort are
    /// `runtime`, the message `message`). `DashboardRowDrawnTests` lists every field of a session against this, so a field a view starts to
    /// read cannot be left out without that test failing.
    public struct Drawn: Equatable {
        public let id: String
        public let title: String
        public let agent: String
        /// The class portrait or familiar: the session's class and its role.
        public let portrait: SessionPortrait?
        public let status: TrackerStatusClassification
        public let isCompacting: Bool
        /// The turn's time, only while the status is working: no other status shows one.
        public let clock: TurnClock?
        public let healthScore: Double?
        public let createdAt: Date?
        /// The worker's plate carries the TUI badge only while it runs as a TUI.
        public let runsAsTUI: Bool
        public let groupColor: DashboardGroupColor
        /// The pull request lines (`DashboardRow.pullRequestColumn`).
        public let pullRequests: DashboardPullRequestColumn
        /// The pull request count chips (`DashboardRow.pullRequestChips`).
        public let pullRequestChips: DashboardPullRequestChips

        /// What a title strip shows: the title, else the id.
        public var displayTitle: String { title.isEmpty ? id : title }
    }

    public var drawn: Drawn {
        Drawn(
            id: session.id, title: session.title, agent: session.agent, portrait: SessionPortrait(session: session), status: status,
            isCompacting: isCompacting, clock: status.kind == .working ? TurnClock(session) : nil, healthScore: session.healthScore,
            createdAt: session.createdAt, runsAsTUI: HeadlessJump.runsAsTUI(session), groupColor: groupColor,
            pullRequests: pullRequestColumn, pullRequestChips: pullRequestChips
        )
    }
}

/// A master's row and its workers' rows under it.
public struct DashboardGroup: Equatable, Identifiable {
    /// The name of the repo the tracker lists the master under: the plate's tab.
    public let projectName: String
    public let master: DashboardRow
    public let workers: [DashboardRow]

    public var id: String { master.id }

    public init(projectName: String, master: DashboardRow, workers: [DashboardRow]) {
        self.projectName = projectName
        self.master = master
        self.workers = workers
    }

    /// The workers that keep a full row (working, blocked, errored, needing input), in the tracker's order.
    public var fullWorkers: [DashboardRow] { workers.filter { !$0.isFolded } }
    /// The workers that fold into the group's quiet line (done, idle, stopped), in the tracker's order.
    public var foldedWorkers: [DashboardRow] { workers.filter(\.isFolded) }

    /// Every row in the order the list stands and the cursor walks: the master, the full worker rows, then the folded workers' chips.
    public var rows: [DashboardRow] { [master] + fullWorkers + foldedWorkers }

    /// Every pull request of the group, the master's and its workers', in the Watcher's sort order, each tagged with the session whose it is
    /// (its title and agent, as the Watcher tags a master's rows with the worker that watches them). The pane lists these.
    public var allPullRequests: [PullRequestDisplayRow] {
        PullRequestDisplayRow.sorted(rows.flatMap { row in
            let tag = PullRequestWatcherTag(
                title: row.session.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? row.id : row.session.title,
                agent: row.session.agent
            )
            return row.pullRequests.map { $0.labelled(by: tag) }
        })
    }
}

/// A row as the list draws it: one stop of the cursor, standing in its group (a master's row and its workers').
public struct DashboardRowEntry: Equatable, Identifiable {
    public let row: DashboardRow
    public let projectName: String
    public let groupID: String
    public let isFirstInGroup: Bool
    public let isLastInGroup: Bool
    /// How many workers the group lists, folded ones included: a master's header shows it.
    public let workerCount: Int

    public var id: String { row.id }

    /// Whether the two entries draw the same (`DashboardRow.drawsSameAs`, and the group's place and count).
    public func drawsSameAs(_ other: DashboardRowEntry) -> Bool {
        row.drawsSameAs(other.row)
            && projectName == other.projectName && groupID == other.groupID
            && isFirstInGroup == other.isFirstInGroup && isLastInGroup == other.isLastInGroup && workerCount == other.workerCount
    }

    public init(row: DashboardRow, projectName: String, groupID: String, isFirstInGroup: Bool, isLastInGroup: Bool, workerCount: Int = 0) {
        self.row = row
        self.projectName = projectName
        self.groupID = groupID
        self.isFirstInGroup = isFirstInGroup
        self.isLastInGroup = isLastInGroup
        self.workerCount = workerCount
    }
}

/// A group's folded workers, drawn as one line of chips under its last full row. Each chip is a stop of the cursor (an entry of the page).
public struct DashboardQuietLine: Equatable, Identifiable {
    public let groupID: String
    public let chips: [DashboardRowEntry]

    public var id: String { "quiet-" + groupID }

    /// Whether the two lines draw the same (each chip's entry, `DashboardRowEntry.drawsSameAs`).
    public func drawsSameAs(_ other: DashboardQuietLine) -> Bool {
        groupID == other.groupID && chips.count == other.chips.count && zip(chips, other.chips).allSatisfy { $0.drawsSameAs($1) }
    }
}

/// What the list draws, top to bottom: a row of a master or a full worker, or a group's quiet line.
public enum DashboardListItem: Equatable, Identifiable {
    case row(DashboardRowEntry)
    case quiet(DashboardQuietLine)

    public var id: String {
        switch self {
        case .row(let entry): entry.id
        case .quiet(let line): line.id
        }
    }

    public var groupID: String {
        switch self {
        case .row(let entry): entry.groupID
        case .quiet(let line): line.groupID
        }
    }
}

public struct DashboardPage: Equatable {
    public let groups: [DashboardGroup]

    public init(groups: [DashboardGroup]) {
        self.groups = groups
    }

    public var isEmpty: Bool { groups.isEmpty }

    /// The page of one project: the groups whose master lives in it (`TrackerSession.repoIdentity`, a listed project's id), workers with them.
    public func filtered(toProject projectID: String) -> DashboardPage {
        DashboardPage(groups: groups.filter { $0.master.session.repoIdentity == projectID })
    }

    public var masterIDs: [String] { groups.map(\.id) }
    /// Every row of every group, in page order: the sessions list's cursor stops.
    public var rowIDs: [String] { groups.flatMap { $0.rows.map(\.id) } }
    /// The same stops as the navigator takes them: which are masters', and the group each stands in.
    public var navRows: [DashboardNavRow] {
        groups.flatMap { group in group.rows.map { DashboardNavRow(id: $0.id, isMaster: $0.kind == .master, groupID: group.id) } }
    }
    /// What the list draws: each group's master row, its full workers' rows, then its quiet line when it has folded workers. A group's first
    /// item is its master's row.
    public var items: [DashboardListItem] {
        let entries = entries
        return groups.flatMap { group -> [DashboardListItem] in
            let own = entries.filter { $0.groupID == group.id }
            let chips = own.filter(\.row.isFolded)
            return own.filter { !$0.row.isFolded }.map(DashboardListItem.row)
                + (chips.isEmpty ? [] : [.quiet(DashboardQuietLine(groupID: group.id, chips: chips))])
        }
    }

    /// The rows in page order (a group's master, its full workers, then its folded workers), each with its group's name and place in it:
    /// the cursor's stops.
    public var entries: [DashboardRowEntry] {
        groups.flatMap { group in
            group.rows.enumerated().map { index, row in
                DashboardRowEntry(
                    row: row, projectName: group.projectName, groupID: group.id,
                    isFirstInGroup: index == 0, isLastInGroup: index == group.rows.count - 1, workerCount: group.workers.count
                )
            }
        }
    }
}

/// What the Dashboard lists, decided from the tracker and the reads: one group per master in the tracker's order, its
/// workers under it, each row with its text and the pull requests it owns. The App draws it and jumps to a clicked row.
public enum DashboardModel {
    /// A worker's row text takes at most this many lines in all, over its newest feed entries.
    public static let textLineBudget = 4
    /// One entry of a worker's row wraps onto at most this many lines, then ends in an ellipsis.
    public static let workerEntryLineLimit = 2
    /// A master's message takes at most this many lines in its row (the pane shows all of it).
    public static let masterLineLimit = 4
    /// A worker's row shows this many of its newest feed entries at most.
    public static let workerEntryLimit = 3

    /// The log actions a worker's lines leave out, from the app-wide Action ticks, exactly as the Worker Log has them: with none ticked
    /// everything shows, thinking included, and ticks narrow the lines to the actions they name.
    public static func excludedActions(ticked: Set<WorkerLogAction>) -> Set<WorkerLogAction> {
        ticked.isEmpty ? [] : Set(WorkerLogAction.allCases).subtracting(ticked)
    }

    /// - `repos`: the tracker's, whose order the groups follow. A worker whose master the tracker does not list has no group.
    /// - `pullRequests`: every row any master's read returned; a PR two reads both returned counts once.
    /// - `workerLines`: each worker's newest feed lines (those `excludedActions` leaves), oldest first, by worker id.
    /// - `plainMessage`: a master's message source as plain text, given the master's id; the store passes one that remembers the last.
    public static func build(
        repos: [TrackerRepo],
        pullRequests: [PullRequestRow],
        workerLines: [String: [WorkerChatLine]],
        calendar: Calendar = .autoupdatingCurrent,
        plainMessage: (_ masterID: String, _ source: String) -> String = { DashboardPlainText.strip($1) }
    ) -> DashboardPage {
        let (masters, workersByMaster, owned) = ownership(repos: repos, pullRequests: pullRequests)

        func pullRows(for session: TrackerSession) -> [PullRequestDisplayRow] {
            PullRequestDisplayRow.make(from: (owned[session.id] ?? []).map(\.row), selectedSessionID: nil, sessions: [])
        }
        let groups = masters.map { (master, projectName, repo) in
            let groupColor = DashboardGroupColor(master: master, repo: repo)
            let workerRows = (workersByMaster[master.id] ?? []).map { worker -> DashboardRow in
                let pulls = pullRows(for: worker)
                let folds = DashboardRowFold.folds(TrackerStatusClassifier.classify(worker).kind)
                return DashboardRow(
                    session: worker,
                    kind: .worker,
                    // A folded worker draws a chip, not its log.
                    lines: folds ? [] : Array((workerLines[worker.id] ?? []).suffix(workerEntryLimit)),
                    runtime: runtime(of: worker),
                    pullRequests: pulls,
                    groupColor: groupColor
                )
            }
            let masterPulls = pullRows(for: master)
            return DashboardGroup(
                projectName: projectName,
                master: DashboardRow(
                    session: master,
                    kind: .master,
                    message: plainMessage(master.id, masterSource(of: master)),
                    messageIsFinal: master.lastMessage?.isFinal ?? false,
                    runtime: runtime(of: master),
                    pullRequests: masterPulls,
                    ciFailing: DashboardPullRequestChips.ciFailing(in: masterPulls + workerRows.flatMap(\.pullRequests)),
                    groupColor: groupColor
                ),
                workers: workerRows
            )
        }
        return DashboardPage(groups: groups)
    }

    /// The masters on the page with their workers, and each session's pull requests (those it owns, once each).
    private static func ownership(repos: [TrackerRepo], pullRequests: [PullRequestRow]) -> (
        masters: [(session: TrackerSession, projectName: String, repo: TrackerRepo)],
        workersByMaster: [String: [TrackerSession]],
        owned: [String: [Assignment]]
    ) {
        let sessions = repos.flatMap(TrackerShellSection.plateSessions(in:))
        let masters = repos.flatMap { repo in
            TrackerShellSection.plateSessions(in: repo)
                .filter { SessionRoleKind(role: $0.role) == .master }
                .map { (session: $0, projectName: repo.name, repo: repo) }
        }
        let workersByMaster = Dictionary(grouping: sessions.filter { SessionRoleKind(role: $0.role) == .worker }, by: \.parentID)
        let onPage = Set(masters.map(\.session.id)).union(masters.flatMap { workersByMaster[$0.session.id] ?? [] }.map(\.id))
        return (masters, workersByMaster, Dictionary(grouping: assignments(of: pullRequests, onPage: onPage), by: \.owner))
    }

    // MARK: - Pull requests

    struct Assignment {
        let row: PullRequestRow
        let owner: String
    }

    /// Each PR once, on the session that watches it. With more than one watcher on the page the newest `added_at` takes it
    /// (a tie goes to the watcher listed first); a PR no session on the page watches shows nowhere.
    static func assignments(of rows: [PullRequestRow], onPage: Set<String>) -> [Assignment] {
        var order: [String] = []
        var byKey: [String: [PullRequestRow]] = [:]
        for row in rows {
            if byKey[row.key] == nil {
                order.append(row.key)
            }
            byKey[row.key, default: []].append(row)
        }
        return order.compactMap { key in
            let reads = byKey[key] ?? []
            // Two masters' reads of one PR each list the watchers in their own scope; together they are all of them.
            let candidates = merged(watchers: reads.flatMap(\.watchers)).filter { onPage.contains($0.sessionID) }
            guard let newest = candidates.enumerated().max(by: { lhs, rhs in
                let left = instant(lhs.element.addedAt), right = instant(rhs.element.addedAt)
                return left == right ? lhs.offset > rhs.offset : left < right
            })?.element else {
                return nil
            }
            return Assignment(row: reads[0], owner: newest.sessionID)
        }
    }

    private static func merged(watchers: [PullRequestRow.Watcher]) -> [PullRequestRow.Watcher] {
        var seen = Set<String>()
        return watchers.filter { seen.insert($0.sessionID).inserted }
    }

    private static let fractionalInstant: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let plainInstant = ISO8601DateFormatter()

    private static func instant(_ raw: String) -> Date {
        fractionalInstant.date(from: raw) ?? plainInstant.date(from: raw) ?? .distantPast
    }

    // MARK: - Text

    private static func runtime(of session: TrackerSession) -> [String] {
        WorkerTag(worker: session, title: session.title).runtime
    }

    /// A master's latest message in full for the detail pane: its paragraphs as plain text, none clamped, and its time. `full` is the
    /// whole message the daemon sent for it, used while it is the row's own message (its time is the row's); until then, the row's
    /// preview, or the narration with no message. Nil when it has neither.
    public static func masterMessage(of master: TrackerSession, full: TrackerMessage? = nil, calendar: Calendar) -> DashboardPaneMessage? {
        let paragraphs = DashboardPlainText.paragraphs(full?.text ?? masterSource(of: master))
        guard !paragraphs.isEmpty else {
            return nil
        }
        return DashboardPaneMessage(paragraphs: paragraphs, time: masterTime(of: master, calendar: calendar), isFinal: master.lastMessage?.isFinal ?? false)
    }

    private static func masterSource(of master: TrackerSession) -> String {
        master.lastMessage?.text ?? master.narration
    }

    private static func masterTime(of master: TrackerSession, calendar: Calendar) -> String {
        (master.lastMessage?.at ?? master.lastChatAt).map { timeLabel($0, calendar: calendar) } ?? ""
    }

    /// One text line's pitch and the gap between entries in a worker's log, as `WorkerChatLineStyle.dashboard` sets them (an entry of `n` lines is
    /// `n * linePitch` tall, entries `entryGap` apart). The App's styles take their numbers from here.
    public static let linePitch = 15.0
    public static let entryGap = 5.0

    /// A worker's text: its newest `workerEntryLimit` entries sharing `textLineBudget` lines. Each entry takes the lines it needs
    /// (`naturalLines`, at the row's width) up to `workerEntryLineLimit`. The budget goes newest first: an entry that would pass it is
    /// cut to the lines left (one at least), and the older entries after it are dropped. The result is oldest first, as the row draws it.
    public static func workerTextLines(from lines: [WorkerChatLine], naturalLines: (WorkerChatLine) -> Int) -> [DashboardTextLine] {
        var left = textLineBudget
        var shown: [DashboardTextLine] = []
        for line in lines.suffix(workerEntryLimit).reversed() {
            guard left > 0 else {
                break
            }
            let limit = min(max(naturalLines(line), 1), workerEntryLineLimit, left)
            shown.append(DashboardTextLine(line: line, lineLimit: limit))
            left -= limit
        }
        return shown.reversed()
    }

    static func timeLabel(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }
}

/// How long ago a session was created, as the row's clock shows it: `2d 3h 40m`, `3h 40m` or `40m`, the smallest unit a minute. Under a
/// minute it is `0m`.
public enum DashboardAge {
    public static func label(since date: Date, now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        let days = minutes / (24 * 60)
        let hours = (minutes / 60) % 24
        let rest = minutes % 60
        if days > 0 {
            return "\(days)d \(hours)h \(rest)m"
        }
        if hours > 0 {
            return "\(hours)h \(rest)m"
        }
        return "\(rest)m"
    }
}
