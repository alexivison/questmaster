import AppKit
import QuestmasterCore
import SwiftUI

enum AppPalette {
    static let window = NSColor(hex: ThemePalette.window)
    static let panel = NSColor(hex: ThemePalette.panel)
    static let item = StateColor.item.color
    static let artifactListColumn = panel
    static let artifactViewerBackground = artifactListColumn
    static let terminal = window
    static let line = StateColor.line.color
    static let lineSoftSubtle = StateColor.lineSoftSubtle.color
    static let controlBorder = StateColor.controlBorder.color
    /// Text outside the lists (status views, the toast, panels, chat, Settings titles and labels), in the text steps:
    /// `text` the selected step, `muted` the body step, `dim` the meta step. List rows use the steps through their looks.
    static let text = StateColor.textSelected.color
    static let muted = StateColor.textBody.color
    static let dim = StateColor.textMeta.color
    /// The label before a value: the Edit Quest sheet's "Size:", the Worker Log chip's "Action:", a filter chip's kind
    /// ("@type"). The meta step, highlighted.
    static let metaHighlighted = StateColor.textMetaHighlighted.color
    /// "On", for toggles only (the action bar). Never selected or focused.
    static let brassActive = StateColor.brassActive.color

    // Ported from internal/palette/palette.go and TUI ANSI semantics.
    static let added = NSColor(hex: 0x7ee787)
    static let deleted = NSColor(hex: 0xff7b72)
    /// Watcher (Session Detail Dock.svg): one green, red and amber, shared by the git state, the review ring, the CI
    /// label and the diff counter, and the indigo of a merged pull request.
    static let gitGreen = NSColor(hex: ThemePalette.gitGreen)
    static let gitRed = NSColor(hex: ThemePalette.gitRed)
    static let gitAmber = NSColor(hex: ThemePalette.gitAmber)
    static let gitMerged = NSColor(hex: ThemePalette.gitMerged)
    static let warn = StateColor.warn.color
    /// A filled health pip on a plate's narration row; an empty one is `panel` and the slits between pips are `well`.
    static let health = StateColor.health.color
    static let well = StateColor.well.color
    /// The one gold: titles (modal titles included), project headers and marks.
    static let accent = StateColor.accent.color

    /// The text colour of an instructions slot's state chip: meta for empty, body for a saved or built-in text, the accent for
    /// unsaved text and the git red for a conflict.
    static func slotChipText(_ tone: InstructionsSlotChip.Tone) -> NSColor {
        switch tone {
        case .meta: return textMeta
        case .body: return textBody
        case .unsaved: return accent
        case .conflict: return gitRed
        }
    }

    static func settingsSwitch(isOn: Bool) -> (track: NSColor, border: NSColor, thumb: NSColor) {
        isOn ? (accent, accent, panel) : (terminal, controlBorder, textBody)
    }

