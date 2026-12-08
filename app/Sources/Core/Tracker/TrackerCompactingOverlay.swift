import Foundation

/// What a compaction changes on a session's plate. A compaction is an overlay on the row (`TrackerSession.compacting`), not a state:
/// `state` stays working, idle or done underneath, so everything here falls back to it when the compaction ends.
///
/// While one runs, every place that shows the session reads it from here: the portrait pulses in the compacting colour instead of
/// the status ring, a master plate's snippet says "compacting", and the Worker Log's worker item says it in the turn-time slot
/// (even when the worker is not working: a manual compaction happens while idle). The plates never name the trigger.
public enum TrackerCompactingOverlay {
    /// The word a plate shows for a compaction.
    public static let label = "compacting"
    /// How long the portrait's pulse takes to flash up and fade back, once.
    public static let pulsePeriod: TimeInterval = 1.6

    /// Whether the overlay shows for the session: it is compacting and not stopped. (The backend sends none for a stopped
    /// session; a stale row that still carries one shows its stopped look.)
    public static func isShown(for session: TrackerSession) -> Bool {
        session.compacting != nil && TrackerStatusClassifier.classify(session).kind != .stopped
    }

    /// The Worker Log item's turn-time slot: "compacting" while the overlay shows, else the turn's time (empty when it has none).
    public static func timeSlot(for session: TrackerSession, turnTime: String) -> String {
        isShown(for: session) ? label : turnTime
    }
}
