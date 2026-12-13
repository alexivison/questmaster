import Foundation

/// A cursor move that waits for its row: a session started from the page (the New Session sheet, a quest's start) shows in the next
/// snapshot, not in the one that is held, so the cursor cannot go there yet. The wait is bounded.
public struct DashboardPendingSelection: Equatable, Sendable {
    /// How long a selection waits for its row. A started session is listed within a snapshot or two; a row that has not come after this
    /// long (the project filter hides it, the start failed after the sheet closed) is not coming.
    public static let lifetime: TimeInterval = 30

    public let id: String
    public let requestedAt: Date

    public init(id: String, requestedAt: Date) {
        self.id = id
        self.requestedAt = requestedAt
    }

    public func isExpired(at now: Date) -> Bool {
        now.timeIntervalSince(requestedAt) > Self.lifetime
    }
}
