import Foundation

/// The session health budget the Settings page sets: how many full contexts (hand-off limits) a conversation may spend, the
/// ones its compactions summarised included, before its health reaches 0. The backend scores with it
/// (`internal/state/health_score.go`) and reports it in the tracker snapshot.
public enum HealthBudgetSetting {
    /// What the backend uses when no budget is saved.
    public static let defaultContexts = 4

    /// The values h and l step through: whole contexts, 1 to 10. The backend refuses anything else.
    public static let range = 1...10

    /// The next value above `contexts` (delta > 0) or below it (delta < 0), one step at a time. At either end, or for a value
    /// outside the range, a press that leads nowhere changes nothing; one that leads back in moves to the nearest end.
    public static func stepped(from contexts: Int, by delta: Int) -> Int {
        if delta > 0, contexts < range.upperBound {
            return max(contexts + 1, range.lowerBound)
        }
        if delta < 0, contexts > range.lowerBound {
            return min(contexts - 1, range.upperBound)
        }
        return contexts
    }
}
