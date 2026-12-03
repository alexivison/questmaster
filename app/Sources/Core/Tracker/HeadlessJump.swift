import Foundation

/// A headless worker's pane shows nothing: the worker runs under a launcher, and the `tui` mutation turns it into a TUI.
/// Only an explicit jump to the worker does that. Restoring the last-viewed session at launch, and moving a highlight
/// over its row, never do. A worker left idle with nobody attached returns to headless on its own.
public enum HeadlessJump {
    /// The values of a tracker row's `mode`.
    public static let headlessMode = "headless"
    public static let tuiMode = "tui"

    /// Whether an explicit jump to `session` has to switch it to a TUI first: it is a headless worker.
    public static func needsTUI(_ session: TrackerSession) -> Bool {
        session.mode == headlessMode
    }

    /// Whether the jump's `tui` mutation starts `session` again, as a TUI: it is a headless worker that is stopped. The
    /// app then attaches afresh, since the tmux session it showed, if any, is gone or was respawned.
    public static func restartsOnSwitch(_ session: TrackerSession) -> Bool {
        needsTUI(session) && TrackerActivationDecision.intent(for: session) == .continueSession
    }

    /// Whether `session`'s row reports it runs as a TUI.
    public static func runsAsTUI(_ session: TrackerSession) -> Bool {
        session.mode == tuiMode
    }
}

/// One jump's wait for the worker to become a TUI, while the terminal pane shows the attach veil. Pure: the app feeds it
/// the `tui` mutation's result, the tracker rows and the clock running out, and asks when the veil may lift and why.
public struct HeadlessJumpGate: Equatable {
    /// How long the veil may stay up. The mutation can itself take most of this: it interrupts a turn in flight, stops
    /// the headless harness and waits up to 10 s for the TUI's inbox, which the daemon bounds at 60 s; the veil
    /// outlasts that bound, and the client allows the reply no longer than the veil.
    public static let timeout: TimeInterval = ServeMutationTimeout.tui

    public enum Mutation: Equatable {
        case inFlight
        case succeeded
        case failed(String)
    }

    /// Why the veil lifts, or that it stays.
    public enum Outcome: Equatable {
        /// The veil stays up.
        case waiting
        /// The worker's row reports its TUI.
        case ready
        /// The `tui` mutation failed.
        case failed(String)
        /// The row never reported the TUI in time.
        case timedOut
        /// The row left the tracker (the worker was deleted), so there is nothing to show.
        case gone

        /// What the app logs when the veil lifts without the TUI; nil when it lifts with it, or stays.
        public var failureDescription: String? {
            switch self {
            case .waiting, .ready:
                return nil
            case .failed(let description):
                return description
            case .timedOut:
                return "the worker did not report its TUI within \(Int(HeadlessJumpGate.timeout)) s"
            case .gone:
                return "the worker left the tracker"
            }
        }

        /// Whether to show the session once the veil lifts. A deleted worker has nothing to show.
        public var showsSession: Bool {
            switch self {
            case .waiting, .gone:
                return false
            case .ready, .failed, .timedOut:
                return true
            }
        }
    }

    public let sessionID: String
    public private(set) var mutation: Mutation = .inFlight
    public private(set) var expired = false

    public init(sessionID: String) {
        self.sessionID = sessionID
    }

    public mutating func mutationSucceeded() {
        mutation = .succeeded
    }

    public mutating func mutationFailed(_ description: String) {
        mutation = .failed(description)
    }

    /// The timeout passed.
    public mutating func expire() {
        expired = true
    }

    /// The row decides first: a worker that reports its TUI is ready whatever the mutation said (a reply lost to the
    /// switch's exec reads as a failure). A worker that left the tracker is gone, whatever the mutation said: deleting
    /// it fails the mutation too, and there is nothing to show. A mutation that succeeded still waits for the row.
    public func outcome(in rows: [TrackerSession]) -> Outcome {
        guard let row = rows.first(where: { $0.id == sessionID }) else {
            return .gone
        }
        if HeadlessJump.runsAsTUI(row) {
            return .ready
        }
        if case .failed(let description) = mutation {
            return .failed(description)
        }
        return expired ? .timedOut : .waiting
    }
}
