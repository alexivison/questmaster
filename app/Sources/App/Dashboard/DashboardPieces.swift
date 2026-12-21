import AppKit
import QuestmasterCore
import SwiftUI

/// The capsule the v6 design draws round a header fact: a 20 circle at its leading end holding a glyph, then the content, 10 of room after it, on
/// the `panel` fill with a hairline border (`Dashboard Master Item.svg`). The model pill, the project pill and the age pill are this.
struct DashboardPill<Glyph: View, Content: View>: View {
    /// The content's text size: the list's 11pt, or the detail pane's state line's 12pt.
    var font = AppFonts.dashboardChat
    @ViewBuilder let glyph: Glyph
    @ViewBuilder let content: Content
    /// The fill and the hairlines take the surface the pill is on into account, so a pill on a lit card keeps its step above it.
    @Environment(\.surfaceLevel) private var surface

    var body: some View {
        HStack(spacing: DashboardLayout.pillGap) {
            glyph
                .frame(width: DashboardLayout.pillHeight, height: DashboardLayout.pillHeight)
                .overlay(Circle().strokeBorder(surface.lineSoftSubtle.swiftUI, lineWidth: Token.Size.divider))
            content
                .font(font.swiftUI)
                .lineLimit(1)
                .layoutPriority(1)
        }
        .padding(.trailing, DashboardLayout.pillPadding)
        .frame(height: DashboardLayout.pillHeight)
        .background(Capsule().fill(surface.panel.swiftUI))
        .overlay(Capsule().strokeBorder(surface.lineSoftSubtle.swiftUI, lineWidth: Token.Size.divider))
    }
}

/// A pill's glyph from an icon of the set, in the tint the design draws it.
struct DashboardPillIcon: View {
    let icon: AppIcon
    let side: CGFloat
    let tint: NSColor

    var body: some View {
        if let image = icon.image(glyphSide: side, tint: tint) {
            Image(nsImage: image)
        }
    }
}

/// The model and effort a session runs on, in a pill: the brain, then `model · effort` in the body text with a small diamond between. It sits in a
/// master's header, after its title, and at the right of the pane's state line. The same text as the Worker Log's worker tag.
struct DashboardModelPill: View {
    let parts: [String]
    @Environment(\.surfaceLevel) private var surface
    var font = AppFonts.dashboardChat

    private var label: String { parts.joined(separator: " \u{00B7} ") }