    static let masterRole = NSColor(hex: 0xf2cc60)
    static let workerRole = NSColor(hex: 0xbc8cff)
    static let claude = NSColor(hex: 0xcc785c)
    static let codex = NSColor(hex: 0x1a73e8)
    static let pi = NSColor(hex: 0xa371f7)
    static let trackerWorking = accent
    /// An Attention row's ring and tag (the Battle Report's sidebar): the Blocked, Needs input and Error states' colours, and the gold of a master running low on health.
    static func needsYou(_ kind: NeedsYouItem.Kind) -> NSColor {
        switch kind {
        case .blocked: return trackerBlocked
        case .needsInput: return trackerNeedsInput
        case .error: return trackerError
        case .lowHealth: return accent
        }
    }
    static let trackerBlocked = NSColor(hex: 0xe5534b)
    static let trackerDone = NSColor(hex: 0x57ab5a)
    /// A session compacting its context: the portrait's pulse, and the tag of the Worker Log's compaction lines. A violet, `violet` of
    /// the display colours, taken by no status (gold working, red blocked, green done, blue needs input, orange error, grey idle and
    /// stopped), by neither tag colour in the log (amber working, Possession's teal) nor a PR chip (the merged indigo is bluer).
    static let trackerCompacting = NSColor(hex: 0xb886e6)
    /// Idle and stopped sessions, the "none" display colour, and a shown-but-inert control (the model field's effort
    /// segment when the model reports no levels).
    static let inert = NSColor(hex: ThemePalette.displayColors["none"]!)
    static let trackerNeedsInput = NSColor(hex: 0x58a6ff)
    static let trackerError = NSColor(hex: 0xe8743b)
    /// Chat item tags by RPG rarity. No existing token is close to rare. Epic is the magenta display
    /// colour, kept as its own token so renaming a display colour leaves chat tags alone.
    static let rarityRare = NSColor(hex: 0x006caa)
    static let rarityEpic = NSColor(hex: 0xc578dd)
    /// The Possession theme's teal: a worker running as a TUI. It colours the "Summoner's Will" tag on the Worker Log's mode
    /// lines and the TUI badge on the worker tag. Nothing else is teal, and it is not the teal display colour, so renaming
    /// a display colour leaves it alone.
    static let chatPossession = NSColor(hex: 0x2bb8a3)
    /// The Worker Log's HH:MM times: a step dimmer than `controlBorder` (`#768390`, which they used until 2026-12-07), between it and
    /// `line`, so the time recedes behind the line's text.
    static let chatTime = NSColor(hex: 0x6a7682)
    /// The chat design's Working tag amber. It was borrowed from `trackerNeedsInput` until that became blue.
    static let chatWorking = NSColor(hex: 0xe8b34a)
    /// The black the tracker plates and the selected-session panel shade with, always at a partial opacity.
    static let shadow = NSColor.black
    /// The white highlights and blends lift toward (the item card's bezel, the cast bar's light edge), always partial.
    static let light = NSColor.white
    /// The opaque colour of a mask layer or view: only its alpha counts.
    static let mask = NSColor.black
    /// The one-pixel outline a worker's familiar draws in the Worker Log (`TrackerAvatarSprites`): the darkest tone, so it separates
    /// a familiar from a light master's robe and from a dark master's armour.
    static let familiarOutline = NSColor.black

    /// The text steps at rest: body text, and meta text (hints, placeholders, dates). A highlighted or selected
    /// item's text comes from its state look (`RowLook`, `OutlineLook`), never from here.
    static let textBody = StateColor.textBody.color
    static let textMeta = StateColor.textMeta.color
    /// "Send forth" is gold; "Abandon" is an angular red from deep to bright.
    static let questLogButtonGold = NSColor(hex: 0xa27c2f)
    /// The Codex mark's tint in pill tabs.
    static let agentMarkTint = NSColor(hex: 0xb8b8b8)
    static let questLogButtonDangerDeep = NSColor(hex: 0x703835)
    static let questLogButtonDanger = NSColor(hex: 0xb34640)
    /// The user's parchment colours: paper, its shade, the fold browns and the highlights.
    static let parchment = NSColor(hex: 0xf5e8bd)
    static let parchmentShade = NSColor(hex: 0xebd49e)
    static let parchmentInk = NSColor(hex: 0x4a302b)
    static let parchmentRust = NSColor(hex: 0x70302b)
    static let parchmentPlum = NSColor(hex: 0x422b3d)
    static let parchmentHighlight = NSColor(hex: 0xffffeb)
    static let parchmentHighlightWarm = NSColor(hex: 0xfffff0)
    static let parchmentWhite = NSColor.white
    /// The tracker header wordmark's inks (`Tracker Header.svg`): the gold of the Q and the letters, the steel of the Q's
    /// tail, and the Q's blue gem, each with its light and dark.
    static let wordmarkGold = NSColor(hex: 0xd3a755)
    static let wordmarkGoldLight = NSColor(hex: 0xeed795)
    static let wordmarkGoldDark = NSColor(hex: 0xb3853b)
    static let wordmarkGoldShade = NSColor(hex: 0x4b300e)
    static let wordmarkGoldDeep = NSColor(hex: 0x221508)
    static let wordmarkSteel = NSColor(hex: 0x7f828d)
    static let wordmarkSteelLight = NSColor(hex: 0xbec1b8)
    static let wordmarkSteelDark = NSColor(hex: 0x43444a)
    static let wordmarkGem = NSColor(hex: 0x358bea)
    static let wordmarkGemDark = NSColor(hex: 0x084294)
    static let wordmarkGemLight = NSColor(hex: 0x7fcdfe)

