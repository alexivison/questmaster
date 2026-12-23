import Foundation
import QuestmasterCore
import Testing

struct TerminalDetachSignalTests {
    @Test static func markerMatchesExactly() {
        expect(TerminalDetachSignal.isDetachMarker(TerminalDetachSignal.markerTitle), "marker title should match")
    }

    @Test static func nonMarkersDoNotMatch() {
        for title in ["", "questmaster", "prefix-\(TerminalDetachSignal.markerTitle)", "\(TerminalDetachSignal.markerTitle)-suffix"] {
            expect(!TerminalDetachSignal.isDetachMarker(title), "\(title) should not match")
        }
    }
}
