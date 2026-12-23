/// The Battle Report terminal's attachment to its tmux session: what a request to open it has to do, and which replies still count.
public struct DashboardTerminalLifecycle: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        case starting
        case attached
    }

    public enum OpenStep: Equatable, Sendable {
        /// Ask the backend for the session and attach; replies carry this generation.
        case start(generation: Int)
        /// A start is running: wait for it.
        case wait
        /// Attached already.
        case ready
    }

    public private(set) var phase = Phase.idle
    public private(set) var generation = 0

    public init() {}

    public mutating func requestOpen() -> OpenStep {
        switch phase {
        case .idle:
            generation += 1
            phase = .starting
            return .start(generation: generation)
        case .starting:
            return .wait
        case .attached:
            return .ready
        }
    }

    /// The start of `generation` attached. False, changing nothing, when that start is no longer the one running.
    public mutating func attached(generation: Int) -> Bool {
        finish(generation, as: .attached)
    }

    /// The start of `generation` failed. False, changing nothing, when that start is no longer the one running.
    public mutating func failed(generation: Int) -> Bool {
        finish(generation, as: .idle)
    }

    /// The terminal is gone. A start still running is dropped: its late replies no longer count.
    public mutating func detached() {
        phase = .idle
        generation += 1
    }

    private mutating func finish(_ generation: Int, as next: Phase) -> Bool {
        guard phase == .starting, generation == self.generation else {
            return false
        }
        phase = next
        return true
    }
}
