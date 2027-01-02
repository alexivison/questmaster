// Generated from internal/palette/palette.json by go generate ./internal/palette.
// Do not edit; update the JSON and regenerate.

/// Shared sRGB colours used by the app and tmux.
public enum ThemePalette {
    public static let agentAntigravity: UInt32 = 0x3186ff
    public static let gitAmber: UInt32 = 0xd9a441
    public static let gitGreen: UInt32 = 0x8cc265
    public static let gitMerged: UInt32 = 0x7a7af0
    public static let gitRed: UInt32 = 0xdf6567
    public static let panel: UInt32 = 0x252a31
    public static let window: UInt32 = 0x1c2128

    /// The display colours in picker order, without "none": the base hues, then a bright and a dark version of each.
    public static let displayColorOrder: [String] = [
        "blue",
        "green",
        "yellow",
        "magenta",
        "cyan",
        "red",
        "orange",
        "gold",
        "lime",
        "teal",
        "sky",
        "indigo",
        "violet",
        "pink",
        "bright-blue",
        "bright-green",
        "bright-yellow",
        "bright-magenta",
        "bright-cyan",
        "bright-red",
        "bright-orange",
        "bright-gold",
        "bright-lime",
        "bright-teal",
        "bright-sky",
        "bright-indigo",
        "bright-violet",
        "bright-pink",
        "dark-blue",
        "dark-green",
        "dark-yellow",
        "dark-magenta",
        "dark-cyan",
        "dark-red",
        "dark-orange",
        "dark-gold",
        "dark-lime",
        "dark-teal",
        "dark-sky",
        "dark-indigo",
        "dark-violet",
        "dark-pink",
    ]

    public static let displayColors: [String: UInt32] = [
        "blue": 0x4d9bf0,
        "bright-blue": 0x7ab8fe,
        "bright-cyan": 0x7ed1dd,
        "bright-gold": 0xf0cf75,
        "bright-green": 0x7fc57f,
        "bright-indigo": 0x969bfe,
        "bright-lime": 0xaedd8e,
        "bright-magenta": 0xdd9bf2,
        "bright-orange": 0xf6a96c,
        "bright-pink": 0xfb9dcb,
        "bright-red": 0xf97c71,
        "bright-sky": 0x7ccffb,
        "bright-teal": 0x6ad2bf,
        "bright-violet": 0xd1a7fa,
        "bright-yellow": 0xf1c374,
        "cyan": 0x4fb6c4,
        "dark-blue": 0x1d6fc1,
        "dark-cyan": 0x128a98,
        "dark-gold": 0xa88604,
        "dark-green": 0x298030,
        "dark-indigo": 0x5955c7,
        "dark-lime": 0x629639,
        "dark-magenta": 0x984daf,
        "dark-orange": 0xaf5f03,
        "dark-pink": 0xb54f85,
        "dark-red": 0xbe2c2a,
        "dark-sky": 0x0b87b8,
        "dark-teal": 0x0a8978,
        "dark-violet": 0x8d5bb8,
        "dark-yellow": 0xaa7904,
        "gold": 0xd7b13d,
        "green": 0x57ab5a,
        "indigo": 0x7a7af0,
        "lime": 0x8cc265,
        "magenta": 0xc578dd,
        "none": 0x6f757c,
        "orange": 0xe0883b,
        "pink": 0xe57ab0,
        "red": 0xe5534b,
        "sky": 0x4cb3e6,
        "teal": 0x2bb8a3,
        "violet": 0xb886e6,
        "yellow": 0xd9a441,
    ]
}

/// The colours used by interaction-state looks.
public enum StateColor: UInt32, CaseIterable, Sendable {
    /// Panel and dock frames at rest, and an inactive action-bar button's border.
    case lineSoftSubtle = 0x3a414a
    /// Outlines at rest, every divider inside a row, and a raised action-bar button's border at rest. Never a hover or cursor mark: that is `controlBorder`.
    case line = 0x474f59
    /// A surface-ladder grey between `line` and `controlBorder`, for a dot on the Battle Report's lit card. Not a resting colour: `SurfaceLevel` picks it.
    case lineStrong = 0x4f5863
    /// A surface-ladder grey above `lineStrong`, for a hairline or rule on the Battle Report's highlighted row. Not a resting colour: `SurfaceLevel` picks it.
    case lineStronger = 0x58616c
    /// The surface-ladder grey just under `controlBorder`, for a dot on the Battle Report's highlighted row. Not a resting colour: `SurfaceLevel` picks it.
    case lineStrongest = 0x646f7b
    /// A highlighted or selected row's fill, and a raised action-bar button's fill (active or on).
    case item = 0x30363e
    /// An inactive action-bar button's recessed fill, and the slits between health pips: the window colour, a step darker than the bar.
    case well = 0x1c2128
    /// The one highlight border: every hover and cursor outline, a selected or highlighted outline, a focused field's border, and an action-bar button's border under the pointer.
    case controlBorder = 0x768390
    /// Meta text at rest (dates, projects, placeholders, hints). The terminal theme's white (ANSI 7).
    case textMeta = 0x8d9aa8
    /// Meta text on a highlighted row in a focused area. The one step between the terminal's white and foreground.
    case textMetaHighlighted = 0x9da7b1
    /// Body text at rest. The terminal theme's foreground.
    case textBody = 0xadbac7
    /// Text on a highlighted or selected item. Bold on top of it means selected, in a lasting-selection list only.
    /// The terminal theme's bright white (ANSI 15).
    case textSelected = 0xc4d0dc
    /// The one gold: titles, project headers and marks, and the icon of a toggle that is on (the caffeinate bolt). Never selection or focus.
    case accent = 0xd7b13d
    /// "On", for toggles only (the action bar's inner glow).
    case brassActive = 0xa58961
    /// A warning: a missing file's icon, in every state.
    case warn = 0xd29922
    /// A filled health pip on a tracker plate's narration row. Empty pips take `panel`, the row's own colour, and the slits between pips take `well`.
    case health = 0x7a324c
}
