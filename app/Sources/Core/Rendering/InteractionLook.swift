import Foundation

/// Relative luminance for the shared interaction-state colours.
extension StateColor {
    /// WCAG relative luminance, 0 (black) to 1 (white).
    public var luminance: Double {
        func linear(_ shift: UInt32) -> Double {
            let value = Double((rawValue >> shift) & 0xff) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
    }
}

/// A list row in one state. The keys move the cursor, a click acts, and the pointer only shows the hover look on the
/// row under it (the focused tracker aside: there hover moves the cursor).
public struct RowLook: Equatable, Sendable {
    /// No fill shows the list's own background.
    public let fill: StateColor?
    /// A 1pt outline inside the row's shape. The hover look draws one (`line`), and so do a shell row's cursor looks
    /// (`controlBorder`: `shellCursor`, and `shellSelectedCursor` over its fill); no other look does.
    public let outline: StateColor?
    public let text: StateColor
    public let meta: StateColor
    public let icon: StateColor
    public let iconBorder: StateColor
    /// Bold means selected, so only a lasting-selection row is ever bold.
    public let bold: Bool
    /// The outline a resting row of this look shows under the pointer: `line`, but brighter on a raised surface.
    public let hoverOutline: StateColor
    /// The fill a resting row of this look shows under the pointer, with its hover outline; nil for none (the standard hover is an outline alone).
    public let hoverFill: StateColor?

    public init(
        fill: StateColor?,
        outline: StateColor?,
        text: StateColor,
        meta: StateColor,
        icon: StateColor,
        iconBorder: StateColor,
        bold: Bool,
        hoverOutline: StateColor = .line,
        hoverFill: StateColor? = nil
    ) {
        self.fill = fill
        self.outline = outline
        self.text = text
        self.meta = meta
        self.icon = icon
        self.iconBorder = iconBorder
        self.bold = bold
        self.hoverOutline = hoverOutline
        self.hoverFill = hoverFill
    }

    public static let rest = RowLook(fill: nil, outline: nil, text: .textBody, meta: .textMeta, icon: .textMeta, iconBorder: .line, bold: false)
    public static let highlighted = RowLook(
        fill: .item, outline: nil, text: .textSelected, meta: .textMetaHighlighted, icon: .textSelected, iconBorder: .controlBorder, bold: false
    )
    /// The highlight while its area doesn't have focus: one step dimmer, not hidden (artifacts.svg).
    public static let highlightedUnfocused = RowLook(
        fill: .item, outline: nil, text: .textBody, meta: .textMeta, icon: .textBody, iconBorder: .controlBorder, bold: false
    )
    /// Under the pointer: a 1pt `line` outline and no fill, text and icon as at rest. Every other lit look is filled, so
    /// the row the keys picked never reads like the row under the pointer.
    public static let hovered = RowLook(fill: nil, outline: .line, text: .textBody, meta: .textMeta, icon: .textMeta, iconBorder: .line, bold: false)
    public static let selected = RowLook(
        fill: .item, outline: nil, text: .textSelected, meta: .textMetaHighlighted, icon: .textSelected, iconBorder: .controlBorder, bold: true
    )

    /// The Battle Report's row that is both the cursor and the session the pane shows: the shown row's `item` fill with the cursor's `line`
    /// outline (`hovered`) on top. The two marks are the two roles, so a row in both wears both.
    public static let shownCursor = RowLook(
        fill: .item, outline: .line, text: .textSelected, meta: .textMetaHighlighted, icon: .textSelected, iconBorder: .controlBorder, bold: false
    )

    /// A row on a raised surface (the Worker Log filter's dropdown, drawn in `item`): at rest, as `rest`.
    public static let raisedRest = RowLook(
        fill: nil, outline: nil, text: .textBody, meta: .textMeta, icon: .textMeta, iconBorder: .line, bold: false, hoverOutline: .controlBorder
    )
    /// The cursor on a raised surface: `item` would vanish there, so the fill steps up to `line`. Text as in `highlighted`.
    public static let raisedHighlighted = RowLook(
        fill: .line, outline: nil, text: .textSelected, meta: .textMetaHighlighted, icon: .textSelected, iconBorder: .controlBorder, bold: false, hoverOutline: .controlBorder
    )

