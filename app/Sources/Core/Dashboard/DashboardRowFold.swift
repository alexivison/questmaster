import Foundation

/// Which workers fold into their group's quiet line in the Battle Report's list. A worker whose status is done, idle or stopped has nothing
/// running to watch, so its row (header line, log, pull request lines) gives way to a chip: portrait with its state ring, name and health. A worker that is
/// working (a TUI one included: the mode does not matter, the status does), blocked, errored or needing input keeps its full row.
public enum DashboardRowFold {
    public static func folds(_ status: TrackerStatusKind) -> Bool {
        switch status {
        case .done, .idle, .stopped: true
        case .working, .blocked, .needsInput, .error: false
        }
    }
}
