import Foundation

/// The session health hand-off limit the Settings page sets: the size, in tokens, of one full context. A session's health
/// reaches 0 once it has spent a budget (`HealthBudgetSetting`) of them. The backend scores with it
/// (`internal/state/health_score.go`) and reports it in the tracker snapshot.
public enum HealthLimitSetting {
    /// What the backend uses when no limit is saved.
    public static let defaultTokens = 250_000

    /// The values h and l step through: 25K steps up to 500K, then 50K steps up to 1M.
    public static let steps: [Int] = Array(stride(from: 50_000, through: 500_000, by: 25_000))
        + Array(stride(from: 550_000, through: 1_000_000, by: 50_000))

    /// The next step above `tokens` (delta > 0) or below it (delta < 0), so a saved value between steps, or past either end,
    /// moves to the nearest step in the key's direction. Past the last step a press changes nothing, and the same at the first.
    public static func stepped(from tokens: Int, by delta: Int) -> Int {
        if delta > 0, let next = steps.first(where: { $0 > tokens }) {
            return next
        }
        if delta < 0, let previous = steps.last(where: { $0 < tokens }) {
            return previous
        }
        return tokens
    }

    /// A limit as the page shows it: 250K, 1M, or the plain number when it is not a whole thousand.
    public static func label(for tokens: Int) -> String {
        if tokens >= 1_000_000, tokens % 1_000_000 == 0 {
            return "\(tokens / 1_000_000)M"
        }
        if tokens >= 1000, tokens % 1000 == 0 {
            return "\(tokens / 1000)K"
        }
        return "\(tokens)"
    }
}