    /// The same look with its icon warning, in every state.
    public var warned: RowLook {
        RowLook(fill: fill, outline: outline, text: text, meta: meta, icon: .warn, iconBorder: iconBorder, bold: bold, hoverOutline: hoverOutline, hoverFill: hoverFill)
    }

    /// The same look for a row whose file is missing: its icon warns in every state.
    public var missingFile: RowLook { warned }

    /// The same look for a row whose data is out of date: its text and icon drop to the meta step.
    public var dimmed: RowLook {
        RowLook(fill: fill, outline: outline, text: meta, meta: meta, icon: meta, iconBorder: iconBorder, bold: bold, hoverOutline: hoverOutline, hoverFill: hoverFill)
    }

    /// A pick-to-open row (artifacts, dropdowns, filter suggestions): picking it opens it, so it is never selected.
    public static func pick(highlighted: Bool, areaFocused: Bool) -> RowLook {
        guard highlighted else { return .rest }
        return areaFocused ? .highlighted : .highlightedUnfocused
    }

    /// A pick row on a raised surface: the dropdown has the keys whenever it shows, so the highlight is never dimmed.
    public static func raisedPick(highlighted: Bool) -> RowLook {
        guard highlighted else { return .raisedRest }
        return .raisedHighlighted
    }

    /// A lasting-selection row (the Quest Log): the highlight is the selection.
    public static func lasting(selected: Bool) -> RowLook {
        selected ? .selected : .rest
    }

    /// A pure cursor row, with no lasting selection and no designed unfocused state (the tracker's, Watcher's):
    /// it shows only while its area has the keys, and its cursor shows again where it was when they come back.
    public static func cursor(highlighted: Bool, areaFocused: Bool) -> RowLook {
        PlateBand.showsCursor(highlighted: highlighted, areaFocused: areaFocused) ? .highlighted : .rest
    }

    /// The same look wearing `fill`, in place of its own.
    public func filled(_ fill: StateColor) -> RowLook {
        RowLook(fill: fill, outline: outline, text: text, meta: meta, icon: icon, iconBorder: iconBorder, bold: bold, hoverOutline: hoverOutline, hoverFill: hoverFill)
    }

    /// The same look that takes `fill` under the pointer, with its hover outline.
    public func hoverFilled(_ fill: StateColor) -> RowLook {
        RowLook(fill: self.fill, outline: outline, text: text, meta: meta, icon: icon, iconBorder: iconBorder, bold: bold, hoverOutline: hoverOutline, hoverFill: fill)
    }

    /// This look with the pointer over the row: an unfilled, unoutlined (resting) row gains its hover outline (`line`, or
    /// `controlBorder` on a raised surface), and its `hoverFill` if it has one, and keeps its own colours, a missing file's warning icon included; a
    /// highlighted, selected or already outlined one (a shell's cursor) keeps its look.
    public func underPointer(_ pointerOver: Bool) -> RowLook {
        guard pointerOver, fill == nil, outline == nil else {
            return self
        }
        return RowLook(fill: hoverFill, outline: hoverOutline, text: text, meta: meta, icon: icon, iconBorder: iconBorder, bold: bold, hoverOutline: hoverOutline, hoverFill: hoverFill)
    }

    /// The artifact, quest and project cards keep their fill and border at rest. Hover only lifts the border;
    /// the cursor and selection also keep their own brighter text and icon, and only a lasting selection is bold.
    public func listItem(underPointer: Bool) -> RowLook {
        RowLook(
            fill: .item,
            outline: outline != nil || fill != nil || underPointer ? .controlBorder : .line,
            text: text, meta: meta, icon: icon, iconBorder: iconBorder, bold: bold,
            hoverOutline: .controlBorder
        )
    }
}

/// A tab's, a field's or a frame's outline, label and, for a pill tab, fill.
public struct OutlineLook: Equatable, Sendable {
    public let border: StateColor
    public let label: StateColor
    /// A pill tab's fill: `item` at rest, and `line` while highlighted or selected, so the pill reads raised over
    /// the panel. Nil for an outline with no fill (a field, a dock frame).
    public let fill: StateColor?
    /// A highlighted or selected tab's disc sinks to the panel colour (new-session.svg); a resting disc is `item`.
    public let recessed: Bool

