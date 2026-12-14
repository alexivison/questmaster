import Foundation

/// One row of the detail pane's Artifacts section: the artifact, the day it was added as the Artifacts dock writes it, and the name and colour of its project.
public struct DashboardPaneArtifact: Equatable, Identifiable {
    public let artifact: ArtifactReference
    /// `yyyy-MM-dd`, the first ten characters of the registry's time (the dock's own date); empty when it does not read as one.
    public let date: String
    public let projectName: String
    /// The project's colour name (`TrackerProject.color`); empty when the project is not listed or has none.
    public let projectColor: String

    public var id: String { artifact.id }

    public init(artifact: ArtifactReference, date: String, projectName: String, projectColor: String = "") {
        self.artifact = artifact
        self.date = date
        self.projectName = projectName
        self.projectColor = projectColor
    }
}

/// The artifacts the pane lists: those registered to the sessions it speaks for (a master's pane: the master and its workers; a worker's: its own),
/// newest first, at most `rowLimit` of them; `total` is how many there are, the section header's count. An artifact registered to two of the
/// sessions counts once.
public struct DashboardPaneArtifacts: Equatable {
    public let rows: [DashboardPaneArtifact]
    public let total: Int
    /// Every artifact, in the same order: the Artifacts panel lists them all (`rows` is the section's first few).
    public let listed: [DashboardPaneArtifact]

    /// The most rows the section draws.
    public static let rowLimit = 5

    public static let none = DashboardPaneArtifacts(rows: [], total: 0)

    public init(rows: [DashboardPaneArtifact], total: Int, listed: [DashboardPaneArtifact]? = nil) {
        self.rows = rows
        self.total = total
        self.listed = listed ?? rows
    }

    public var isEmpty: Bool { total == 0 }

    /// How many the section does not list: its `+N`'s number.
    public var hidden: Int { max(0, total - Self.rowLimit) }

    /// The artifacts of `sessions` (each row's own `artifacts`, as the snapshot carries them), by when they were added, the newest first; an
    /// artifact whose time does not read goes last, and equal times keep the order given. `projectNames` maps a project id to its name; an
    /// artifact of an unknown project takes `fallbackProjectName`. `projectColors` maps a project id to its colour name; an unknown one has none.
    public static func make(
        sessions: [TrackerSession], projectNames: [String: String], projectColors: [String: String] = [:], fallbackProjectName: String
    ) -> DashboardPaneArtifacts {
        let listed = combine(sessions.map { session in
            session.artifacts.map { artifact in
                DashboardPaneArtifact(
                    artifact: artifact, date: artifact.addedDay ?? "",
                    projectName: projectNames[artifact.projectID] ?? fallbackProjectName, projectColor: projectColors[artifact.projectID] ?? ""
                )
            }
        })
        return DashboardPaneArtifacts(rows: Array(listed.prefix(rowLimit)), total: listed.count, listed: listed)
    }

    /// `lists` merged into one: an artifact in two of them counts once (the first one kept), newest first by when it was added; an artifact whose time
    /// does not read goes last, and equal times keep the order given. The group's rows each hold their own session's, and the list draws the merge.
    public static func combine(_ lists: [[DashboardPaneArtifact]]) -> [DashboardPaneArtifact] {
        var seen = Set<String>()
        var unique: [DashboardPaneArtifact] = []
        for artifact in lists.joined() where seen.insert(artifact.id).inserted {
            unique.append(artifact)
        }
        // Each time is read once, before the sort: a comparator that parsed both sides made every open pay for n log n date parses.
        var stamped: [(offset: Int, artifact: DashboardPaneArtifact, instant: Date)] = []
        for (offset, artifact) in unique.enumerated() {
            stamped.append((offset: offset, artifact: artifact, instant: instant(artifact.artifact.addedAt)))
        }
        stamped.sort { lhs, rhs in
            lhs.instant == rhs.instant ? lhs.offset < rhs.offset : lhs.instant > rhs.instant
        }
        return stamped.map(\.artifact)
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
}
