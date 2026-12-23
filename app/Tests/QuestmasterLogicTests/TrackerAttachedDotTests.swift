import Foundation
import QuestmasterCore
import Testing

struct TrackerAttachedDotTests {
    /// The plates of a small tracker: `a` shows its workers `a-w1` and `a-w2` as circles, `b` has none. `sh` is a
    /// shell, which has no plate.
    private static let plates: [(id: String, workerIDs: [String])] = [
        ("a", ["a-w1", "a-w2"]),
        ("b", []),
    ]

    /// The ids of the plates that carry the dot for `attachedID`.
    private static func carriers(_ attachedID: String?) -> [String] {
        plates.filter {
            TrackerAttachedDot.isShown(onPlate: $0.id, workerIDs: $0.workerIDs, attachedID: attachedID)
        }.map(\.id)
    }

    @Test static func theAttachedMasterCarriesTheDot() {
        expect(carriers("a") == ["a"], "an attached master should carry the dot, got \(carriers("a"))")
        expect(carriers("b") == ["b"], "an attached master with no workers should carry the dot, got \(carriers("b"))")
    }

    @Test static func aWorkerPutsTheDotOnItsMaster() {
        expect(carriers("a-w1") == ["a"], "a worker's dot should go on its master, got \(carriers("a-w1"))")
        expect(carriers("a-w2") == ["a"], "a worker's dot should go on its master, got \(carriers("a-w2"))")
    }

    @Test static func anAttachedShellHasNoDot() {
        expect(carriers("sh").isEmpty, "an attached shell should have no dot, got \(carriers("sh"))")
    }

    @Test static func nothingAttachedHasNoDot() {
        expect(carriers(nil).isEmpty, "nothing attached should show no dot")
        expect(carriers("").isEmpty, "an empty id should show no dot")
        expect(carriers("  \n").isEmpty, "a blank id should show no dot")
    }

    @Test static func anUnlistedSessionHasNoDot() {
        expect(carriers("gone").isEmpty, "a session the tracker doesn't list should show no dot, got \(carriers("gone"))")
        // A padded id is the same id: ids are cleaned the way the rest of the tracker cleans them.
        expect(carriers(" a-w1\n") == ["a"], "an attached id should be cleaned before matching, got \(carriers(" a-w1\n"))")
    }
}