    public init(border: StateColor, label: StateColor, fill: StateColor? = nil, recessed: Bool) {
        self.border = border
        self.label = label
        self.fill = fill
        self.recessed = recessed
    }

    public static let tabRest = OutlineLook(border: .line, label: .textBody, fill: .item, recessed: false)
    /// Highlighted or selected: the pill is raised in `line`. Tabs carry no gold or brass.
    public static let tabSelected = OutlineLook(border: .controlBorder, label: .textSelected, fill: .line, recessed: true)
    public static let tabSelectedUnfocused = OutlineLook(border: .controlBorder, label: .textBody, fill: .line, recessed: true)
    public static let fieldRest = OutlineLook(border: .line, label: .textBody, recessed: false)
    public static let fieldFocused = OutlineLook(border: .controlBorder, label: .textBody, recessed: false)
    /// A field that takes no input for now (a send in flight): the border drops to the `item` grey and the text to meta, as a disabled
    /// button's border and label do. Focus does not lift it: the keys may stay in the field, but it shows that it is not taking them.
    public static let fieldDisabled = OutlineLook(border: .item, label: .textMeta, recessed: false)
    /// A dock's 2pt frame: it lifts one step while the dock has keyboard focus.
    public static let frameRest = OutlineLook(border: .lineSoftSubtle, label: .textBody, recessed: false)
    public static let frameFocused = OutlineLook(border: .controlBorder, label: .textBody, recessed: false)

    /// The keys and a click move a tab row's selection; an unfocused row dims it one step. A resting pill tab is
    /// `item` filled, so the pointer adds no hover look.
    public static func tab(selected: Bool, areaFocused: Bool) -> OutlineLook {
        guard selected else { return .tabRest }
        return areaFocused ? .tabSelected : .tabSelectedUnfocused
    }

    public static func field(focused: Bool, disabled: Bool = false) -> OutlineLook {
        guard !disabled else { return .fieldDisabled }
        return focused ? .fieldFocused : .fieldRest
    }

    public static func frame(focused: Bool) -> OutlineLook {
        focused ? .frameFocused : .frameRest
    }
}

/// A text tab (the Worker Log's worker tabs): no outline or fill, only its label changes. At rest the label is meta
/// text; the pointer lights it to body text; the selected tab is bold in the label colour of a selected pill tab, which
/// dims one step while its area has no keys. The pointer adds nothing to the selected tab.
public struct TextTabLook: Equatable, Sendable {
    public let label: StateColor
    /// Bold means selected.
    public let bold: Bool

    public static let rest = TextTabLook(label: .textMeta, bold: false)
    public static let hovered = TextTabLook(label: .textBody, bold: false)

    public static func tab(selected: Bool, areaFocused: Bool, underPointer: Bool) -> TextTabLook {
        guard selected else {
            return underPointer ? .hovered : .rest
        }
        return TextTabLook(label: OutlineLook.tab(selected: true, areaFocused: areaFocused).label, bold: true)
    }
}

/// A multi-selection mark (the artifacts' delete selection): the one gold when marked.
public enum MarkLook {
    public static func color(marked: Bool) -> StateColor {
        marked ? .accent : .textMetaHighlighted
    }
}

/// The "on" look of a toggle that is on (caffeinate): the brass inner glow band inside the edge, with the working spinner
/// turning round the edge. Nothing else about the control changes.
public struct OnLook: Equatable, Sendable {
    /// The glow's colour, drawn at `glowOpacity`.
    public let glow: StateColor
    /// The glow's opacity; 0 draws none.
    public let glowOpacity: Double
    /// Whether the working spinner turns round the edge.
    public let spins: Bool

    public static let off = OnLook(glow: .brassActive, glowOpacity: 0, spins: false)
    public static let on = OnLook(glow: .brassActive, glowOpacity: 0.15, spins: true)

