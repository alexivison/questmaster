import AppKit
import QuestmasterCore
import SwiftUI

/// The model and effort a session runs on, in a pill under its plate: a capsule with an outline and no fill, a circle at its leading
/// end holding the muted brain glyph, then `model · effort` in muted text with a dimmer dot. The same text as the Worker Log's worker tag.
struct DashboardModelPill: View {
    let parts: [String]

    private var label: String { parts.joined(separator: " \u{00B7} ") }

    var body: some View {
        HStack(spacing: DashboardLayout.pillGap) {
            glyph
            DashboardRuntimeText(parts: parts)
                .layoutPriority(1)
        }
        .padding(.trailing, DashboardLayout.pillPadding)
        .frame(height: DashboardLayout.svgPillHeight)
        .overlay(Capsule().strokeBorder(AppPalette.lineSoftSubtle.swiftUI, lineWidth: Token.Size.divider))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }

    private var glyph: some View {
        ZStack {
            Circle().strokeBorder(AppPalette.lineSoftSubtle.swiftUI, lineWidth: Token.Size.divider)
            if let image = AppIcon.settingsModelsBrain.image(glyphSide: DashboardLayout.pillGlyphDiameter, tint: AppPalette.muted) {
                Image(nsImage: image)
            }
        }
        .frame(width: DashboardLayout.svgPillHeight, height: DashboardLayout.svgPillHeight)
    }
}

/// `model · effort` in muted text with a dimmer dot. When it is short of room only the model gives way, cut in its middle: the effort
/// after it is never cut.
struct DashboardRuntimeText: View {
    let parts: [String]
    /// The text's colour: the pill's `muted`, or the list's meta block's `textMeta`.
    var color = AppPalette.muted

