import Foundation

/// What a Battle Report row's header line may show beside its title, and in what order it gives the rest up when the line is short of room. The title
/// always comes first and truncates at its tail only when even it alone does not fit. Every other fact (a master's model pill and its worker count; a
/// worker's model and then its effort) is drawn whole or left out entirely: never cut, never a sliver. A master gives up its model pill before its
/// count, a worker its effort before its model, and a fact never shows while one the order ranks above it is left out.
///
/// The view tries the variants in order, fullest first, and takes the first whose whole line fits (`ViewThatFits`); the last shows the title alone.
public struct DashboardHeaderFacts: Equatable, Sendable {
    /// A master's model pill (`model · effort` in its capsule), after the title.
    public let runtime: Bool
    /// A master's count of its group's workers (the people glyph and the number).
    public let workerCount: Bool
    /// How many of a worker's runtime parts (the model, then the effort) show, from the first.
    public let runtimeParts: Int

    public init(runtime: Bool = false, workerCount: Bool = false, runtimeParts: Int = 0) {
        self.runtime = runtime
        self.workerCount = workerCount
        self.runtimeParts = runtimeParts
    }

    /// The variants of a master's header, fullest first: with a worker count, the pill and the count, then the count alone, then the title alone; with
    /// none, the pill, then the title alone. A master with no model to show has no pill, which the view leaves out whatever the variant.
    public static func master(hasWorkers: Bool) -> [DashboardHeaderFacts] {
        hasWorkers
            ? [DashboardHeaderFacts(runtime: true, workerCount: true), DashboardHeaderFacts(workerCount: true), DashboardHeaderFacts()]
            : [DashboardHeaderFacts(runtime: true), DashboardHeaderFacts()]
    }

    /// The variants of a worker's header, fullest first: all `runtimeParts` of its runtime (model, effort), one fewer each time, then the title alone.
    public static func worker(runtimeParts: Int) -> [DashboardHeaderFacts] {
        (0...max(runtimeParts, 0)).reversed().map { DashboardHeaderFacts(runtimeParts: $0) }
    }
}
