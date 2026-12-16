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
    /// The time (`HH:MM`) of the text in `message`: the latest message's own (`last_message.at`), else, for the narration fallback, the session's
    /// last chat time (`TrackerSession.lastChatAt`), in the build's calendar. The row draws it at the left of the message, as a worker's lines
    /// draw theirs. Empty for a worker, for a master with no text, and when no time is known (the message then draws as it did without one).
    public let messageTime: String
    /// The model and then the effort the Worker Log's worker tag names (`WorkerTag.runtime`): what the harness reported,
    /// else what the launch asked for. Empty when neither is known.
    public let runtime: [String]
    /// The pull requests the session watches. The group's column lists them with the rest of the group's (`DashboardGroup.pullRequestColumn`), the
    /// pane lists them too, and a narrow list counts them as chips in this row's header.
    public let pullRequests: [PullRequestDisplayRow]
    /// The artifacts registered to the session. The row draws none: the group's right column lists the group's (`DashboardGroup.artifacts`).
    public let artifacts: [DashboardPaneArtifact]

    public var id: String { session.id }

    /// The count chips a narrow list draws in the header in place of the group's column: the pull requests the session itself watches (a master's
    /// own and a worker's own), so a pull request never counts on two rows.
    public var pullRequestChips: DashboardPullRequestChips {
        DashboardPullRequestChips(rows: pullRequests)
    }

    public init(
        session: TrackerSession, kind: DashboardRowKind, lines: [WorkerChatLine] = [], message: String = "", messageIsFinal: Bool = false, messageTime: String = "",
        runtime: [String], pullRequests: [PullRequestDisplayRow], artifacts: [DashboardPaneArtifact] = [],
        groupColor: DashboardGroupColor = DashboardGroupColor()
    ) {
        self.session = session
        self.status = TrackerStatusClassifier.classify(session)
        self.isCompacting = TrackerCompactingOverlay.isShown(for: session)
        self.groupColor = groupColor
        self.kind = kind
        self.lines = lines
        self.message = message
        self.messageIsFinal = messageIsFinal
        self.messageTime = messageTime
        self.runtime = runtime
        self.pullRequests = pullRequests
        self.artifacts = artifacts
    }

    /// The pill's text: model and effort, `·` between.
    public var runtimeLabel: String { runtime.joined(separator: " \u{00B7} ") }

    /// The same row for the tracker's newer `session`, which the page has not drawn differently.
    public func replacing(session next: TrackerSession) -> DashboardRow {
        DashboardRow(
            session: next, kind: kind, lines: lines, message: message, messageIsFinal: messageIsFinal, messageTime: messageTime,
            runtime: runtime, pullRequests: pullRequests, artifacts: artifacts, groupColor: groupColor
        )
    }

    /// Whether the two rows draw the same: `==` less the pull requests and artifacts, which the row draws only as chips (in `drawn`) and the group draws as its
    /// column (`DashboardGroup.drawsSameAs`). The list's views compare this, so a change to a pull request's review or diff that moves no line redraws no row
    /// (the pane still sees it through `==`).
    public func drawsSameAs(_ other: DashboardRow) -> Bool {
        kind == other.kind
            && drawn == other.drawn
            && lines == other.lines
            && message == other.message
            && messageIsFinal == other.messageIsFinal
            && messageTime == other.messageTime
            && runtime == other.runtime
    }

    public static func == (lhs: DashboardRow, rhs: DashboardRow) -> Bool {
        lhs.kind == rhs.kind
            && lhs.drawn == rhs.drawn
            && lhs.lines == rhs.lines
            && lhs.message == rhs.message
            && lhs.messageIsFinal == rhs.messageIsFinal
            && lhs.messageTime == rhs.messageTime
            && lhs.runtime == rhs.runtime
            && lhs.pullRequests == rhs.pullRequests
            && lhs.artifacts == rhs.artifacts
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
        /// The turn's time, only while the session is mid-turn (working, blocked or needing input): no other status shows one.
        public let clock: TurnClock?
        public let healthScore: Double?
        public let createdAt: Date?
        /// The worker's plate carries the TUI badge only while it runs as a TUI.
        public let runsAsTUI: Bool
        public let groupColor: DashboardGroupColor
        /// The pull request count chips (`DashboardRow.pullRequestChips`).
        public let pullRequestChips: DashboardPullRequestChips

        /// What a title strip shows: the title, else the id.
        public var displayTitle: String { title.isEmpty ? id : title }
    }

    /// Whether a session in this status is in the middle of a turn: it works, or the turn waits on the user.
    static func isMidTurn(_ kind: TrackerStatusKind) -> Bool {
        kind == .working || kind == .blocked || kind == .needsInput
    }

    public var drawn: Drawn {
        Drawn(
            id: session.id, title: session.title, agent: session.agent, portrait: SessionPortrait(session: session), status: status,
            isCompacting: isCompacting, clock: Self.isMidTurn(status.kind) ? TurnClock(session) : nil, healthScore: session.healthScore,
            createdAt: session.createdAt, runsAsTUI: HeadlessJump.runsAsTUI(session), groupColor: groupColor,
            pullRequestChips: pullRequestChips
        )
    }
}