    var body: some View {
        HStack(spacing: 0) {
            if let model = parts.first {
                Text(model)
                    .foregroundStyle(color.swiftUI)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            ForEach(Array(parts.dropFirst().enumerated()), id: \.offset) { _, part in
                Text(" \u{00B7} ")
                    .foregroundStyle(AppPalette.textMeta.swiftUI)
                    .fixedSize()
                Text(part)
                    .foregroundStyle(color.swiftUI)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .font(AppFonts.monoSmall.swiftUI)
    }
}

/// A small clock: a ring and two hands, in the age's own text colour.
struct DashboardClockGlyph: View {
    var body: some View {
        let side = DashboardLayout.clockGlyphSide
        ZStack {
            Circle().stroke(AppPalette.muted.swiftUI, lineWidth: Token.Size.divider)
            DashboardLayout.clockHands(in: side).stroke(AppPalette.muted.swiftUI, lineWidth: Token.Size.divider)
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
                text: projectName, font: AppFonts.monoSmall, color: AppPalette.textMeta,
                x: Design.textLeft, width: textRight - Design.textLeft, baseline: Design.tabBaseline
            )
            TrackerPlateLine(
                text: drawn.id, font: AppFonts.monoSmall, color: AppPalette.textMeta,
                x: Design.textLeft, width: textRight - Design.textLeft, baseline: Design.tabBaseline, alignment: .trailing
            )
            // The title, and the turn's time at the strip's right end while there is one (the plate's own, as the design draws it).
            TrackerElapsedTime(clock: drawn.clock) { time in
                TrackerPlateTitleRow(
                    title: title, time: time,
                    layout: TrackerPlateTextLayout(titleX: Design.textLeft, rightEdge: textRight, titleBaseline: Design.titleBaseline, timeBaseline: Design.titleBaseline),
                    color: AppPalette.text, castsShadow: false
                )
            }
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

/// A worker's plate in a list row, measured from its disc's left edge: the 45 disc centred on the plate's left end, the body from the disc's middle
/// (a 1 border), and the title strip filling it. 230 across (the design draws 200; widened 2026-12-10 so a 16-rune title shows whole, `DashboardPageGeometry.workerPlate`). The health bar and the turn's time are the grid's, not the plate's.
enum DashboardRowPlateDesign {
    static let discDiameter: CGFloat = 45
    static let bodyLeft: CGFloat = 25
    static let bodyTop: CGFloat = 6.5
    static let bodyBottom: CGFloat = 38.5
    static let bodyRadius: CGFloat = 5
    static let border: CGFloat = 1
    static let stripLeft: CGFloat = 27
    static let stripTop: CGFloat = 7.5
    static let stripBottom: CGFloat = 37.5
    static let stripCornerRadius: CGFloat = 2
    static let innerRightInset: CGFloat = 1
    /// The title starts 5 past the disc; its baseline is the first line's of the strip, which stands at the grid's cells' line.
    static let textLeft: CGFloat = 50
    static let textBaseline: CGFloat = 27
    static let svgTextRightInset: CGFloat = 13
    static var height: CGFloat { discDiameter }
}

/// A worker's plate in a list row: the portrait with its state ring (the state shows through the ring alone) and the title strip.
struct DashboardRowPlate: View {
    let drawn: DashboardRow.Drawn

    private typealias Design = DashboardRowPlateDesign
    private var title: String { drawn.displayTitle }

    var body: some View {
        let width = DashboardLayout.rowPlateWidth
        ZStack(alignment: .topLeading) {
            DashboardRowPlateShape(width: width)
                .equatable()
            TrackerPortraitOnly(
                portrait: drawn.portrait, agent: drawn.agent, status: drawn.statusStyle, isMaster: false, barColor: drawn.barColor,
                diameter: Design.discDiameter
            )
            TrackerPlateTitleRow(
                title: title, time: "",
                layout: TrackerPlateTextLayout(
                    titleX: Design.textLeft, rightEdge: width - Design.svgTextRightInset, titleBaseline: Design.textBaseline, timeBaseline: Design.textBaseline
                ),
                color: AppPalette.text, castsShadow: false
            )
        }
        .frame(width: width, height: Design.height, alignment: .topLeading)
    }
}

/// The row plate's body and title strip.
private struct DashboardRowPlateShape: View, Equatable {
    let width: CGFloat
    private typealias Design = DashboardRowPlateDesign

    var body: some View {
        Canvas { context, _ in
            let body = CGRect(x: Design.bodyLeft, y: Design.bodyTop, width: width - Design.bodyLeft, height: Design.bodyBottom - Design.bodyTop)
            context.fill(
                UnevenRoundedRectangle(bottomTrailingRadius: Design.bodyRadius, topTrailingRadius: Design.bodyRadius).path(in: body),
                with: .color(AppPalette.lineSoftSubtle.swiftUI)
            )
            let right = width - Design.innerRightInset
            let strip = CGRect(x: Design.stripLeft, y: Design.stripTop, width: right - Design.stripLeft, height: Design.stripBottom - Design.stripTop)
            context.drawLayer { inside in
                inside.clip(to: plateInside(body: body, border: Design.border, radius: Design.bodyRadius))
                inside.fill(UnevenRoundedRectangle(bottomTrailingRadius: Design.stripCornerRadius).path(in: strip), with: .color(AppPalette.panel.swiftUI))
            }
        }
        .frame(width: width, height: Design.height)
    }
}

/// A health bar in the grid's health cell: a well with ten pips, an empty well while the session reports no health. The cell's width is `DashboardGrid`'s.
struct DashboardHeaderHealthBar: View, Equatable {
    let score: Double?

    var body: some View {
        let height = DashboardLayout.headerHealthHeight
        Canvas { context, size in
            let bar = CGRect(x: 0, y: 0, width: size.width, height: height)
            context.drawLayer { layer in
                layer.clip(to: Path(roundedRect: bar, cornerRadius: DashboardLayout.headerHealthRadius))
                layer.fill(Path(bar), with: .color(AppPalette.well.swiftUI))
                if let score {
                    let frames = TrackerHealthPips.flushFrames(start: bar.minX, end: bar.maxX, minGap: TrackerHealthPipsMetrics.gap)
                    layer.drawHealthPips(frames, filled: TrackerHealthPips.filled(score: score), color: AppPalette.health.swiftUI, rowY: bar.minY, height: bar.height)
                }
            }
        }
        .frame(width: DashboardLayout.gridWidth(of: .health), height: height)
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

/// A small diamond between the header line's items, as the design draws them (2.8 across), in the hairline colour.
struct DashboardHeaderDot: View {
    var body: some View {
        let side = DashboardLayout.svgHeaderDotSide
        Path { path in
            path.move(to: CGPoint(x: side / 2, y: 0))
            path.addLine(to: CGPoint(x: side, y: side / 2))
            path.addLine(to: CGPoint(x: side / 2, y: side))
            path.addLine(to: CGPoint(x: 0, y: side / 2))
            path.closeSubpath()
        }
        .fill(AppPalette.lineSoftSubtle.swiftUI)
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

    var body: some View {
        HStack(spacing: 0) {
            DashboardBracketTag(label: status.classification.label.prefix(1).uppercased() + status.classification.label.dropFirst(), color: status.color, font: AppFonts.dashboardChat)
            TrackerElapsedTime(clock: clock) { time in
                if !time.isEmpty {
                    Text("(\(time))")
                        .font(AppFonts.dashboardChat.swiftUI)
                        .foregroundStyle(timeColor.swiftUI)
                        .fixedSize()
                }
            }
        }
    }
}

/// The clock and the session's age, from when it was created: `2d 3h 40m`. Nothing for a row that reports no creation time.
struct DashboardAgeClock: View {
    let createdAt: Date?

    var body: some View {
        if let created = createdAt {
            HStack(spacing: Space.row) {
                DashboardClockGlyph()
                // The age moves by the minute.
                TimelineView(.everyMinute) { context in
                    Text(DashboardAge.label(since: created, now: context.date))
                        .font(AppFonts.dashboardChat.swiftUI)
                        .foregroundStyle(AppPalette.muted.swiftUI)
                }
                .fixedSize()
            }
        }
    }
}

/// A section's header in the pane: its title, a rule out to the right, and a count (or a time) at the right end.
struct DashboardSectionHeader: View {
    let title: String
    var trailing: String?

    var body: some View {
        HStack(spacing: Space.item) {
            Text(title)
                .font(AppFonts.chat.swiftUI)
                .foregroundStyle(AppPalette.text.swiftUI)
                .lineLimit(1)
                .fixedSize()
            Rectangle()
                .fill(AppPalette.lineSoftSubtle.swiftUI)
                .frame(height: Token.Size.divider)
            if let trailing {
                Text(trailing)
                    .font(AppFonts.chat.swiftUI)
                    .foregroundStyle(AppPalette.textMeta.swiftUI)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .frame(height: DashboardLayout.stateLineHeight)
    }
}

/// Scrolls the pane's `ListScrollView` when the pane's keys ask: put in the scroll content's background, it finds its own scroll view. A
/// request that was already there when the view appeared is not replayed.
struct DashboardPaneScroller: NSViewRepresentable {
    let request: DashboardPaneScroll?

    func makeNSView(context: Context) -> DashboardPaneScrollerView {
        DashboardPaneScrollerView()
    }

    func updateNSView(_ view: DashboardPaneScrollerView, context: Context) {
        view.apply(request)
    }
}

final class DashboardPaneScrollerView: NSView {
    private var appliedSerial: Int?
    private var seen = false

    func apply(_ request: DashboardPaneScroll?) {
        defer { seen = true }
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

/// The message field at the foot of the detail pane: a status line over a multi-line field (`FormTextArea`) whose bottom strip holds the quill at
/// its right end, under the text's room. It sends to the session the pane shows, one message at a time: Return sends, Shift-Return makes a new line, Esc leaves the field.
/// The text is the store's draft for that session, so it stays when the cursor moves away and back.
struct DashboardComposeView: View {
    let sessionID: String
    /// Whether the pane's chat carries the send's outcome (its bubble's mark), so the field has no status line of its own.
    let chatShowsOutcome: Bool
    let binding: DashboardComposeBinding
    /// The field's height: `DashboardLayout.composeHeight`, or the slot's when a figure stands beside it (`DashboardComposeRow`).
    var fieldHeight = DashboardLayout.composeHeight

    var body: some View {
        let compose = binding.compose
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
                    toolbarHeight: DashboardLayout.composeToolbarHeight
                )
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

/// A row's pull request counts as chips, an icon and a number each, 10 apart: open, draft, conflicting, merged, and the pull requests whose CI is
/// failing. A count of zero draws no chip.
struct DashboardPullRequestChipsView: View {
    let chips: DashboardPullRequestChips

    var body: some View {
        HStack(spacing: Space.item) {
            chip(.gitOpen, AppPalette.gitGreen, chips.open, "open")
            chip(.gitDraft, AppPalette.controlBorder, chips.draft, "draft")
            chip(.ringChanges, AppPalette.gitRed, chips.conflicts, "with merge conflicts")
            chip(.gitMerged, AppPalette.gitMerged, chips.merged, "merged")
            if chips.ciFailing > 0 {
                HStack(spacing: Space.row) {
                    Text("CI")
                        .foregroundStyle(AppPalette.gitRed.swiftUI)
                    Text(DashboardPullRequestChips.label(chips.ciFailing))
                        .foregroundStyle(AppPalette.text.swiftUI)
                }
                .font(AppFonts.dashboardChat.swiftUI)
                .help("\(chips.ciFailing) with failing checks")
                .accessibilityLabel("\(chips.ciFailing) pull requests with failing checks")
            }
        }
        .fixedSize()
    }

    @ViewBuilder
    private func chip(_ icon: PullRequestIcon, _ color: NSColor, _ count: Int, _ noun: String) -> some View {
        if count > 0 {
            HStack(spacing: Space.row) {
                PullRequestIconView(icon: icon, color: color, side: DashboardLayout.chipIconSide)
                    .frame(width: DashboardLayout.chipIconSide, height: DashboardLayout.chipIconSide)
                Text(DashboardPullRequestChips.label(count))
                    .font(AppFonts.dashboardChat.swiftUI)
                    .foregroundStyle(AppPalette.text.swiftUI)
            }
            .help("\(count) \(noun)")
            .accessibilityLabel("\(count) pull requests \(noun)")
        }
    }
}