    var body: some View {
        DashboardPill(font: font) {
            DashboardPillIcon(icon: .settingsModelsBrain, side: DashboardLayout.pillBrainGlyph, tint: AppPalette.textBody)
        } content: {
            DashboardRuntimeText(parts: parts)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
}

/// `model · effort` with a dimmer diamond between, as a pill draws it. When it is short of room only the model gives way, cut in its middle: the
/// effort after it is never cut.
struct DashboardRuntimeText: View {
    let parts: [String]
    @Environment(\.surfaceLevel) private var surface

    var body: some View {
        HStack(spacing: DashboardLayout.pillGap) {
            if let model = parts.first {
                Text(model)
                    .foregroundStyle(AppPalette.textBody.swiftUI)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            ForEach(Array(parts.dropFirst().enumerated()), id: \.offset) { _, part in
                DashboardHeaderDot(color: surface.line)
                Text(part)
                    .foregroundStyle(AppPalette.textBody.swiftUI)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }
}

/// A master's project in its Item Section cell: the folder, then the project's name in its colour, cut at its tail when the cell is too narrow for it.
struct DashboardProjectPill: View {
    let name: String
    let color: Color

    var body: some View {
        DashboardPill {
            DashboardPillIcon(icon: .settingsProjectsFolder, side: DashboardLayout.pillFolderGlyph, tint: AppPalette.textMeta)
        } content: {
            Text(name)
                .foregroundStyle(color)
                .truncationMode(.tail)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
    }
}

/// A session's age in its Item Section cell: the clock, then the age from when it was created, `2d 3h 40m`. It moves by the minute.
struct DashboardAgePill: View {
    let createdAt: Date
    var font = AppFonts.dashboardChat

    var body: some View {
        DashboardPill(font: font) {
            DashboardClockGlyph(color: AppPalette.textMeta)
        } content: {
            TimelineView(.everyMinute) { context in
                Text(DashboardAge.label(since: createdAt, now: context.date))
                    .foregroundStyle(AppPalette.textBody.swiftUI)
            }
            .fixedSize()
        }
    }
}

/// A small clock: a ring and two hands, in the age's own text colour.
struct DashboardClockGlyph: View {
    var color = AppPalette.muted

    var body: some View {
        let side = DashboardLayout.clockGlyphSide
        ZStack {
            Circle().stroke(color.swiftUI, lineWidth: Token.Size.divider)
            DashboardLayout.clockHands(in: side).stroke(color.swiftUI, lineWidth: Token.Size.divider)
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

/// What a plate's strips and health bar draw inside: the plate's body inset by its border, its trailing corners rounded one border tighter
/// than the body's. The strips and the bar are clipped to it, so the border colour shows the same width all the way round both trailing
/// corners (a strip's square corner would otherwise poke past the body's rounded one).
private func plateInside(body: CGRect, border: CGFloat, radius: CGFloat) -> Path {
    UnevenRoundedRectangle(bottomTrailingRadius: radius - border, topTrailingRadius: radius - border)
        .path(in: body.insetBy(dx: border, dy: border))
}

/// The Battle Report master plate's geometry, in points from the portrait's frame (the 70-point disc's outer edge, its top left the origin),
/// as the design draws it (`Dashboard Master Detail View.svg`, scale 1: the disc's frame is at (21, 20.5) there). The plate stretches to the
/// pane's content width, so the right-hand values are measured from the plate's right edge.
enum DashboardPlateDesign {
    static let discDiameter: CGFloat = 70
    /// The bordered tab: 2 of border, then its panel-coloured inside, 16 tall, ending where the body starts.
    static let tabLeft: CGFloat = 33
    static let tabTop: CGFloat = 2.5
    static let tabBorder: CGFloat = 2
    static let tabBottom: CGFloat = 20.5
    static let svgTabRightInset: CGFloat = 3
    static let tabRadius: CGFloat = 6
    /// The body (the border colour that shows round the strips): from the disc's middle to the plate's right edge.
    static let bodyLeft: CGFloat = 35
    static let bodyTop: CGFloat = 20.5
    static let bodyBottom: CGFloat = 65.5
    static let bodyRadius: CGFloat = 5
    /// The strips sit 2 inside the body: the title's panel strip, then the well with the health pips under it.
    static let stripLeft: CGFloat = 37
    static let svgStripRightInset: CGFloat = 2
    static let titleTop: CGFloat = 22.5
    static let titleBottom: CGFloat = 51.5
    static let titleCornerRadius: CGFloat = 2.5
    static let barTop: CGFloat = 53.5
    static let barHeight: CGFloat = 10
    static let barRadius: CGFloat = 2
    /// Text: the tab's two 11-point lines share a baseline, the title's 12-point line has its own, all starting past the disc.
    static let textLeft: CGFloat = 77
    static let tabBaseline: CGFloat = 17.5
    static let titleBaseline: CGFloat = 41.5
    static let svgTabTextRightInset: CGFloat = 13
    /// The plate's height: the disc's frame. The agent badge hangs below it into the gap that follows.
    static var height: CGFloat { discDiameter }
}

/// The master's plate in the Battle Report pane: the round portrait with its ring and compass diamonds, a tab holding the project and the
/// session id, a title strip (the turn's time at its right end) and the health bar. The pane stretches it across its content width, with the portrait on the content's left
/// edge and the agent badge hanging outside it.
struct DashboardMasterPlate: View {
    let drawn: DashboardRow.Drawn
    let projectName: String
    let width: CGFloat

    private typealias Design = DashboardPlateDesign
    private var barColor: NSColor { drawn.barColor }
    private var title: String { drawn.displayTitle }
    private var textRight: CGFloat { width - Design.svgTabTextRightInset }

    var body: some View {
        ZStack(alignment: .topLeading) {
            DashboardPlateShape(width: width, filledPips: drawn.healthScore.map { TrackerHealthPips.filled(score: $0) })
                .equatable()
            TrackerPortraitOnly(
                portrait: drawn.portrait, agent: drawn.agent, status: drawn.statusStyle, isMaster: true, barColor: barColor, diameter: Design.discDiameter
            )
            TrackerPlateLine(
                text: projectName, font: AppFonts.monoSmall, color: barColor,
                x: Design.textLeft, width: textRight - Design.textLeft, baseline: Design.tabBaseline
            )
            TrackerPlateLine(
                text: drawn.id, font: AppFonts.monoSmall, color: AppPalette.textMeta,
                x: Design.textLeft, width: textRight - Design.textLeft, baseline: Design.tabBaseline, alignment: .trailing
            )
            // The title alone: the turn's time stands under the row's portrait in the list, not on the plate (decided 2026-12-14).
            TrackerPlateTitleRow(
                title: title, time: "",
                layout: TrackerPlateTextLayout(titleX: Design.textLeft, rightEdge: textRight, titleBaseline: Design.titleBaseline, timeBaseline: Design.titleBaseline),
                color: AppPalette.text, castsShadow: false
            )
        }
        .frame(width: width, height: Design.height, alignment: .topLeading)
    }
}

/// The plate's tab, body, title strip and health bar. It redraws only when its width or the lit pips change.
private struct DashboardPlateShape: View, Equatable {
    let width: CGFloat
    let filledPips: Int?
    private typealias Design = DashboardPlateDesign

    var body: some View {
        Canvas { context, _ in
            let border = AppPalette.lineSoftSubtle.swiftUI
            let tabRight = width - Design.svgTabRightInset
            let tab = CGRect(x: Design.tabLeft, y: Design.tabTop, width: tabRight - Design.tabLeft, height: Design.tabBottom - Design.tabTop)
            let tabShape = UnevenRoundedRectangle(topLeadingRadius: Design.tabRadius, topTrailingRadius: Design.tabRadius)
            context.fill(tabShape.path(in: tab), with: .color(border))
            let inside = CGRect(
                x: tab.minX + Design.tabBorder, y: tab.minY + Design.tabBorder,
                width: tab.width - 2 * Design.tabBorder, height: tab.height - Design.tabBorder
            )
            let insideShape = UnevenRoundedRectangle(topLeadingRadius: Design.tabRadius - Design.tabBorder, topTrailingRadius: Design.tabRadius - Design.tabBorder)
            context.fill(insideShape.path(in: inside), with: .color(AppPalette.panel.swiftUI))

            let body = CGRect(x: Design.bodyLeft, y: Design.bodyTop, width: width - Design.bodyLeft, height: Design.bodyBottom - Design.bodyTop)
            context.fill(UnevenRoundedRectangle(bottomTrailingRadius: Design.bodyRadius, topTrailingRadius: Design.bodyRadius).path(in: body), with: .color(border))

            let stripRight = width - Design.svgStripRightInset
            let title = CGRect(x: Design.stripLeft, y: Design.titleTop, width: stripRight - Design.stripLeft, height: Design.titleBottom - Design.titleTop)
            let bar = CGRect(x: Design.stripLeft, y: Design.barTop, width: stripRight - Design.stripLeft, height: Design.barHeight)
            context.drawLayer { inside in
                inside.clip(to: plateInside(body: body, border: Design.tabBorder, radius: Design.bodyRadius))
                inside.fill(UnevenRoundedRectangle(bottomTrailingRadius: Design.titleCornerRadius).path(in: title), with: .color(AppPalette.panel.swiftUI))
                inside.drawLayer { layer in
                    layer.clip(to: Path(roundedRect: bar, cornerRadius: Design.barRadius))
                    layer.fill(Path(bar), with: .color(AppPalette.well.swiftUI))
                    if let filledPips {
                        let frames = TrackerHealthPips.flushFrames(start: bar.minX, end: bar.maxX, minGap: TrackerHealthPipsMetrics.gap)
                        layer.drawHealthPips(frames, filled: filledPips, color: AppPalette.health.swiftUI, rowY: bar.minY, height: bar.height)
                    }
                }
            }
        }
        .frame(width: width, height: Design.height)
    }
}

/// The Battle Report pane's worker plate geometry, in points from the disc's frame (45 across, its top left the origin), as the design draws it
/// (`Dashboard Worker Detail View.svg`'s plate, scale 1). The plate stretches to the pane's
/// content width, so right-hand values are measured from its right edge.
enum DashboardWorkerPlateDesign {
    static let discDiameter: CGFloat = 45
    static let bodyLeft: CGFloat = 25
    static let bodyTop: CGFloat = 5
    static let bodyBottom: CGFloat = 40
    static let bodyRadius: CGFloat = 5
    static let border: CGFloat = 2
    static let stripLeft: CGFloat = 28
    static let svgStripRightInset: CGFloat = 2
    static let stripTop: CGFloat = 7
    static let stripBottom: CGFloat = 26
    static let stripCornerRadius: CGFloat = 2.5
    static let barLeft: CGFloat = 27
    static let barTop: CGFloat = 28
    static let barHeight: CGFloat = 10
    static let barRadius: CGFloat = 2
    /// The text starts 5 past the disc; with the TUI badge ahead of the title, the badge starts at 52 and the title after it.
    static let textLeft: CGFloat = 50
    static let svgBadgeLeft: CGFloat = 52
    static let titleBaseline: CGFloat = 21
    static let svgTextRightInset: CGFloat = 13
    static var height: CGFloat { discDiameter }
}

/// A worker's plate in the Battle Report pane: the agent badge on the disc, and the `TUI` badge before the title while the worker runs as a
/// TUI. Its title stands on the left of the strip.
struct DashboardWorkerPlate: View {
    let drawn: DashboardRow.Drawn
    var width: CGFloat

    private typealias Design = DashboardWorkerPlateDesign
    private var title: String { drawn.displayTitle }
    private var barColor: NSColor { drawn.barColor }
    private var runsAsTUI: Bool { drawn.runsAsTUI }
    private var rightEdge: CGFloat { width - Design.svgTextRightInset }
    private var titleX: CGFloat {
        runsAsTUI ? Design.svgBadgeLeft + WorkerItemMetrics.modeWidth + WorkerItemMetrics.textGap : Design.textLeft
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            DashboardWorkerPlateShape(width: width, filledPips: drawn.healthScore.map { TrackerHealthPips.filled(score: $0) })
                .equatable()
            TrackerPortraitOnly(
                portrait: drawn.portrait, agent: drawn.agent, status: drawn.statusStyle, isMaster: false, barColor: barColor, diameter: Design.discDiameter
            )
            if runsAsTUI {
                WorkerItemModeBadge(rightEdge: Design.svgBadgeLeft + WorkerItemMetrics.modeWidth, baseline: Design.titleBaseline)
            }
            TrackerPlateLine(
                text: title, font: AppFonts.trackerTitle, color: AppPalette.text,
                x: titleX, width: max(rightEdge - titleX, 0), baseline: Design.titleBaseline
            )
        }
        .frame(width: width, height: Design.height, alignment: .topLeading)
    }
}

/// The worker plate's body, title strip and health bar; it redraws only when its width or the lit pips change.
private struct DashboardWorkerPlateShape: View, Equatable {
    let width: CGFloat
    let filledPips: Int?
    private typealias Design = DashboardWorkerPlateDesign

    var body: some View {
        Canvas { context, _ in
            let body = CGRect(x: Design.bodyLeft, y: Design.bodyTop, width: width - Design.bodyLeft, height: Design.bodyBottom - Design.bodyTop)
            context.fill(
                UnevenRoundedRectangle(bottomTrailingRadius: Design.bodyRadius, topTrailingRadius: Design.bodyRadius).path(in: body),
                with: .color(AppPalette.lineSoftSubtle.swiftUI)
            )
            let stripRight = width - Design.svgStripRightInset
            let strip = CGRect(x: Design.stripLeft, y: Design.stripTop, width: stripRight - Design.stripLeft, height: Design.stripBottom - Design.stripTop)
            let bar = CGRect(x: Design.barLeft, y: Design.barTop, width: stripRight - Design.barLeft, height: Design.barHeight)
            context.drawLayer { inside in
                inside.clip(to: plateInside(body: body, border: Design.border, radius: Design.bodyRadius))
                inside.fill(UnevenRoundedRectangle(bottomTrailingRadius: Design.stripCornerRadius).path(in: strip), with: .color(AppPalette.panel.swiftUI))
                inside.drawLayer { layer in
                    layer.clip(to: Path(roundedRect: bar, cornerRadius: Design.barRadius))
                    layer.fill(Path(bar), with: .color(AppPalette.well.swiftUI))
                    if let filledPips {
                        let frames = TrackerHealthPips.flushFrames(start: bar.minX, end: bar.maxX, minGap: TrackerHealthPipsMetrics.gap)
                        layer.drawHealthPips(frames, filled: filledPips, color: AppPalette.health.swiftUI, rowY: bar.minY, height: bar.height)
                    }
                }
            }
        }
        .frame(width: width, height: Design.height)
    }
}

/// A health bar in the grid's health cell: a well with ten pips, an empty well while the session reports no health. The cell's width is `DashboardGrid`'s.
struct DashboardHeaderHealthBar: View {
    let score: Double?
    /// The bar's width where it is not the grid's health cell: a collapsed card's item stands it on its text column.
    var width: CGFloat?
    @Environment(\.surfaceLevel) private var surface

    var body: some View {
        let height = DashboardLayout.headerHealthHeight
        Canvas { context, size in
            let bar = CGRect(x: 0, y: 0, width: size.width, height: height)
            context.drawLayer { layer in
                layer.clip(to: Path(roundedRect: bar, cornerRadius: DashboardLayout.headerHealthRadius))
                layer.fill(Path(bar), with: .color(surface.window.swiftUI))
                if let score {
                    let frames = TrackerHealthPips.flushFrames(start: bar.minX, end: bar.maxX, minGap: TrackerHealthPipsMetrics.gap)
                    layer.drawHealthPips(
                        frames, filled: TrackerHealthPips.filled(score: score), color: AppPalette.health.swiftUI, rowY: bar.minY, height: bar.height,
                        slit: surface.window.swiftUI, empty: surface.panel.swiftUI
                    )
                }
            }
        }
        .frame(width: width ?? DashboardLayout.gridWidth(of: .health), height: height)
        .accessibilityHidden(true)
    }
}

/// The group's workers: two people and their number, as the design draws the glyph (a 12 box, a 1 stroke, as the clock beside it).
struct DashboardWorkerCount: View {
    let count: Int

    var body: some View {
        HStack(spacing: Space.row) {
            DashboardPeopleGlyph()
            Text("\(count)")
                .font(AppFonts.dashboardChat.swiftUI)
                .foregroundStyle(AppPalette.muted.swiftUI)
                .fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(count) workers")
    }
}

/// Two people: a head over shoulders, and a second pair behind, whose strokes the first one's body and head cut away. The geometry is the
/// design's, in its 12 unit box.
struct DashboardPeopleGlyph: View {
    var body: some View {
        let side = DashboardLayout.peopleGlyphSide
        Canvas { context, _ in
            let stroke = StrokeStyle(lineWidth: Token.Size.divider, lineCap: .round, lineJoin: .round)
            let color = GraphicsContext.Shading.color(AppPalette.muted.swiftUI)
            let front = DashboardLayout.peopleFront
            context.drawLayer { layer in
                layer.stroke(DashboardLayout.peopleBack, with: color, style: stroke)
                // The front person's body and head knock out what is behind them.
                layer.blendMode = .destinationOut
                // Only the shape matters to the knockout; its colour is not drawn.
                layer.fill(front.body, with: color)
                layer.fill(front.head, with: color)
            }
            context.stroke(front.body, with: color, style: stroke)
            context.stroke(front.head, with: color, style: stroke)
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

/// A small diamond between the header line's items, as the design draws them (2.8 across), in the `line` colour.
struct DashboardHeaderDot: View {
    var color: NSColor?
    @Environment(\.surfaceLevel) private var surface

    var body: some View {
        let side = DashboardLayout.svgHeaderDotSide
        Path { path in
            path.move(to: CGPoint(x: side / 2, y: 0))
            path.addLine(to: CGPoint(x: side, y: side / 2))
            path.addLine(to: CGPoint(x: side / 2, y: side))
            path.addLine(to: CGPoint(x: 0, y: side / 2))
            path.closeSubpath()
        }
        .fill((color ?? surface.line).swiftUI)
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

/// A label in brackets in a state's colour: `[Working]`, `[Blocked]`, `[Low Health]`. The list's state tags and the sidebar's Attention tags are this.
struct DashboardBracketTag: View {
    let label: String
    let color: NSColor
    var font = AppFonts.chat

    var body: some View {
        Text("[\(label)]")
            .font(font.swiftUI)
            .foregroundStyle(color.swiftUI)
            .fixedSize()
    }
}

/// A session's state in brackets in the state's colour, and the turn's time in parentheses while it works: `[Working](1h30m)`, at the design's 11pt. The
/// time is meta text in a worker's meta block and body text in a master's header and the pane's state line, as the design draws them.
struct DashboardStateTag: View {
    let clock: TurnClock?
    let status: TrackerStatusStyle
    var timeColor = AppPalette.textMeta
    var font = AppFonts.dashboardChat

    var body: some View {
        HStack(spacing: 0) {
            DashboardBracketTag(label: status.classification.label.prefix(1).uppercased() + status.classification.label.dropFirst(), color: status.color, font: font)
            TrackerElapsedTime(clock: clock) { time in
                if !time.isEmpty {
                    Text("(\(time))")
                        .font(font.swiftUI)
                        .foregroundStyle(timeColor.swiftUI)
                        .fixedSize()
                }
            }
        }
    }
}

/// A section's header: its title, a rule out to the right, and a count (or a time) at the right end. The pane's titles are `textSelected`;
/// the sidebar's are `textBody` (`titleColor`). The count is `line` in both, as the design draws it.
struct DashboardSectionHeader<Accessory: View>: View {
    let title: String
    var trailing: String?
    var titleColor = AppPalette.text
    /// What stands between the rule and the count (the Artifacts section's `+N`).
    let accessory: Accessory

    init(title: String, trailing: String? = nil, titleColor: NSColor = AppPalette.text, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.trailing = trailing
        self.titleColor = titleColor
        self.accessory = accessory()
    }

    var body: some View {
        HStack(spacing: Space.item) {
            Text(title)
                .font(AppFonts.chat.swiftUI)
                .foregroundStyle(titleColor.swiftUI)
                .lineLimit(1)
                .fixedSize()
            Rectangle()
                .fill(AppPalette.lineSoftSubtle.swiftUI)
                .frame(height: Token.Size.divider)
            accessory
            if let trailing {
                Text(trailing)
                    .font(AppFonts.chat.swiftUI)
                    .foregroundStyle(AppPalette.line.swiftUI)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .frame(height: DashboardLayout.stateLineHeight)
    }
}

extension DashboardSectionHeader where Accessory == EmptyView {
    init(title: String, trailing: String? = nil, titleColor: NSColor = AppPalette.text) {
        self.init(title: title, trailing: trailing, titleColor: titleColor) { EmptyView() }
    }
}

/// The `+N`: how many artifacts there are beyond the ones listed. Meta text with the standard hover (the outline); a click shows all of them (the right
/// column's Artifacts panel, `DashboardNavigator.showArtifacts`). It is a stop of the pane's cursor (`isCursor`), but the card's has none. `previewHovered`
/// draws the pointer's outline for the renders.
/// One component in two shapes: the `chip` beside the pane's Artifacts header count (a small box, 5 of padding each side), and the `line` of a card, the
/// last cell of its artifact grid or the last line of its column, which takes an artifact line's box (`DashboardArtifactRow(shape: .group)`: its height and
/// padding) with the text where an artifact's title starts.
struct DashboardMoreArtifacts: View {
    enum Shape {
        case chip, line
    }

    let hidden: Int
    let onShow: () -> Void
    var shape: Shape = .chip
    var previewHovered = false
    /// The pane's cursor is on it (`DashboardPaneStop.moreArtifacts`): the cursor outline.
    var isCursor = false

    var body: some View {
        let look = DashboardLook.paneItem(isCursor: isCursor, areaFocused: true).underPointer(previewHovered)
        Group {
            switch shape {
            case .chip:
                label
                    .padding(.horizontal, DashboardLayout.moreInset)
                    .frame(height: DashboardLayout.moreHeight)
            case .line:
                // Drawn as an artifact's title is (a line in an HStack), so its baseline stands on the neighbours'.
                HStack(alignment: .center, spacing: 0) {
                    BaselineText(
                        DashboardGroupColumns.moreLabel(hidden: hidden), font: WatcherRowStyle.dashboard.font, color: AppPalette.textMeta,
                        baseline: WatcherRowStyle.dashboard.lineBaseline
                    )
                    .lineLimit(1)
                    .frame(height: WatcherRowStyle.dashboard.lineHeight, alignment: .top)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, DashboardLayout.pullRequestPadding + DashboardLayout.groupArtifactIconColumn + DashboardLayout.groupArtifactTextGap)
                .padding(.trailing, DashboardLayout.pullRequestPadding)
                .frame(height: DashboardLayout.groupArtifactRowHeight)
            }
        }
        .stateRow(look, cornerRadius: WatcherMetrics.cornerRadius)
        .contentShape(Rectangle())
        .onTapGesture(perform: onShow)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(hidden) more artifacts")
        .accessibilityHint("Show all artifacts")
    }

    private var label: some View {
        Text(DashboardGroupColumns.moreLabel(hidden: hidden))
            .font(AppFonts.dashboardItem.swiftUI)
            .foregroundStyle(AppPalette.textMeta.swiftUI)
            .lineLimit(1)
            .fixedSize()
    }
}

/// A row of the pane's Artifacts section (the v6 design): one line, 30 high, with the kind icon centred in a column at the left, the title, the
/// project's name in its colour and the day it was added at the right end, 10 apart. A click opens the artifact in the app's viewer. The row has
/// the standard hover, and the pane's cursor outline while the cursor is on it (`isCursor`). The group's right column draws the same row in the `group` shape (25 high, the
/// pull request line's padding at the left and right, the icon in a column of its own side).
struct DashboardArtifactRow: View {
    enum Shape {
        case pane, group
    }

    let row: DashboardPaneArtifact
    let onOpen: (String) -> Void
    var shape: Shape = .pane
    /// Whether the project and the date show after the title; a grid cell too narrow for them drops both (`DashboardArtifactGrid.showsMeta`).
    var showsMeta = true
    /// The pane's cursor is on it (`DashboardPaneStop.artifact`): the cursor outline.
    var isCursor = false
    private let style = WatcherRowStyle.dashboard

    private var height: CGFloat { shape == .pane ? DashboardLayout.artifactRowHeight : DashboardLayout.groupArtifactRowHeight }
    private var iconColumn: CGFloat { shape == .pane ? DashboardLayout.artifactIconColumn : DashboardLayout.groupArtifactIconColumn }
    private var textGap: CGFloat { shape == .pane ? DashboardLayout.artifactTextGap : DashboardLayout.groupArtifactTextGap }
    private var leadingPadding: CGFloat { shape == .pane ? 0 : DashboardLayout.pullRequestPadding }
    private var trailingPadding: CGFloat { shape == .pane ? WatcherMetrics.rowInset : DashboardLayout.pullRequestPadding }

    private var projectColor: NSColor {
        AppPalette.displayColor(row.projectColor).map(TrackerNameplateColor.barLightness) ?? AppPalette.textMeta
    }

    var body: some View {
        let look = DashboardLook.paneItem(isCursor: isCursor, areaFocused: true)
        HStack(alignment: .center, spacing: textGap) {
            icon(look)
            HStack(alignment: .center, spacing: Space.item) {
                text(row.artifact.label, color: AppPalette.textBody)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if showsMeta {
                    text(row.projectName, color: projectColor)
                        .fixedSize()
                    text(row.date, color: AppPalette.textMeta)
                        .fixedSize()
                }
            }
        }
        .padding(.leading, leadingPadding)
        .padding(.trailing, trailingPadding)
        .frame(height: height)
        .stateRow(look, cornerRadius: WatcherMetrics.cornerRadius)
        .onTapGesture { onOpen(row.id) }
        .help(row.artifact.path)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.artifact.label)
        .accessibilityHint("Open artifact")
    }

    private func icon(_ look: RowLook) -> some View {
        Group {
            if let image = row.artifact.kindIcon.image(glyphSide: DashboardLayout.artifactIconSide, tint: look.icon.color) {
                Image(nsImage: image)
            } else {
                Color.clear
            }
        }
        .frame(width: iconColumn)
    }

    private func text(_ value: String, color: NSColor) -> some View {
        BaselineText(value, font: style.font, color: color, baseline: style.lineBaseline)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(height: style.lineHeight, alignment: .top)
    }
}

/// Scrolls the pane's `ListScrollView` when the pane's keys ask: put in the scroll content's background, it finds its own scroll view. A
/// request that was already there when the view appeared is not replayed. `reveal` brings a stop of the pane's cursor into view (the pane's own
/// scroll view only; `frames` says where the stops stand), and the Log puts one in its own content with a `request` for its keys.
struct DashboardPaneScroller: NSViewRepresentable {
    let request: DashboardPaneScroll?
    var reveal: DashboardPaneReveal?
    var frames: DashboardPaneStopFrames?

    func makeNSView(context: Context) -> DashboardPaneScrollerView {
        DashboardPaneScrollerView()
    }

    func updateNSView(_ view: DashboardPaneScrollerView, context: Context) {
        view.apply(request, reveal: reveal, frames: frames)
    }
}

final class DashboardPaneScrollerView: NSView {
    private var appliedSerial: Int?
    private var appliedRevealSerial: Int?
    private var seen = false

    func apply(_ request: DashboardPaneScroll?, reveal: DashboardPaneReveal? = nil, frames: DashboardPaneStopFrames? = nil) {
        defer { seen = true }
        applyReveal(reveal, frames: frames)
        guard seen, let request, request.serial != appliedSerial else {
            appliedSerial = request?.serial ?? appliedSerial
            return
        }
        appliedSerial = request.serial
        guard let scrollView = enclosingScrollView, let documentView = scrollView.documentView else {
            return
        }
        let clip = scrollView.contentView
        let viewport = clip.bounds.height
        let farthest = max(0, documentView.bounds.height - viewport)
        let offset: CGFloat
        switch request.step {
        case .lines(let count): offset = clip.bounds.origin.y + CGFloat(count) * WorkerChatMetrics.lineHeight
        case .pages(let count): offset = clip.bounds.origin.y + CGFloat(count) * viewport
        case .top: offset = 0
        case .bottom: offset = farthest
        }
        WorkerChatMotion.scroll(scrollView, toOffset: min(max(0, offset), farthest), glides: true)
    }

    /// The least scroll that shows the stop with `DashboardLayout.paneRevealMargin` to spare (the column's edges fade). A stop taller than the viewport
    /// shows its top.
    private func applyReveal(_ reveal: DashboardPaneReveal?, frames: DashboardPaneStopFrames?) {
        guard seen, let reveal, reveal.serial != appliedRevealSerial else {
            appliedRevealSerial = reveal?.serial ?? appliedRevealSerial
            return
        }
        appliedRevealSerial = reveal.serial
        guard let frame = frames?.frames[reveal.stop], let scrollView = enclosingScrollView, let documentView = scrollView.documentView else {
            return
        }
        let clip = scrollView.contentView
        let viewport = clip.bounds.height
        let top = clip.bounds.origin.y
        let margin = DashboardLayout.paneRevealMargin
        let farthest = max(0, documentView.bounds.height - viewport)
        let offset: CGFloat
        if frame.minY - margin < top || frame.height + 2 * margin > viewport {
            offset = frame.minY - margin
        } else if frame.maxY + margin > top + viewport {
            offset = frame.maxY + margin - viewport
        } else {
            return
        }
        WorkerChatMotion.scroll(scrollView, toOffset: min(max(0, offset), farthest), glides: true)
    }
}

/// What the message field needs from the page: the compose store, whether the field has the keys, and what a press, a send, leaving and a
/// change of keyboard do. The page builds it from the store; a render builds a still one.
struct DashboardComposeBinding {
    let compose: DashboardCompose
    /// The field has the keys (`DashboardArea.compose`): its border takes the focused look.
    let focused: Bool
    /// The navigator's reading of a press: Return sends, Esc leaves, the rest is the text's.
    let onKey: (Keymap.KeyPress) -> DashboardComposeKey
    let onSend: () -> Void
    /// The keys go back to the page's view, after Esc.
    let onLeave: () -> Void
    /// The field gained or lost the keyboard; true when the page's view must take it back.
    let onFocusChanged: (Bool) -> Bool
}

/// What stands in the message field: the selected session's figure and the slot it stands in (`DashboardFigureSlot`).
struct DashboardComposeFigure {
    let store: DashboardStore
    let slot: DashboardFigureSlot
}

/// The message field at the foot of the detail pane: a status line over a multi-line field (`FormTextArea`) whose bottom strip holds the quill at
/// its right end, under the text's room. The selected session's figure stands inside the box at its left, its soles on the bottom padding, and the
/// text area runs to its right (`DashboardComposeField`); the field's height is the one every figure fits (`fieldHeight`). The figure takes no
/// clicks (its effects may draw past the box), and a click anywhere in the box puts the keys in the text. It sends to the session the pane shows, one message at a time: Return sends, Shift-Return makes a new line, Esc leaves the field.
/// The text is the store's draft for that session, so it stays when the cursor moves away and back.
struct DashboardComposeView: View {
    let sessionID: String
    /// Whether the pane's chat carries the send's outcome (its bubble's mark), so the field has no status line of its own.
    let chatShowsOutcome: Bool
    let binding: DashboardComposeBinding
    /// The figure in the box; nil, or an empty slot, for none.
    var figure: DashboardComposeFigure?
    /// The field's height: `DashboardLayout.composeHeight`, or what the tallest figure needs (`DashboardFigureLibrary.fieldHeight`).
    var fieldHeight = DashboardLayout.composeHeight
    /// The pane's cursor is on the field (not typing in it): its border takes the focused field's colour.
    var isCursor = false

    var body: some View {
        let compose = binding.compose
        let slot = figure?.slot ?? DashboardFigureSlot(width: 0, height: 0)
        let leading = CGFloat(DashboardComposeField.textLeadingInset(
            slotWidth: slot.width, padding: DashboardLayout.composeFigurePadding, gap: DashboardLayout.composeFigureGap,
            textInset: FormTextAreaMetrics.inset.width
        ))
        VStack(alignment: .leading, spacing: DashboardLayout.composeSpacing) {
            if !chatShowsOutcome, let status = compose.status, status.sessionID == sessionID {
                DashboardComposeStatusLine(outcome: status.outcome)
            }
            ZStack(alignment: .bottomTrailing) {
                FormTextArea(
                    text: Binding(
                        get: { compose.draft(for: sessionID) },
                        set: { compose.setDraft($0, for: sessionID) }
                    ),
                    placeholder: "Send a message to the session...",
                    focusNonce: compose.focusRequest,
                    focused: binding.focused,
                    isDisabled: compose.isInputDisabled(for: sessionID),
                    onFocusChanged: { focused in
                        if binding.onFocusChanged(focused) {
                            binding.onLeave()
                        }
                    },
                    onKeyDown: { event in
                        switch binding.onKey(event.keymapPress) {
                        case .type: return false
                        case .send:
                            binding.onSend()
                            return true
                        case .leave:
                            binding.onLeave()
                            return true
                        }
                    },
                    toolbarHeight: DashboardLayout.composeToolbarHeight,
                    leadingInset: leading
                )
                if let figure, slot.width > 0 {
                    // The box's left, where the figure stands: a click here is a click in the field.
                    Color.clear
                        .frame(width: leading)
                        .contentShape(Rectangle())
                        .onTapGesture { compose.requestFocus() }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    DashboardFigure(store: figure.store, sessionID: sessionID, slot: slot)
                        .id(sessionID)
                        .padding(.leading, DashboardLayout.composeFigurePadding + CGFloat(slot.figureOffset))
                        .padding(.bottom, DashboardLayout.composeFigurePadding)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .allowsHitTesting(false)
                }
                ChromeIconButton(
                    glyph: .icon(.castEditQuill),
                    accessibilityLabel: "Send message",
                    tooltip: "Send message (Return)",
                    action: binding.onSend
                )
                .padding(.horizontal, DashboardLayout.composeSendInset)
                .padding(.vertical, DashboardLayout.composeSendVerticalInset)
            }
            .frame(height: fieldHeight)
            .overlay {
                if isCursor {
                    RoundedRectangle(cornerRadius: FormFieldMetrics.cornerRadius)
                        .strokeBorder(OutlineLook.fieldFocused.border.color.swiftUI, lineWidth: Token.Size.divider)
                        .allowsHitTesting(false)
                }
            }
        }
        .padding(.bottom, DashboardLayout.composeBottomInset)
    }
}

/// What the last send came to, in the app's status-line voice: muted small text, the Blocked colour when the message did not go.
private struct DashboardComposeStatusLine: View {
    let outcome: DashboardSendOutcome

    var body: some View {
        let color = outcome.statusKind.map { TrackerRenderer.color(for: $0).swiftUI } ?? AppPalette.textMeta.swiftUI
        Text(outcome.text)
            .font(AppFonts.chat.swiftUI)
            .foregroundStyle(color)
            .lineLimit(DashboardLayout.composeStatusLines)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(outcome.text)
    }
}
