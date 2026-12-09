import SwiftUI

/// The Questmaster Q, the gold emblem of the tracker header's wordmark (`TrackerHeaderArt.emblem`), drawn at any size. The tracker header
/// draws it in the wordmark's own coordinates; a small mark (the user's avatar in the dock chat) scales it into a box through
/// `QuestmasterEmblem`, centred by the emblem's own path bounds, not by the SVG's frame.
enum QuestmasterEmblemArt {
    typealias Piece = (color: Color, path: Path)

    /// The emblem's pieces in the SVG's coordinates, in the SVG's order, filled flat.
    static let pieces: [Piece] = TrackerHeaderArt.emblem.map { (color: color(for: $0.role), path: SVGPath.parse($0.d)) }

    /// The tight bounds of every piece together, in the SVG's coordinates.
    static let bounds: CGRect = pieces.dropFirst().reduce(pieces.first?.path.cgPath.boundingBoxOfPath ?? .zero) {
        $0.union($1.path.cgPath.boundingBoxOfPath)
    }

    static func color(for role: TrackerHeaderArt.Role) -> Color {
        switch role {
        case .gold: AppPalette.wordmarkGold.swiftUI
        case .goldLight: AppPalette.wordmarkGoldLight.swiftUI
        case .goldDark: AppPalette.wordmarkGoldDark.swiftUI
        case .goldShade: AppPalette.wordmarkGoldShade.swiftUI
        case .goldDeep: AppPalette.wordmarkGoldDeep.swiftUI
        case .steel: AppPalette.wordmarkSteel.swiftUI
        case .steelLight: AppPalette.wordmarkSteelLight.swiftUI
        case .steelDark: AppPalette.wordmarkSteelDark.swiftUI
        case .gem: AppPalette.wordmarkGem.swiftUI
        case .gemDark: AppPalette.wordmarkGemDark.swiftUI
        case .gemLight: AppPalette.wordmarkGemLight.swiftUI
        }
    }

    /// The scale and offset that fit the emblem's bounds inside a `side`-square box with `margin` on every side, centred on the bounds.
    static func fit(in side: CGFloat, margin: CGFloat) -> (scale: CGFloat, offset: CGPoint) {
        let room = max(0, side - 2 * margin)
        let scale = room / max(bounds.width, bounds.height)
        return (scale, CGPoint(x: (side - bounds.width * scale) / 2 - bounds.minX * scale, y: (side - bounds.height * scale) / 2 - bounds.minY * scale))
    }
}

/// The emblem alone, fitted inside a square of `side` with `margin` kept clear on every side, optically centred by its bounds.
struct QuestmasterEmblem: View {
    let side: CGFloat
    let margin: CGFloat

    var body: some View {
        Canvas { context, _ in
            let fit = QuestmasterEmblemArt.fit(in: side, margin: margin)
            context.translateBy(x: fit.offset.x, y: fit.offset.y)
            context.scaleBy(x: fit.scale, y: fit.scale)
            for piece in QuestmasterEmblemArt.pieces {
                context.fill(piece.path, with: .color(piece.color))
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}
