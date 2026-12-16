import Foundation

/// The grey ladder the app's surfaces and borders are drawn from, darkest first: the window, the panel, an item's fill, then the borders (`lineStrong`,
/// `lineStronger` and `lineStrongest` are the rungs between `line` and `controlBorder` that a lit card's pieces stand on; the user, 2026-12-16: "Let's add colors to the palette").
/// A surface's content takes its colours from the rungs above the surface it sits on, so the same hierarchy reads on any of them.
public enum SurfaceRung: Int, CaseIterable, Sendable {
    case window, panel, item, lineSoftSubtle, line, lineStrong, lineStronger, lineStrongest, controlBorder

    public var hex: UInt32 {
        switch self {
        case .window: ThemePalette.window
        case .panel: ThemePalette.panel
        case .item: StateColor.item.rawValue
        case .lineSoftSubtle: StateColor.lineSoftSubtle.rawValue
        case .line: StateColor.line.rawValue
        case .lineStrong: StateColor.lineStrong.rawValue
        case .lineStronger: StateColor.lineStronger.rawValue
        case .lineStrongest: StateColor.lineStrongest.rawValue
        case .controlBorder: StateColor.controlBorder.rawValue
        }
    }

    /// How light the rung is: the mean of its channels, 0 to 255. The steps between rungs are measured in it (they are not equal: window to panel is 9, panel to
    /// item 12, item to `lineSoftSubtle` 11, then 14 and 51).
    public var lightness: Double {
        let red = Double((hex >> 16) & 0xff)
        let green = Double((hex >> 8) & 0xff)
        let blue = Double(hex & 0xff)
        return (red + green + blue) / 3
    }

    init?(_ color: StateColor) {
        switch color {
        case .well: self = .window
        case .item: self = .item
        case .lineSoftSubtle: self = .lineSoftSubtle
        case .line: self = .line
        case .lineStrong: self = .lineStrong
        case .lineStronger: self = .lineStronger
        case .lineStrongest: self = .lineStrongest
        case .controlBorder: self = .controlBorder
        default: return nil
        }
    }
}

/// Which surface a piece of content sits on: the ladder rung of the background it is drawn over, `rungs` above the window (the page's background). The
/// Battle Report's group card is on the window, raised to the panel while the pane shows one of its sessions, and a row wearing the highlight fill
/// (`DashboardLook.highlightFill`) is on that fill's rung.
///
/// A piece of content is designed on the window. On a raised surface it keeps the step above its background it has there, measured in `SurfaceRung.lightness`
/// (decided 2026-12-16, the user: "I see you turned the lines and borders brighter, when I meant the backgrounds", then "the items retain the color
/// hierarchy, just a couple step brighter. The line for example looks a bit too bright"). `rung(_:)` moves the pieces' greys together: the background itself
/// (a disc, a well) stays the surface's colour, and the pill's fill (`panel`), the hairlines and rules (`lineSoftSubtle`) and the dots (`line`) each take the
/// ladder rung nearest their step above the surface, kept in that order and each on a rung of its own. The window
/// moves nothing. A colour off the ladder (text, a status or git colour) is not a surface and is not moved.
public struct SurfaceLevel: Equatable, Comparable, Sendable {
    public let rungs: Int

    public init(rungs: Int) {
        self.rungs = min(max(rungs, 0), SurfaceRung.controlBorder.rawValue)
    }

    public static let onWindow = SurfaceLevel(rungs: 0)
    public static let onPanel = SurfaceLevel(rungs: SurfaceRung.panel.rawValue)
    public static let onItem = SurfaceLevel(rungs: SurfaceRung.item.rawValue)

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rungs < rhs.rungs
    }

    /// The rung of the surface's own background.
    public var background: SurfaceRung { SurfaceRung(rawValue: rungs) ?? .window }

    /// The step above the window a rung has, which content keeps above its own background.
    private static func step(_ rung: SurfaceRung) -> Double {
        rung.lightness - SurfaceRung.window.lightness
    }

    /// The pieces' greys in the order they stand above the background on the window.
    private static let pieces: [SurfaceRung] = [.panel, .lineSoftSubtle, .line]

    /// The rung the grey that is `rung` on the window takes on this surface. The surface's own colour for the window; for the three piece greys the
    /// increasing choice of rungs above the surface with the least total distance from their steps on the window, each on a rung of its own (a tie costs more
    /// than any distance, so one is taken only if the ladder were short), the lower choice on a tie. Any other rung (`item`, `controlBorder`) is not a piece
    /// and stays as it is.
    public func rung(_ rung: SurfaceRung) -> SurfaceRung {
        if rung == .window { return background }
        guard let index = Self.pieces.firstIndex(of: rung) else { return rung }
        return choice()[index]
    }

    /// The chosen rungs of `pieces` on this surface.
    private func choice() -> [SurfaceRung] {
        let candidates = SurfaceRung.allCases.filter { $0.rawValue > background.rawValue }
        let steps = Self.pieces.map(Self.step)
        let base = background.lightness
        var best: (cost: Double, rungs: [SurfaceRung])?
        func search(_ chosen: [SurfaceRung], _ cost: Double) {
            if chosen.count == Self.pieces.count {
                if best == nil || cost < best!.cost { best = (cost, chosen) }
                return
            }
            for candidate in candidates {
                if let last = chosen.last, candidate.rawValue < last.rawValue { continue }
                let tie = chosen.last == candidate ? 1000.0 : 0
                search(chosen + [candidate], cost + tie + abs(candidate.lightness - base - steps[chosen.count]))
            }
        }
        search([], 0)
        return best?.rungs ?? Self.pieces
    }

    /// The surface a fill puts its content on: a fill on this surface is at least as high as its own rung, so a `lineSoftSubtle` fill over the panel is its rung
    /// and no fill leaves the surface as it is.
    public func under(fill: StateColor?) -> SurfaceLevel {
        guard let fill, let rung = SurfaceRung(fill) else { return self }
        return max(self, SurfaceLevel(rungs: rung.rawValue))
    }
}