    static let displayColorNames = ThemePalette.displayColors.mapValues { NSColor(hex: $0) }

    static func agent(_ name: String) -> NSColor {
        agent(AgentKind(name: name))
    }

    static func agent(_ kind: AgentKind) -> NSColor {
        switch kind {
        case .claude:
            return claude
        case .codex:
            return codex
        case .pi:
            return pi
        case .shell:
            return muted
        case .unknown:
            return muted
        }
    }

    static func status(_ state: String) -> NSColor {
        status(SessionActivityStatusKind(status: state))
    }

    static func status(_ kind: SessionActivityStatusKind) -> NSColor {
        switch kind {
        case .working:
            return masterRole
        case .blocked:
            return deleted
        case .done:
            return added
        case .stopped:
            return dim
        case .other:
            return muted
        }
    }

    static func displayColor(_ value: String) -> NSColor? {
        if let color = NSColor(cssHex: value) {
            return color
        }
        return displayColorName(value)
    }

    static func displayColorName(_ value: String) -> NSColor? {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !name.isEmpty else {
            return nil
        }
        return displayColorNames[name]
    }

    /// Project names share the tracker's readable project tint, with the row's own text step as a fallback.
    static func projectLabel(_ value: String, fallback: NSColor) -> NSColor {
        displayColor(value).map(TrackerNameplateColor.barLightness) ?? fallback
    }

}

/// How far a surface floats above what is under it, drawn as a drop shadow in `AppPalette.shadow`. A shadow comes from
/// one of these levels, never from numbers at the call site. `blur` is the design tool's (twice the Gaussian's standard
/// deviation); SwiftUI, Core Animation and Canvas take the deviation itself, so they get `sigma`.
struct Elevation {
    let opacity: CGFloat
    let blur: CGFloat
    /// Points down.
    let drop: CGFloat

    /// Everything that floats at panel level, kept tight for a flat look: the tracker's plates and discs, every
    /// dropdown, the dock's panels, the action bar header and the toast.
    static let raised = Elevation(opacity: 0.35, blur: 4, drop: 1.5)
    /// Every in-window modal, the Quest Log included.
    static let modal = Elevation(opacity: 0.45, blur: 30, drop: 10)

    var color: NSColor { AppPalette.shadow.withAlphaComponent(opacity) }
    var sigma: CGFloat { blur / 2 }
    /// How far the shadow reaches past its shape's edge: three deviations and the drop.
    var bleed: CGFloat { 3 * sigma + drop }
}

/// An inner shadow: the one shadow that belongs inside its shape's clip. It darkens the shape's own edge, `depth` points
/// deep (the design tool's inner-shadow spread), black at `opacity`, blurred like an `Elevation` (`blur` is the design
/// tool's, twice the Gaussian's deviation, and `sigma` what Core Graphics, Core Animation and Canvas take). Drawn over what
/// it shades (`GraphicsContext.fillInnerShadow`), never at the call site with numbers of its own.
struct Recess {
    let opacity: CGFloat
    let blur: CGFloat
    let depth: CGFloat

    /// The portrait discs of the sheets (Class & Title.svg): the edge 3 deep, softly, a fifth black.
    static let portrait = Recess(opacity: 0.2, blur: 1, depth: 3)
    /// The artifact card's icon tile, matching the inset edge in its SVG.
    static let listItemIcon = Recess(opacity: 0.2, blur: 1, depth: 2)

    var color: NSColor { AppPalette.shadow.withAlphaComponent(opacity) }
    var sigma: CGFloat { blur / 2 }
}

enum AppFonts {
    // Every UI font is monospaced and follows the user's Ghostty font-family at Questmaster's own size, weight
    // and style. A family that lacks the requested weight or italic falls back to the system monospaced font
    // at that weight and style, so a missing face never renders as the wrong one. Serif and proportional system
    // fonts are not used for UI text.
    static let mono = monospaced(size: 12.5)
    static let monoSmall = monospaced(size: 11)
    static let monoBold = monospaced(size: 12.5, weight: .semibold)

