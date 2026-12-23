import Foundation

/// What an expanded worker's header line may show beside its title, and in what order it gives the rest up when the line is short of room. The title
/// always comes first and truncates at its tail only when even it alone does not fit. The model and then the effort are drawn whole or left out entirely:
/// never cut, never a sliver. The effort goes before the model.
///
/// The view tries the variants in order, fullest first, and takes the first whose whole line fits (`ViewThatFits`); the last shows the title alone.
public enum DashboardHeaderFacts {
    /// How many of a worker's `runtimeParts` (the model, then the effort) show in each variant, from the first: all of them, one fewer each time, then none.
    public static func worker(runtimeParts: Int) -> [Int] {
        Array((0...max(runtimeParts, 0)).reversed())
    }
}
