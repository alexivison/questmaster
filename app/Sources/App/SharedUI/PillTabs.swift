import AppKit
import QuestmasterCore
import SwiftUI

/// Pill tabs (new-session.svg's agent tabs, settings-models.svg's agent tabs and sidebar): a 25-high pill
/// with scalloped ends, a 30pt disc holding the icon 10 in, and the 10pt label on a baseline 16.5 down,
/// 45 in. A tab without an icon has no disc: the pill alone, its label centred on
/// the same baseline. It draws its `OutlineLook`: the pill in its fill (`item` at rest, `line` while highlighted or
/// selected), the outline and disc ring in its border colour, the label in its label colour, and a highlighted or
/// selected tab's disc recessed to the panel colour. It is one accessibility
/// element: its label, "Selected" as the value while selected, and its help. A tab without an icon fills the width it is given, or
/// takes `width` when the row sizes its tabs to their labels (the Worker Log's).
struct PillTab: View {
    let title: String
    let icon: NSImage?
    let look: OutlineLook
    let selected: Bool
    let help: String
    let accessibilityLabel: String
    var width: CGFloat?
    /// A short meta word or count at the pill's right end ("off", a project count). A tab with a disc only.
    var badge: String?
    /// A gold dot at the pill's right end, before the badge: something here waits (unsaved instructions).
    var marked = false
    /// The pill, disc and label sizes: `.regular` everywhere but Settings, whose tabs use `.large`.
    var size = PillTabMetrics.Size.regular

    var body: some View {
        tab
            .help(help)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityValue([selected ? "Selected" : nil, marked ? "Unsaved instructions" : nil].compactMap { $0 }.joined(separator: ", "))
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder
    private var tab: some View {
        if icon == nil {
            pill
                .overlay {
                    BaselineText(title, font: size.font, color: labelColor, baseline: size.labelBaseline)
                        .lineLimit(1)
                }
                .frame(maxWidth: width == nil ? .infinity : nil)
                .frame(width: width)
                .contentShape(PillTabShape())
        } else {
            withDisc
        }
    }

    private var pill: some View {
        PillTabShape()
            .fill(look.fill?.color.swiftUI ?? Color.clear)
            .overlay(PillTabShape().stroke(borderColor.swiftUI, lineWidth: 2 * Token.Size.divider))
            .clipShape(PillTabShape())
            .frame(height: size.height)
    }

    private var withDisc: some View {
        ZStack(alignment: .topLeading) {
            pill
                .offset(y: size.discOverhang)
            disc
                .offset(x: PillTabMetrics.discLead)
            BaselineText(title, font: size.font, color: labelColor, baseline: size.labelBaseline + size.discOverhang)
                .lineLimit(1)
                .offset(x: size.labelLead)
            trailingMarks
                .frame(maxWidth: .infinity, alignment: .trailing)
                .frame(height: size.height)
                .padding(.trailing, PillTabMetrics.trailingInset)
                .offset(y: size.discOverhang)
        }
        .frame(maxWidth: .infinity, minHeight: size.discDiameter, maxHeight: size.discDiameter, alignment: .topLeading)
        .contentShape(PillTabShape())
    }

    /// The dot, then the badge, at the pill's right end.
    private var trailingMarks: some View {
        HStack(spacing: PillTabMetrics.markGap) {
            if marked {
                Circle()
                    .fill(AppPalette.accent.swiftUI)
                    .frame(width: PillTabMetrics.markDiameter, height: PillTabMetrics.markDiameter)
                    .accessibilityHidden(true)
            }
            if let badge {
                Text(badge)
                    .font(size.font.swiftUI)
                    .foregroundStyle(AppPalette.textMeta.swiftUI)
                    .lineLimit(1)
            }
        }
    }

    private var borderColor: NSColor {
        look.border.color
    }

    private var labelColor: NSColor {
        look.label.color
    }

    private var disc: some View {
        ZStack {
            Circle()
                .fill((look.recessed ? AppPalette.panel : AppPalette.item).swiftUI)
            Circle()
                .strokeBorder(borderColor.swiftUI, lineWidth: Token.Size.divider)
            if let icon {
                Image(nsImage: icon)
            }
        }
        .frame(width: size.discDiameter, height: size.discDiameter)
    }
}

/// A row of pill tabs at equal widths, 10 apart. The keys and a click move the selection. A row without keyboard
/// focus shows its selection one step dimmer.
struct PillTabRow<ID: Hashable>: View {
    struct Tab {
        let id: ID
        let title: String
        let icon: NSImage?
        let help: String
        let accessibilityLabel: String
        /// A short meta word at the pill's right end: "off" on a disabled agent's tab.
        var badge: String?
    }

    let tabs: [Tab]
    let selectedID: ID
    let focused: Bool
    var spacing = PillTabMetrics.spacing
    var size = PillTabMetrics.Size.regular
    var onSelect: (ID) -> Void

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(tabs, id: \.id) { tab in
                PillTab(
                    title: tab.title,
                    icon: tab.icon,
                    look: .tab(selected: tab.id == selectedID, areaFocused: focused),
                    selected: tab.id == selectedID,
                    help: tab.help,
                    accessibilityLabel: tab.accessibilityLabel,
                    badge: tab.badge,
                    size: size
                )
                .onTapGesture { onSelect(tab.id) }
            }
        }
    }
}