    static func monospaced(size: CGFloat, weight: NSFont.Weight = .regular, italic: Bool = false) -> NSFont {
        font(family: GhosttyFontFamily.resolved, size: size, weight: weight, italic: italic)
    }

    /// `family`'s face at this size, weight and style, or the system monospaced font when the family has none.
    static func font(family: String?, size: CGFloat, weight: NSFont.Weight, italic: Bool) -> NSFont {
        if let family, let font = GhosttyFontFamily.face(family: family, size: size, weight: weight, italic: italic) {
            return font
        }
        return systemMonospaced(size: size, weight: weight, italic: italic)
    }

    private static func systemMonospaced(size: CGFloat, weight: NSFont.Weight, italic: Bool) -> NSFont {
        let upright = NSFont.monospacedSystemFont(ofSize: size, weight: weight)
        guard italic, let font = NSFont(descriptor: upright.fontDescriptor.withSymbolicTraits(.italic), size: size) else {
            return upright
        }
        return font
    }

    static let body = monospaced(size: 13)
    static let bodyBold = monospaced(size: 13, weight: .semibold)
    /// Every dock and modal title (`PanelTitle`), as artifacts.svg sets the dock's: 14pt bold, title case, in the one gold.
    static let panelTitle = monospaced(size: 14, weight: .bold)
    /// Small caps-style modal field labels (e.g. "Path", "Agent").
    static let modalLabel = monospaced(size: 10, weight: .semibold)
    /// Italic flavor/helper text next to modal fields.
    static let modalHelper = monospaced(size: 11.5, italic: true)
    /// Card-style list row titles (Tracker sessions, quests, artifacts).
    static let itemTitle = monospaced(size: 12.5, weight: .semibold)
    /// Artifact row titles at 12pt, as artifact-item-v2.svg sets them; never bold (bold means selected).
    static let artifactTitle = monospaced(size: 12)
    static let dockTabTitle = monospaced(size: 12, weight: .semibold)
    static let modalButtonLabel = monospaced(size: 12.5, weight: .semibold)
    /// Sectioned-list group titles (e.g. the repo name above a Tracker group).
    static let sectionTitle = monospaced(size: 11, weight: .semibold)
    /// Settings' type: a 14pt bold page title in the selected text colour; 12pt regular row labels and slot names in `textBody`; a
    /// 12pt semibold group label in the accent (the tracker's title weight); 11pt for descriptions, a page's subtitle, a group's
    /// scope and captions in `textMeta`; 11pt semibold for its buttons; and 10pt semibold for the sidebar's group labels.
    static let settingsPageTitle = monospaced(size: 14, weight: .bold)
    static let settingsText = monospaced(size: 12)
    static let settingsDetail = monospaced(size: 11)
    static let settingsGroupTitle = monospaced(size: 12, weight: .semibold)
    static let settingsSubheading = monospaced(size: 12, weight: .semibold)
    static let settingsButton = monospaced(size: 11, weight: .semibold)
    static let settingsSidebarGroup = monospaced(size: 11, weight: .semibold)

    /// The Battle Report's master title, 15pt bold as the v8 design sets it.
    static let dashboardTitle = monospaced(size: 15, weight: .bold)

    /// Worker chat lines at the design's 12pt.
    static let chat = monospaced(size: 12)
    static let chatName = monospaced(size: 12, weight: .bold)
    /// The time under a dock chat entry, as the v6 chat design draws it: smaller than the text.
    static let chatTime = monospaced(size: 10)
    /// A Battle Report chat entry's text, 11pt as the v8 design sets it (the Worker Log's lines stay at 12).
    static let dashboardChat = monospaced(size: 11)
    static let dashboardChatName = monospaced(size: 11, weight: .bold)
    /// A pull request line and an artifact line, in a group's right column and in the detail pane's sections: 12pt, as the master's message and the Log beside them
    /// (the worker's log lines stay at `dashboardChat`'s 11).
    static let dashboardItem = monospaced(size: 12)
    /// The master Log's text (the chat's Markdown and the latest-message fallback in its place) and a master row's message beside its portrait, 12pt as the
    /// Worker Log dock sets it, a size up from the rest of the Battle Report because the user reads it most.
    static let dashboardLog = monospaced(size: 12)
    static let dashboardLogMessage = monospaced(size: 12, italic: true)

