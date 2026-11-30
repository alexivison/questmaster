import Foundation
import QuestmasterCore

struct TrackerSpriteSizeTests {
    static func run() {
        let cases: [(role: TrackerSpriteRole, displayScale: CGFloat, pixels: [CGFloat])] = [
            (.master, 2, [2, 3, 4]),
            (.worker, 2, [1, 2, 3]),
            (.company, 2, [1, 1, 2]),
            (.master, 1, [1, 1, 2]),
            (.worker, 1, [1, 1, 2]),
            (.company, 1, [1, 1, 2]),
        ]
        for (role, displayScale, expected) in cases {
            let actual = TrackerSpriteSize.allCases.map {
                $0.pixelPoints(for: role, displayScale: displayScale) * displayScale
            }
            expect(actual == expected, "\(role) at \(displayScale)x should draw at \(expected) backing pixels, got \(actual)")
        }
        expect(TrackerSpriteSize.large.pixelPoints(for: .master, displayScale: 2, maximum: 1.99) == 1.5,
               "height limits should step down to the largest whole pixel block that fits")
        expect(TrackerSpriteSize.small.stepped(by: -1) == .small && TrackerSpriteSize.large.stepped(by: 1) == .large,
               "the arrow keys should stop at the ends of the size range")
        print("TrackerSpriteSizeTests: all tests passed")
    }

    private static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            fputs("TrackerSpriteSizeTests failed: \(message)\n", stderr)
            exit(1)
        }
    }
}
