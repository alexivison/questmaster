import Foundation

/// One row of the Battle Report's Status section, and one value of its filter. The tracker's seven statuses fold into the four the page names:
/// Needs input and Error are Blocked (they wait on the user), Compacting is no status (it overlays Working), and Stopped is none, so a stopped
/// session shows with no status filter and goes once one is set.
public enum DashboardStatusBucket: String, CaseIterable, Hashable, Sendable {
    case blocked, working, done, idle

    /// The row's label and the chip's value, as the page writes a state.
    public var label: String {
        switch self {
        case .blocked: return "Blocked"
        case .working: return "Working"
        case .done: return "Done"
        case .idle: return "Idle"
        }
    }

    /// The tracker status whose colour the row and the chip's value take.
    public var representativeKind: TrackerStatusKind {
        switch self {
        case .blocked: return .blocked
        case .working: return .working
        case .done: return .done
        case .idle: return .idle
        }
    }

    /// The bucket a status falls in; nil for Stopped.
    public static func bucket(of kind: TrackerStatusKind) -> DashboardStatusBucket? {
        switch kind {
        case .blocked, .needsInput, .error: return .blocked
        case .working: return .working
        case .done: return .done
        case .idle: return .idle
        case .stopped: return nil
        }
    }

    public static func bucket(of session: TrackerSession) -> DashboardStatusBucket? {
        bucket(of: TrackerStatusClassifier.classify(session).kind)
    }
}

/// A Status row of the sidebar: a bucket and how many sessions (masters and workers) are in it.
public struct DashboardStatusRow: Equatable, Identifiable {
    public let bucket: DashboardStatusBucket
    public let count: Int

    public var id: DashboardStatusBucket { bucket }

    public init(bucket: DashboardStatusBucket, count: Int) {
        self.bucket = bucket
        self.count = count
    }

    /// The rows of the statuses that have a session, in the fixed order of `DashboardStatusBucket.allCases`: a status with none is left out, as a
    /// project with no live master is (decided 2026-12-15).
    public static func rows(counts: [DashboardStatusBucket: Int]) -> [DashboardStatusRow] {
        DashboardStatusBucket.allCases.compactMap { bucket in
            counts[bucket].flatMap { $0 > 0 ? DashboardStatusRow(bucket: bucket, count: $0) : nil }
        }
    }
}

/// One filter chip above the list: `Project: Dotfiles, Questmaster` or `Status: Working, Idle`, each value in its own colour. It shows only while
/// its filter is set, and its x clears that whole filter.
public struct DashboardFilterChip: Equatable, Identifiable {
    public enum Kind: String, Equatable {
        case project = "Project"
        case status = "Status"
    }

    public enum Tint: Equatable {
        /// A project's display colour, by name (empty for none).
        case display(String)
        case status(DashboardStatusBucket)
    }

    public struct Value: Equatable {
        public let text: String
        public let tint: Tint

        public init(text: String, tint: Tint) {
            self.text = text
            self.tint = tint
        }
    }

    public let kind: Kind
    public let values: [Value]

    public var id: Kind { kind }
    /// The chip's label: `Project:`.
    public var label: String { "\(kind.rawValue):" }

    public init(kind: Kind, values: [Value]) {
        self.kind = kind
        self.values = values
    }

    /// The chips for the filters in force, Project first. A project is named in the sidebar's order, a status in the Status section's.
    public static func chips(projects: [DashboardProjectRow], projectFilter: Set<String>, statusFilter: Set<DashboardStatusBucket>) -> [DashboardFilterChip] {
        var chips: [DashboardFilterChip] = []
        let picked = projects.filter { projectFilter.contains($0.id) }
        if !picked.isEmpty {
            chips.append(DashboardFilterChip(kind: .project, values: picked.map { Value(text: $0.name, tint: .display($0.color)) }))
        }
        let buckets = DashboardStatusBucket.allCases.filter(statusFilter.contains)
        if !buckets.isEmpty {
            chips.append(DashboardFilterChip(kind: .status, values: buckets.map { Value(text: $0.label, tint: .status($0)) }))
        }
        return chips
    }
}

extension DashboardGroup {
    /// The group under a status filter, or nil when nothing in it matches. The master stays as the header while any of the group matches
    /// (itself or a worker); the workers shown are the matching ones. The pull requests and artifacts it lists stay those of all its workers.
    func filtered(toStatuses statuses: Set<DashboardStatusBucket>, keeping heldID: String? = nil) -> DashboardGroup? {
        let (workers, hidden) = workers.reduce(into: (shown: [DashboardRow](), hidden: [DashboardRow]())) { split, worker in
            if worker.id == heldID || DashboardStatusBucket.bucket(of: worker.session).map(statuses.contains) == true {
                split.shown.append(worker)
            } else {
                split.hidden.append(worker)
            }
        }
        guard !workers.isEmpty || master.id == heldID || DashboardStatusBucket.bucket(of: master.session).map(statuses.contains) == true else {
            return nil
        }
        return DashboardGroup(projectName: projectName, master: master, workers: workers, hiddenWorkers: hidden)
    }
}

extension DashboardPage {
    /// The page of some statuses: a group stays when its master or any of its workers is in one of them, the master always as its header, and
    /// only the matching workers under it.
    public func filtered(toStatuses statuses: Set<DashboardStatusBucket>, keeping heldID: String? = nil) -> DashboardPage {
        DashboardPage(groups: groups.compactMap { $0.filtered(toStatuses: statuses, keeping: heldID) })
    }
}
