import Foundation

/// The "you are here" dot on the attached session's plate. The attached session is the one open in the terminal, not
/// the keyboard cursor or the pointer's row, and the dot never moves, reflows or renumbers a plate.
public enum TrackerAttachedDot {
    /// Whether the plate of `plateID` carries the dot. A plate carries it for its own session and for any of its
    /// master's workers (`workerIDs`: the workers the plate shows as circles), because a worker has no plate of its own.
    /// A shell has no plate, an id the tracker doesn't list matches no plate, and with nothing attached no plate carries
    /// the dot.
    public static func isShown(onPlate plateID: String, workerIDs: [String], attachedID: String?) -> Bool {
        guard let attachedID = cleanSessionID(attachedID) else {
            return false
        }
        return attachedID == plateID || workerIDs.contains(attachedID)
    }
}
