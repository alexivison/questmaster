import Foundation
import Observation

/// The Limits section's refresh: a click on Claude's row asks the daemon to read the account's plan usage (`usage.refresh`). One read
/// runs at a time, and a click meanwhile does nothing. The figures come with the next snapshot, so a failed read leaves the old ones.
@Observable
public final class DashboardUsageRefresh {
    /// The one account that can be asked about.
    public static let account = "claude"

    public private(set) var isRunning = false
    /// Sends the request; the App sets it (`DashboardController`) and answers with `finish`.
    @ObservationIgnored public var onRequest: ((ServeMutationRequest) -> Void)?

    public init() {}

    public func start(_ row: DashboardLimits.Row) {
        guard row.canRefresh, !isRunning, let onRequest else {
            return
        }
        isRunning = true
        onRequest(ServeMutationRequests.usageRefresh())
    }

    /// Ends the read, and returns what the snackbar says when it failed: nil for a stored reading.
    public func finish(_ result: Result<Void, Error>) -> String? {
        isRunning = false
        guard case .failure(let error) = result else {
            return nil
        }
        return MutationFailureFeedback.message(label: "refresh usage", errorDescription: error.localizedDescription)
    }
}