    public static func of(_ isOn: Bool) -> OnLook {
        isOn ? .on : .off
    }
}

/// An action-bar button, in one state. A button whose panel shows (`active`) or whose toggle is on (caffeinate) is raised:
/// an `item` tile, a `line` border and the filled glyph. Any other button is recessed in `well`, with a `lineSoftSubtle`
/// border and the line glyph. Under the pointer the border steps up one rung (`lineSoftSubtle` to `line`, `line` to
/// `controlBorder`) and a recessed button's icon lights to `textSelected`. A raised button's icon keeps its own colour:
/// `textSelected` when active, and `accent`, the one gold, when a toggle is on. The `OnLook` rides on top of a toggle that is on.
public struct ActionBarButtonLook: Equatable, Sendable {
    public let fill: StateColor
    public let border: StateColor
    public let icon: StateColor
    /// The filled glyph (the raised look) or the line glyph.
    public let filled: Bool
    public let on: OnLook

    public static func of(active: Bool, on: Bool, hovered: Bool) -> ActionBarButtonLook {
        guard active || on else {
            return ActionBarButtonLook(
                fill: .well, border: hovered ? .line : .lineSoftSubtle, icon: hovered ? .textSelected : .textMeta, filled: false, on: .off
            )
        }
        return ActionBarButtonLook(
            fill: .item, border: hovered ? .controlBorder : .line, icon: on ? .accent : .textSelected, filled: true, on: OnLook.of(on)
        )
    }
}

/// The band around a tracker plate. The plates keep their own art; only the band follows the shared highlight.
public enum PlateBand {
    /// The tracker's cursor is a pure cursor, with no lasting selection, and the tracker's design has no unfocused
    /// state for it: it shows while the tracker has keys and hides when they leave. While the tracker has keys, hover
    /// moves the cursor; while it doesn't, the plate under the pointer shows the hover band and the cursor stays.
    public static func showsCursor(highlighted: Bool, areaFocused: Bool) -> Bool {
        highlighted && areaFocused
    }

    /// The recolour hint has its own accent band, so the plate being edited never reads as hovered or selected. The
    /// hover band is one step below the cursor's.
    public static func color(showsCursor: Bool, pointerOver: Bool, recoloring: Bool) -> StateColor? {
        if recoloring { return .accent }
        if showsCursor { return .textSelected }
        return pointerOver ? .controlBorder : nil
    }
}

/// The pointer moves a list's cursor only in the focused tracker, and a cursor the pointer moved is already under it,
/// so its list doesn't scroll to it. Every other cursor change (the keys) scrolls.
public struct PointerCursor: Equatable, Sendable {
    private var pointerMovedTo: String?

    public init() {}

    public mutating func pointerMoved(to id: String) {
        pointerMovedTo = id
    }

    public enum ScrollStep: Equatable, Sendable {
        case scroll
        /// The pointer made this change: don't scroll, and drop a key scroll still queued, which would slide the row
        /// out from under the pointer.
        case cancelQueued
    }

    /// What a list does with its new cursor `id`. A change the pointer made doesn't scroll, once.
    public mutating func scrollStep(to id: String?) -> ScrollStep {
        guard let id, id == pointerMovedTo else {
            return .scroll
        }
        pointerMovedTo = nil
        return .cancelQueued
    }
}

/// The Projects list's interaction looks. Its scooped cards supply the resting fill and border through `listItem`;
/// arranging changes the controls, while the cursor keeps the same look in both modes.
extension RowLook {
    public static let projectRest = RowLook(fill: nil, outline: nil, text: .textBody, meta: .textMeta, icon: .textMeta, iconBorder: .line, bold: false)

    public static let projectCursor = RowLook(
        fill: .item, outline: .controlBorder, text: .textSelected, meta: .textMetaHighlighted, icon: .textSelected, iconBorder: .controlBorder, bold: false
    )

    public static func project(highlighted: Bool) -> RowLook {
        highlighted ? projectCursor : projectRest
    }

    /// A folder without a project (settings-projects Folders): the project row's shape with its text dimmed to meta.
    /// Its cursor is the project cursor, so the one highlight reads the same down both groups.
    public static let folderRest = RowLook(fill: nil, outline: nil, text: .textMeta, meta: .textMeta, icon: .textMeta, iconBorder: .line, bold: false)

    public static func folder(highlighted: Bool) -> RowLook {
        highlighted ? projectCursor : folderRest
    }
}