    /// Tracker plate titles at 12pt semibold, as the plate SVGs set them.
    static let trackerTitle = monospaced(size: 12, weight: .semibold)
    /// The selected-session panel's title at 12pt bold, as its SVG sets it.
    static let trackerPanelTitle = monospaced(size: 12, weight: .bold)
    /// Plate snippets at 11pt italic, as main set them.
    static let trackerSummary = monospaced(size: 11, italic: true)
    /// The worker item's narration strip (`model · effort` and the session id): the snippets' size, upright.
    static let workerStrip = monospaced(size: 11)
    /// The elapsed time on the plates: the snippets' size, upright (2026-10-23).
    static let trackerTime = monospaced(size: 11)
    /// Tracker section titles.
    static let trackerSectionTitle = monospaced(size: 12, weight: .semibold)

    /// The Quest Log design's sizes: 12pt list rows (bold when selected), page text and buttons, a 14pt bold
    /// page title. The filter, section titles and the footer use `monoSmall`.
    static let questLogRow = monospaced(size: 12)
    static let questLogBody = monospaced(size: 12)
    static let questLogRowSelected = monospaced(size: 12, weight: .bold)
    static let questLogTitle = monospaced(size: 14, weight: .bold)
    /// A Quest Log row's tag chip.
    static let questTag = monospaced(size: 10)
    static let questLogButton = monospaced(size: 12, weight: .bold)
    /// A selection chip's value: the current selection, in bold.
    static let chipValue = monospaced(size: 12, weight: .bold)
    /// The pill tabs' labels.
    static let pillTab = monospaced(size: 10)
    /// The Settings sidebar's tabs, at the page's text size.
    static let pillTabLarge = monospaced(size: 12)
    /// The Worker Log's worker tabs in the feed's own chat font, 12pt; bold when selected, which keeps the advance.
    static let workerTab = chat
    static let workerTabSelected = chatName
}

extension StateColor {
    var color: NSColor { NSColor(hex: rawValue) }
}

/// The ladder colours of a surface raised `level` rungs above the window (`SurfaceLevel`): what content drawn in `AppPalette.panel`, `.lineSoftSubtle` and the like at
/// the window takes on that surface, so a pill, a portrait's border or a rule keeps its contrast against a raised background. On the window these are `AppPalette`'s own.
extension SurfaceLevel {
    var window: NSColor { NSColor(hex: lifting(.window).hex) }
    var panel: NSColor { NSColor(hex: lifting(.panel).hex) }
    var item: NSColor { NSColor(hex: lifting(.item).hex) }
    var lineSoftSubtle: NSColor { NSColor(hex: lifting(.lineSoftSubtle).hex) }
    var line: NSColor { NSColor(hex: lifting(.line).hex) }
    var controlBorder: NSColor { NSColor(hex: lifting(.controlBorder).hex) }
}

private struct SurfaceLevelKey: EnvironmentKey {
    static let defaultValue = SurfaceLevel.onWindow
}

extension EnvironmentValues {
    /// The surface the view's content sits on. A container that draws a raised background (the Battle Report's lit group card, a row's `item` fill) sets it, and
    /// the pieces that read `AppPalette`'s ladder greys take them from it (`SurfaceLevel`). The window by default.
    var surfaceLevel: SurfaceLevel {
        get { self[SurfaceLevelKey.self] }
        set { self[SurfaceLevelKey.self] = newValue }
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xff) / 255,
            green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255,
            alpha: alpha
        )
    }

    convenience init?(cssHex value: String) {
        var raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix("#") {
            raw.removeFirst()
        }
        guard raw.count == 6, let hex = UInt32(raw, radix: 16) else {
            return nil
        }
        self.init(hex: hex)
    }
}

extension TrackerAvatarColour {
    /// A class's lid colour, read from its `animation.json`, as Core Animation takes it.
    var cgColor: CGColor { NSColor(hex: rgb).cgColor }
}