extension PillTabRow.Tab where ID == String {
    /// An agent's tab: its display name and its mark, drawn so the mark's ink is about 20 across, as the
    /// design's Claude, Codex and Pi marks are.
    static func agent(_ agent: String) -> Self {
        let name = AgentKind.displayName(for: agent)
        return Self(
            id: agent,
            title: name,
            icon: TrackerAgentMark.image(for: agent, side: PillTabMetrics.logoSide(for: agent), tint: AppPalette.agentMarkTint),
            help: "Choose \(name)",
            accessibilityLabel: "Agent \(name)"
        )
    }
}

enum PillTabMetrics {
    /// The design's 26 on the 5pt rhythm; the outline's path keeps the design's own height and scales to it.
    static let height = ControlHeight.compact
    static let svgHeight: CGFloat = 26
    static let discDiameter: CGFloat = 30
    /// The disc stands 2 above the pill and 3 below it: centred, held on whole points.
    static let discOverhang: CGFloat = ((discDiameter - height) / 2).rounded(.down)
    static let rowHeight: CGFloat = discDiameter
    static let discLead = Space.item
    static let iconSide: CGFloat = 20
    static let labelLead: CGFloat = 45
    /// The design's 17, moved up with the pill's centre.
    static let labelBaseline: CGFloat = 16.5
    static let spacing = Space.item
    /// A badge or dot's distance from the pill's right end.
    static let trailingInset = Space.item
    /// The gold mark for waiting work, and its gap to a badge.
    static let markDiameter: CGFloat = 6
    static let markGap = Space.row

    /// Pi's mark is a solid block, so at the line-drawn marks' 20pt it reads far larger (an ink area of
    /// about 245 against Claude's 140 and Codex's 155): it is drawn to about their ink area instead, a 15pt
    /// square. Its SVG pads that ink to 470 of 800 units.
    static let piLogoInkSide: CGFloat = 15

    /// A pill tab's size. `regular` is the design's (the values above); `large` is Settings', a step up on every
    /// part so its tabs read at the page's 12pt text: a 30-high pill, a 35pt disc, the label 5 further in and on the pill's centre.
    struct Size {
        let height: CGFloat
        let discDiameter: CGFloat
        let labelLead: CGFloat
        let labelBaseline: CGFloat
        let font: NSFont

        /// The disc stands this far above the pill (and as far or 1 more below), held on whole points.
        var discOverhang: CGFloat { ((discDiameter - height) / 2).rounded(.down) }

        static let regular = Size(
            height: PillTabMetrics.height, discDiameter: PillTabMetrics.discDiameter, labelLead: PillTabMetrics.labelLead,
            labelBaseline: PillTabMetrics.labelBaseline, font: AppFonts.pillTab
        )
        static let large: Size = {
            let height = ControlHeight.control
            let font = AppFonts.pillTabLarge
            return Size(
                height: height, discDiameter: ControlHeight.field, labelLead: PillTabMetrics.labelLead + Space.row,
                labelBaseline: ((height + font.capHeight) / 2 * 2).rounded() / 2, font: font
            )
        }()
    }

    /// The side each mark's image is drawn at for its ink to read at the same size: Claude's and Codex's
    /// SVGs fill their box. Pi's uses the inset described above.
    static func logoSide(for agent: String) -> CGFloat {
        switch AgentKind(name: agent) {
        case .pi:
            return piLogoInkSide * 800 / 470
        case .claude, .codex, .shell, .unknown:
            return iconSide
        }
    }
}

/// The pill's outline: new-session.svg's 160 x 26 tab, whose scalloped ends keep their own curves (the
/// left one 7.125 deep, the right 7.841) while the straight runs stretch.
struct PillTabShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let sy = rect.height / PillTabMetrics.svgHeight
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x, y: rect.minY + y * sy) }
        func r(_ x: CGFloat, _ y: CGFloat) -> CGPoint { p(w - x, y) }
        var path = Path()
        path.move(to: p(7.1249, 26))
        path.addCurve(to: p(4.4801, 20.908), control1: p(7.1249, 26), control2: p(7.0291, 22.736))
        path.addCurve(to: p(1.2973, 20.429), control1: p(2.2009, 19.08), control2: p(1.2973, 20.429))
        path.addLine(to: p(0, 13))
        path.addLine(to: p(1.2973, 5.571))
        path.addCurve(to: p(4.4801, 5.092), control1: p(1.2973, 5.571), control2: p(2.201, 6.92))
        path.addCurve(to: p(7.1249, 0), control1: p(7.0292, 3.264), control2: p(7.1249, 0))
        path.addLine(to: r(7.841, 0))
        path.addCurve(to: r(4.93, 5.092), control1: r(7.841, 0), control2: r(7.736, 3.264))
        path.addCurve(to: r(1.428, 5.571), control1: r(2.422, 6.92), control2: r(1.428, 5.571))
        path.addLine(to: r(0, 13))
        path.addLine(to: r(1.428, 20.429))
        path.addCurve(to: r(4.93, 20.908), control1: r(1.428, 20.429), control2: r(2.422, 19.08))
        path.addCurve(to: r(7.841, 26), control1: r(7.736, 22.736), control2: r(7.841, 26))
        path.closeSubpath()
        return path
    }
}
