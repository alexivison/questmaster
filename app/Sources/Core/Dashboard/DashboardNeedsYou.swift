import Foundation

/// One master whose next move is the user's, as the Battle Report's "Needs You" section lists it. A master is one item however many
/// reasons it has: `kind` is its main reason (blocked, needing input and error outrank low health), and `healthRemaining` is set whenever the master is low on
/// health, so a blocked master that is also running out of budget shows both.
public struct NeedsYouItem: Equatable, Identifiable {
    public enum Kind: Equatable {
        /// The master's agent is blocked (the tracker's Blocked status).
        case blocked
        /// The master's agent waits for the user's answer (the tracker's Needs input status).
        case needsInput
        /// The master's agent failed (the tracker's Error status).
        case error
        /// 80% or more of the master's health budget is spent (`NeedsYou.lowHealthSpent`).
        case lowHealth
    }

    public let sessionID: String
    public let kind: Kind
    /// A blocked master: the time of the master's last recorded event, which is when the block began unless the session recorded
    /// something since (the snapshot row carries no separate blocked-since). Nil for a low-health-only item (the score is recomputed at
    /// each snapshot, so when it crossed the line is not recorded) and when the row carries no time.
    public let since: Date?
    /// The health left, as the plate's score: 1 fresh, 0 hand off. Set whenever the master is low on health, whichever `kind` is.
    public let healthRemaining: Double?

    public var id: String { sessionID }

    public init(sessionID: String, kind: Kind, since: Date? = nil, healthRemaining: Double? = nil) {
        self.sessionID = sessionID
        self.kind = kind
        self.since = since
        self.healthRemaining = healthRemaining
    }
}

/// What needs the user: the live masters that are blocked, need input, failed or are low on health, derived from the tracker's rows. Nothing is stored: an item
/// goes when its condition does. Workers never appear (a blocked worker is its master's job), and nor does a stopped or exited master.
public enum NeedsYou {
    /// A master is low on health once this share of its health budget is spent. One constant, not yet a Setting.
    public static let lowHealthSpent = 0.8

    /// Whether `score` (the plate's health, 1 fresh, 0 hand off) is low: the pips the plate fills are the last
    /// `(1 - lowHealthSpent)` of the ten or fewer, so the answer is what the plate shows (`TrackerHealthPips.filled`).
    public static func isLowHealth(score: Double) -> Bool {
        guard score.isFinite else { return false }
        let spentPips = Int((lowHealthSpent * Double(TrackerHealthPips.count)).rounded())
        return TrackerHealthPips.filled(score: score) <= TrackerHealthPips.count - spentPips
    }

    /// The items for `sessions`, in order: blocked, then needing input, then error, then low health; each of the first three longest-waiting
    /// first (no time last); low health with the least left first; ties by session id.
    public static func items(sessions: [TrackerSession]) -> [NeedsYouItem] {
        var blocked: [NeedsYouItem] = []
        var low: [NeedsYouItem] = []
        for session in sessions where SessionRoleKind(role: session.role) == .master {
            let status = TrackerStatusClassifier.classify(session).kind
            guard status != .stopped else { continue }
            let remaining = session.healthScore.flatMap { isLowHealth(score: $0) ? min(max($0, 0), 1) : nil }
            let kind: NeedsYouItem.Kind? = switch status {
            case .blocked: .blocked
            case .needsInput: .needsInput
            case .error: .error
            default: nil
            }
            if let kind {
                blocked.append(NeedsYouItem(sessionID: session.id, kind: kind, since: session.elapsedSince, healthRemaining: remaining))
            } else if let remaining {
                low.append(NeedsYouItem(sessionID: session.id, kind: .lowHealth, healthRemaining: remaining))
            }
        }
        func rank(_ kind: NeedsYouItem.Kind) -> Int {
            switch kind {
            case .blocked: return 0
            case .needsInput: return 1
            default: return 2
            }
        }
        blocked.sort { a, b in
            if a.kind != b.kind { return rank(a.kind) < rank(b.kind) }
            switch (a.since, b.since) {
            case let (x?, y?) where x != y: return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.sessionID < b.sessionID
            }
        }
        low.sort { a, b in
            let (x, y) = (a.healthRemaining ?? 0, b.healthRemaining ?? 0)
            return x != y ? x < y : a.sessionID < b.sessionID
        }
        return blocked + low
    }
}