/// A master's row and its workers' rows under it, with what the group's right column lists: the pull requests and the artifacts of all of them.
public struct DashboardGroup: Equatable, Identifiable {
    /// The name of the repo the tracker lists the master under: the plate's tab.
    public let projectName: String
    public let master: DashboardRow
    public let workers: [DashboardRow]
    /// A line for each pull request the group's rows watch (the master's and the workers shown, so a status filter narrows it as it narrows the
    /// rows), in the Watcher's order, none cut. They carry no owner mark.
    public let pullRequestColumn: DashboardPullRequestColumn
    /// The artifacts registered to the group's rows, newest first, none cut: the list the detail pane shows for the master.
    public let artifacts: [DashboardPaneArtifact]

    public var id: String { master.id }

    public init(projectName: String, master: DashboardRow, workers: [DashboardRow]) {
        self.projectName = projectName
        self.master = master
        self.workers = workers
        let rows = [master] + workers
        pullRequestColumn = DashboardPullRequestColumn(rows: PullRequestDisplayRow.sorted(rows.flatMap(\.pullRequests)))
        artifacts = DashboardPaneArtifacts.combine(rows.map(\.artifacts))
    }

    /// Every row in the order the list stands and the cursor walks: the master, then each of its workers (whatever its status) in the tracker's order.
    public var rows: [DashboardRow] { [master] + workers }

    /// The rows as the list draws them, each with its place in the group.
    public var entries: [DashboardRowEntry] {
        rows.enumerated().map { index, row in
            DashboardRowEntry(
                row: row, projectName: projectName, groupID: id, isFirstInGroup: index == 0, isLastInGroup: index == workers.count, workerCount: workers.count
            )
        }
    }

    /// Whether the two groups draw the same: every row as it draws (`DashboardRow.drawsSameAs`) and the group's own column.
    public func drawsSameAs(_ other: DashboardGroup) -> Bool {
        projectName == other.projectName
            && master.drawsSameAs(other.master)
            && workers.count == other.workers.count
            && zip(workers, other.workers).allSatisfy { $0.drawsSameAs($1) }
            && pullRequestColumn == other.pullRequestColumn
            && artifacts == other.artifacts
    }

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
    /// How many workers the group lists: a master's header shows it.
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

public struct DashboardPage: Equatable {
    public let groups: [DashboardGroup]

    public init(groups: [DashboardGroup]) {
        self.groups = groups
    }

    public var isEmpty: Bool { groups.isEmpty }

    /// The page of some projects: the groups whose master lives in one of them (`TrackerSession.repoIdentity`, a listed project's id), workers with them.
    public func filtered(toProjects projectIDs: Set<String>) -> DashboardPage {
        DashboardPage(groups: groups.filter { projectIDs.contains($0.master.session.repoIdentity) })
    }

    public var masterIDs: [String] { groups.map(\.id) }
    /// Every row of every group, in page order: the sessions list's cursor stops.
    public var rowIDs: [String] { groups.flatMap { $0.rows.map(\.id) } }
    /// The same stops as the navigator takes them: which are masters', and the group each stands in.
    public var navRows: [DashboardNavRow] {
        groups.flatMap { group in group.rows.map { DashboardNavRow(id: $0.id, isMaster: $0.kind == .master, groupID: group.id) } }
    }
    /// The rows in page order (a group's master, then its workers), each with its group's name and place in it: what the list draws and the cursor's stops.
    public var entries: [DashboardRowEntry] {
        groups.flatMap(\.entries)
    }

