import Foundation

/// The grey ladder the app's surfaces and borders are drawn from, darkest first: the window, the panel, an item's fill, then the borders.
/// A surface's content takes its colours from the rungs above the surface it sits on, so the same hierarchy reads on any of them.
public enum SurfaceRung: Int, CaseIterable, Sendable {
    case window, panel, item, lineSoftSubtle, line, controlBorder

    public var hex: UInt32 {
        switch self {
        case .window: ThemePalette.window
        case .panel: ThemePalette.panel
        case .item: StateColor.item.rawValue
        case .lineSoftSubtle: StateColor.lineSoftSubtle.rawValue
        case .line: StateColor.line.rawValue
        case .controlBorder: StateColor.controlBorder.rawValue
        }
    }

    init?(_ color: StateColor) {
        switch color {
        case .well: self = .window
        case .item: self = .item
        case .lineSoftSubtle: self = .lineSoftSubtle
        case .line: self = .line
        case .controlBorder: self = .controlBorder
        default: return nil
        }
    }
}

/// Which surface a piece of content sits on: how many rungs of the ladder it stands above the window (the page's background). The Battle Report's
/// group card is on the window, raised to the panel while the pane shows one of its sessions, and a row the pane shows is filled `item`, one more.
///
/// Content draws its ladder colours (a pill's fill, a portrait's border, a rule, an outline) one rung higher for each level the surface is raised, so its
/// contrast against the surface and the hierarchy between its parts are what they are on the window. A colour off the ladder (text, a status or git
/// colour) is not a surface and is not moved; the top rung (`controlBorder`) holds.
public struct SurfaceLevel: Equatable, Comparable, Sendable {
    public let rungs: Int

    public init(rungs: Int) {
        self.rungs = max(rungs, 0)
    }

    public static let onWindow = SurfaceLevel(rungs: 0)
    public static let onPanel = SurfaceLevel(rungs: SurfaceRung.panel.rawValue)
    public static let onItem = SurfaceLevel(rungs: SurfaceRung.item.rawValue)

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rungs < rhs.rungs
    }

    /// The rung content that is `rung` on the window takes on this surface.
    public func lifting(_ rung: SurfaceRung) -> SurfaceRung {
        SurfaceRung(rawValue: min(rung.rawValue + rungs, SurfaceRung.controlBorder.rawValue)) ?? rung
    }

    /// The interaction colour for an outline on this surface, `line` becoming `controlBorder` on any raised one. One that is not on the ladder, or whose
    /// lifted rung is not a `StateColor` (the panel), stays as it is.
    public func lifting(outline color: StateColor) -> StateColor {
        guard let rung = SurfaceRung(color), let lifted = StateColor(rawValue: lifting(rung).hex) else {
            return color
        }
        return lifted
    }

    /// The surface a fill puts its content on: a fill on this surface is at least as high as its own rung, so an `item` fill over the panel is the item level
    /// and no fill leaves the surface as it is.
    public func under(fill: StateColor?) -> SurfaceLevel {
        guard let fill, let rung = SurfaceRung(fill) else { return self }
        return max(self, SurfaceLevel(rungs: rung.rawValue))
    }
}

extension RowLook {
    /// The same look on a raised surface: its outlines (the cursor's and the hover's) step up with the surface so they stay visible against it, the
    /// `line` outline of the window becoming `controlBorder` (as `raisedRest`'s hover outline already is). Fill and text are the look's own marks.
    public func onSurface(_ level: SurfaceLevel) -> RowLook {
        guard level > .onWindow else { return self }
        return RowLook(
            fill: fill, outline: outline.map { level.lifting(outline: $0) }, text: text, meta: meta, icon: icon, iconBorder: iconBorder, bold: bold,
            hoverOutline: level.lifting(outline: hoverOutline)
        )
    }
}
