import Foundation

/// What a group's colour is chosen from, as the tracker's render chooses it (`TrackerRenderer.groupColor`): the master's own display colour,
/// else its project's, else the project row's. The App turns it into a colour; the model holds the names so that rows compare equal while
/// the colour does not change, and the page needs no tracker render of its own.
public struct DashboardGroupColor: Equatable {
    /// The master's display colour name (`TrackerSession.displayColor`).
    public var sessionColor = ""
    /// The project colour the master's row carries (`TrackerSession.repoColor`).
    public var projectColor = ""
    /// The listed project's own colour (`TrackerRepo.color`).
    public var repoColor = ""
    /// The tracker lists the master under its "ungrouped" bucket, which has no colour.
    public var isUngrouped = false

    public init(sessionColor: String = "", projectColor: String = "", repoColor: String = "", isUngrouped: Bool = false) {
        self.sessionColor = sessionColor
        self.projectColor = projectColor
        self.repoColor = repoColor
        self.isUngrouped = isUngrouped
    }

    /// The colour inputs of the group `master` leads in `repo`.
    public init(master: TrackerSession, repo: TrackerRepo) {
        self.init(sessionColor: master.displayColor, projectColor: master.repoColor, repoColor: repo.color, isUngrouped: repo.isUngrouped)
    }
}

extension TrackerRepo {
    /// The bucket for sessions with no project, which the tracker shows in the muted colour.
    public var isUngrouped: Bool {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return id == "ungrouped" || name == "ungrouped"
    }
}