    /// What decides the height of the list's groups and rows: which groups and rows stand on the page, how many lines each draws, how many
    /// pull requests a group lists, how many cells its artifacts take (up to the capacity, the `+N` one of them: a ninth artifact in the four-wide grid, a fifth in the two-wide grid or the column, changes no cell), and the master's message. The list animates a move of its rows when this changes; text
    /// inside a row never animates, so a changed message only counts for the height it may add.
    public var heightSignature: [DashboardHeightKey] {
        groups.map { group in
            DashboardHeightKey(
                id: group.id,
                rows: group.rows.map { DashboardRowHeightKey(id: $0.id, lines: $0.lines.count, message: $0.message) },
                pullRequests: group.pullRequestColumn.lines.count,
                artifacts: DashboardGroupColumns(group: group, columnShown: true).artifactCells
            )
        }
    }
}

/// When the list animates a change: something differs from the last settled layout (a worker joins, a pull request or artifact arrives, a message
/// grows, a group comes or goes with a filter or a master starting or ending). Only the first layout, which has nothing earlier, lands at once.
public enum DashboardHeightMotion {
    public static func animates(from old: [DashboardHeightKey]?, to new: [DashboardHeightKey]) -> Bool {
        guard let old else {
            return false
        }
        return old != new
    }
}

public struct DashboardRowHeightKey: Equatable {
    public let id: String
    public let lines: Int
    public let message: String
}

public struct DashboardHeightKey: Equatable {
    public let id: String
    public let rows: [DashboardRowHeightKey]
    public let pullRequests: Int
    public let artifacts: Int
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
    /// - `projectNames`, `projectColors`: a project's name and colour name by id, for the artifacts' project labels (an unknown project takes the group's name).
    /// - `workerLines`: each worker's newest feed lines (those `excludedActions` leaves), oldest first, by worker id.
    /// - `plainMessage`: a master's message source as plain text, given the master's id; the store passes one that remembers the last.
    public static func build(
        repos: [TrackerRepo],
        pullRequests: [PullRequestRow],
        workerLines: [String: [WorkerChatLine]],
        calendar: Calendar = .autoupdatingCurrent,
        projectNames: [String: String] = [:],
        projectColors: [String: String] = [:],
        plainMessage: (_ masterID: String, _ source: String) -> String = { DashboardPlainText.strip($1) }
    ) -> DashboardPage {
        let (masters, workersByMaster, owned) = ownership(repos: repos, pullRequests: pullRequests)

        func pullRows(for session: TrackerSession) -> [PullRequestDisplayRow] {
            PullRequestDisplayRow.make(from: (owned[session.id] ?? []).map(\.row), selectedSessionID: nil, sessions: [])
        }
        func artifactRows(of session: TrackerSession, fallback: String) -> [DashboardPaneArtifact] {
            DashboardPaneArtifacts.make(
                sessions: [session], projectNames: projectNames, projectColors: projectColors, fallbackProjectName: fallback
            ).listed
        }
        let groups = masters.map { (master, projectName, repo) in
            let groupColor = DashboardGroupColor(master: master, repo: repo)
            let workerRows = (workersByMaster[master.id] ?? []).map { worker -> DashboardRow in
                let pulls = pullRows(for: worker)
                return DashboardRow(
                    session: worker,
                    kind: .worker,
                    lines: Array((workerLines[worker.id] ?? []).suffix(workerEntryLimit)),
                    runtime: runtime(of: worker),
                    pullRequests: pulls,
                    artifacts: artifactRows(of: worker, fallback: projectName),
                    groupColor: groupColor
                )
            }
            let masterPulls = pullRows(for: master)
            let message = plainMessage(master.id, masterSource(of: master))
            return DashboardGroup(
                projectName: projectName,
                master: DashboardRow(
                    session: master,
                    kind: .master,
                    message: message,
                    messageIsFinal: master.lastMessage?.isFinal ?? false,
                    messageTime: message.isEmpty ? "" : masterTime(of: master, calendar: calendar),
                    runtime: runtime(of: master),
                    pullRequests: masterPulls,
                    artifacts: artifactRows(of: master, fallback: projectName),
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

    /// How many of the page's sessions (every master and the workers under it) are in each status bucket, over the masters in `projectIDs` (all of them
    /// when it is empty). The same sessions `build` lists, counted without building the rows.
    public static func statusCounts(repos: [TrackerRepo], projectIDs: Set<String> = []) -> [DashboardStatusBucket: Int] {
        let (masters, workersByMaster, _) = ownership(repos: repos, pullRequests: [])
        var counts: [DashboardStatusBucket: Int] = [:]
        for master in masters where projectIDs.isEmpty || projectIDs.contains(master.session.repoIdentity) {
            for session in [master.session] + (workersByMaster[master.session.id] ?? []) {
                if let bucket = DashboardStatusBucket.bucket(of: session) {
                    counts[bucket, default: 0] += 1
                }
            }
        }
        return counts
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

    /// The time of the text a master's row shows (`masterSource`): the message's own, else the narration's, the session's last chat time. Empty when unknown.
    public static func masterTime(of master: TrackerSession, calendar: Calendar) -> String {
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
