import AppKit
import QuestmasterCore
import SwiftUI

/// The master plate's geometry in row points: the row is the disc's outer diameter tall, with the crown pieces and ring
/// drawn past it. The worker's plate is `WorkerItemView`'s.
enum TrackerMasterPlate {
    static let artwork = TrackerPlateDesign.topLevel
    /// The row's size.
    static let canvasSize = TrackerPlateDesign.topLevelSize
    /// How far the row's hit and hover shape reaches past the row, above and below.
    static let hitOutset = TrackerPlateDesign.topLevelHitOutset
    /// The disc's own centre in row points, and the portrait's frame: the disc's outer diameter, centred on it. The
    /// diameter is even and the centre sits on whole points, so the frame's origin does too. A frame on a half point
    /// snaps to a whole pixel at 1x, which moves the logo half a pixel off the disc.
    static let portraitCenter = TrackerPlateDesign.topLevelPortraitCenter
    static let portraitDiameter = TrackerPlateDesign.topLevelDiscDiameter
    static let logoSide = TrackerPlateDesign.topLevelLogoSide
    static let portraitOrigin = CGPoint(x: portraitCenter.x - portraitDiameter / 2, y: portraitCenter.y - portraitDiameter / 2)
    /// The agent badge's frame origin: its left edge `badgeOverhang` outside the disc's, its bottom edge the same below the
    /// disc's.
    static let badgeOrigin = CGPoint(
        x: portraitOrigin.x - TrackerPlateDesign.badgeOverhang,
        y: portraitOrigin.y + portraitDiameter + TrackerPlateDesign.badgeOverhang - TrackerPlateDesign.badgeDiameter
    )
    /// The badge's circle in row points. It hangs `badgeOverhang` past the disc's left edge and bottom, past the row's frame
    /// on the left and under the plate, so the row's hit and hover shape takes it in (`RowHitShape`). The plate's band
    /// doesn't follow it.
    static var badgeHitShape: Path {
        let side = TrackerPlateDesign.badgeDiameter
        return Path(ellipseIn: CGRect(origin: badgeOrigin, size: CGSize(width: side, height: side)))
    }

    /// The text column in canvas points, past the disc (`TrackerPlateDesign.textX`): 55 (the disc spans 0-50). Every line
    /// stops at the column's right edge, where the elapsed time right-aligns. The project name sits in the plate's tab, the
    /// title and time on the title strip, and the snippet on the band below.
    static let textX = TrackerPlateDesign.textX(afterDisc: artwork.discEdge)
    static let textRightEdge = TrackerPlateDesign.plateWidth - Space.item
    static let projectBaseline = TrackerPlateDesign.topLevelProjectBaseline
    static let snippetBaseline = TrackerPlateDesign.topLevelSnippetBaseline
    static let textLayout = TrackerPlateTextLayout(
        titleX: textX,
        rightEdge: textRightEdge,
        titleBaseline: TrackerPlateDesign.topLevelTitleBaseline,
        timeBaseline: TrackerPlateDesign.topLevelTimeBaseline
    )

    /// The workers' circles start 15 in from the row's left edge, and sit `Space.row` below the disc or the open cast row.
    static let circlesX: CGFloat = 15
    /// The top of the circles with the cast row closed.
    static let circlesY = canvasSize.height + Space.row

    /// Include the circles and the gap above them in the row height.
    static func rowHeight(showsCircles: Bool) -> CGFloat {
        guard showsCircles else { return canvasSize.height }
        return circlesY + TrackerPlateDesign.workerCircleDiameter
    }
}

/// Where a plate's title and time stand: the title's column from `titleX` to `rightEdge`, and the time right-aligned on
/// the title strip's row, its baseline half a point above the title's. Shared by the master plate and the worker item.
struct TrackerPlateTextLayout {
    let titleX: CGFloat
    /// The text column's right edge, where the time right-aligns.
    let rightEdge: CGFloat
    let titleBaseline: CGFloat
    let timeBaseline: CGFloat

    static let titleTimeGap = Space.row

    /// The time column's width: one monospaced cell per glyph of the string, rounded up so the text never truncates.
    /// Hours have no upper bound, so a long run reads `100h00m`, wider than the usual six glyphs.
    static func timeWidth(for time: String) -> CGFloat {
        (CGFloat(time.count) * AppFonts.trackerTime.maximumAdvancement.width).rounded(.up)
    }

    /// The title's box: the column's width, shortened to clear the time while there is one.
    func titleWidth(time: String) -> CGFloat {
        guard !time.isEmpty else { return rightEdge - titleX }
        return rightEdge - Self.timeWidth(for: time) - Self.titleTimeGap - titleX
    }
}

enum TrackerNameplateColor {
    /// Every coloured bar in the tracker (the plates' project bars, the session banner's, and the cast bar's
    /// amber fill) ships at this fraction of its colour's brightness: full brightness reads too loud against the flat
    /// terminal chrome (90% from 2026-10-02, 80% from 2026-10-21). Hue and saturation are untouched.
    static let barBrightness: CGFloat = 0.8

    static func barLightness(_ color: NSColor) -> NSColor {
        let rgb = color.usingColorSpace(.deviceRGB) ?? color
        return NSColor(
            hue: rgb.hueComponent,
            saturation: rgb.saturationComponent,
            brightness: rgb.brightnessComponent * barBrightness,
            alpha: rgb.alphaComponent
        )
    }
}

/// The plate's art, in the SVG's order: the master's project tab, the body over its drop shadow, the title strip, and the
/// band under it (the snippet strip), each strip with its inner shadow. The project colour shows only on the master's
/// project name and the disc's side diamonds; a working session shows on its portrait's ring.
/// Equatable, as the disc and the outline are: a plate whose text changed keeps its drawn art.
private struct TrackerPlateArt: View, Equatable {
    let artwork: TrackerPlateArtwork
    /// The health pips on the narration row; nil draws none.
    var healthPips: TrackerHealthPipsDraw?

    var body: some View {
        Canvas { context, _ in
            context.translateBy(x: TrackerPlateDesign.silhouetteMargin, y: TrackerPlateDesign.silhouetteMargin)
            if let tab = artwork.tab {
                context.fill(tab, with: .color(AppPalette.panel.swiftUI))
            }
            context.fillDropShadow(artwork.body, .raised)
            context.fill(artwork.body, with: .color(AppPalette.lineSoftSubtle.swiftUI))
            context.fill(artwork.titleStrip, with: .color(AppPalette.panel.swiftUI))
            context.fillInnerShadow(artwork.titleStrip, .strip)
            if let bar = artwork.bar {
                context.fill(bar, with: .color(AppPalette.panel.swiftUI))
                context.fillHealthPips(healthPips, in: bar)
                context.fillInnerShadow(bar, .strip)
            }
            if let snippetStrip = artwork.snippetStrip {
                context.fill(snippetStrip, with: .color(AppPalette.panel.swiftUI))
                context.fillHealthPips(healthPips, in: snippetStrip)
                context.fillInnerShadow(snippetStrip, .strip)
            }
        }
        .silhouetteFrame(artwork.size)
    }
}

/// The health pips a plate draws: how many are filled, and where the run starts on the narration row (the disc's right edge).
struct TrackerHealthPipsDraw: Equatable {
    let filled: Int
    let startX: CGFloat
}

private extension GraphicsContext {
    /// The pips over a narration row, clipped to its shape, in the plate's health colour: ten equal pips from the disc's
    /// edge to the row's end, and before them the reserve pip under the disc, lit even at 0. The disc and the text draw
    /// over them.
    func fillHealthPips(_ pips: TrackerHealthPipsDraw?, in strip: Path) {
        guard let pips else { return }
        let row = strip.boundingRect
        let gap = TrackerHealthPipsMetrics.gap
        let frames = TrackerHealthPips.frames(start: pips.startX, end: row.maxX.rounded(), gap: gap)
        guard let first = frames.first else { return }
        let reserve = (x: row.minX.rounded(.down), width: first.x - gap - row.minX.rounded(.down))
        drawLayer { clipped in
            clipped.clip(to: strip)
            clipped.drawHealthPips(
                frames, filled: pips.filled, color: AppPalette.health.swiftUI, rowY: row.minY, height: row.height,
                reserve: reserve.width > 0 ? reserve : nil
            )
        }
    }
}

extension GraphicsContext {
    /// A run of health pips, shared by the plates and the session banner: the run's slits in the well, the darkest,
    /// then filled pips in `color` and empty ones in the panel colour, so the slits show across the whole run. A
    /// `reserve` pip before the run is always filled.
    func drawHealthPips(
        _ frames: [(x: CGFloat, width: CGFloat)], filled: Int, color: Color, rowY: CGFloat, height: CGFloat,
        reserve: (x: CGFloat, width: CGFloat)? = nil, slit: Color = AppPalette.well.swiftUI, empty: Color = AppPalette.panel.swiftUI
    ) {
        guard let first = frames.first, let last = frames.last else { return }
        let runStart = reserve?.x ?? first.x
        fill(Path(CGRect(x: runStart, y: rowY, width: last.x + last.width - runStart, height: height)), with: .color(slit))
        if let reserve {
            fill(Path(CGRect(x: reserve.x, y: rowY, width: reserve.width, height: height)), with: .color(color))
        }
        for (index, frame) in frames.enumerated() {
            let fillColor = index < filled ? color : empty
            fill(Path(CGRect(x: frame.x, y: rowY, width: frame.width, height: height)), with: .color(fillColor))
        }
    }
}

/// The disc's fill and its portrait over the plate, over its drop shadow and under its inner shadow, so it sits above
/// the bar's pulse. The status ring and glow go over it.
struct TrackerPortraitDisc: View, Equatable {
    let artwork: TrackerPlateArtwork
    let portrait: SessionPortrait?
    /// The surface the portrait stands on: its disc steps up with a raised one (the Battle Report's lit card), keeping its place against it. A stored input
    /// rather than the environment, so this `Equatable` view redraws when it changes (`TrackerPortraitOnly` reads the environment).
    var surface = SurfaceLevel.onWindow

    var body: some View {
        let fill = surface.window
        Canvas { context, _ in
            context.translateBy(x: TrackerPlateDesign.silhouetteMargin, y: TrackerPlateDesign.silhouetteMargin)
            context.fillDropShadow(artwork.discEdge, .raised)
            context.fill(artwork.discEdge, with: .color(fill.swiftUI))
            if let portrait {
                context.drawPortrait(portrait, in: artwork.discEdge, strength: TrackerPlateDesign.portraitStrength)
            }
            context.fillInnerShadow(artwork.discEdge, .discInner)
        }
        .silhouetteFrame(artwork.size)
    }
}

/// The disc's stroke and the ornaments, over the status ring. The stroke takes the disc's inner shadow where it covers
/// it, so the ring under it keeps its own colour. The stroke and every outline-role ornament are the plate's border
/// colour.
private struct TrackerPortraitOutline: View, Equatable {
    let artwork: TrackerPlateArtwork
    let barColor: NSColor
    /// The border and the cut-outs take the raised surface into account, so the portrait keeps its place against it (an input, as the disc's).
    var surface = SurfaceLevel.onWindow

    var body: some View {
        Canvas { context, _ in
            context.translateBy(x: TrackerPlateDesign.silhouetteMargin, y: TrackerPlateDesign.silhouetteMargin)
            context.drawLayer { ring in
                ring.clip(to: artwork.discRing)
                ring.stroke(artwork.disc, with: .color(surface.lineSoftSubtle.swiftUI), lineWidth: artwork.discStroke)
                ring.fillInnerShadow(artwork.discEdge, .discInner)
            }
            for ornament in artwork.ornaments {
                context.fill(ornament.path, with: .color(color(for: ornament.role)), style: FillStyle(eoFill: true))
            }
        }
        .silhouetteFrame(artwork.size)
    }

    private func color(for role: TrackerPlateShapes.Role) -> Color {
        switch role {
        case .outline: surface.lineSoftSubtle.swiftUI
        case .panel: surface.panel.swiftUI
        case .project: barColor.swiftUI
        }
    }
}

/// A plate: its band (`PlateBand`: the cursor or the hover band), then the art, the portrait's disc with its status ring and glow, and the text over it. The canvas is the SVG's, so it starts above a master's row by the crown pieces' reach. The portrait's
/// logo is drawn over it in the row's content layer. The master plate and the worker item (`WorkerItemView`) both draw through it.
struct TrackerNameplateBackground<Text: View>: View {
    /// The plate's paths (`TrackerMasterPlate.artwork`, `WorkerPlateDesign.artwork(plateWidth:)`), and the row's height: the disc's outer diameter.
    let artwork: TrackerPlateArtwork
    let rowHeight: CGFloat
    let color: NSColor
    let showsCursor: Bool
    var pointerOver = false
    let statusColor: NSColor?
    /// What the portrait's ring shows: a spinner while working, a still ring for the other active statuses.
    let ring: TrackerPortraitRing
    var finishColor: NSColor? = nil
    /// The class portrait or familiar on the disc; nil leaves the disc to the agent's logo, drawn over it.
    var portrait: SessionPortrait? = nil
    /// Whether the attached-session dot sits left of the disc: in the project colour, as the master's project name and side
    /// diamonds are. It draws outside the plate's silhouette, so it never moves the band, the hit shape or the layout.
    var showsAttachedDot = false
    /// The session's health score; nil (no score) draws no pips.
    var healthScore: Double? = nil
    let text: Text

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let band = PlateBand.color(showsCursor: showsCursor, pointerOver: pointerOver) {
                TrackerGlowView(path: artwork.glow, color: band.color)
                    .silhouetteFrame(artwork.size)
            }
            TrackerPlateArt(
                artwork: artwork,
                healthPips: healthScore.map { TrackerHealthPipsDraw(filled: TrackerHealthPips.filled(score: $0), startX: artwork.discEdge.boundingRect.maxX) }
            )
            .equatable()
            TrackerPortraitDisc(artwork: artwork, portrait: portrait)
                .equatable()
            if let statusColor {
                TrackerPortraitStatus(geometry: artwork.statusGeometry, color: statusColor, ring: ring, finishColor: finishColor)
            }
            TrackerPortraitOutline(artwork: artwork, barColor: TrackerNameplateColor.barLightness(color))
                .equatable()
            if showsAttachedDot {
                artwork.attachedDot
                    .fill(TrackerNameplateColor.barLightness(color).swiftUI)
                    .allowsHitTesting(false)
            }
            text
        }
        .frame(width: artwork.size.width, height: artwork.size.height, alignment: .topLeading)
        .offset(y: -TrackerPlateDesign.svgDiscInset)
        .frame(width: artwork.plateWidth, height: rowHeight, alignment: .topLeading)
    }
}

/// A session's round portrait alone, with no plate: the disc, its class portrait, the status ring and glow, and the ornaments, then the agent's
/// badge on it (or, with no class portrait, the agent's logo on the disc). The frame is the disc's outer diameter; the badge hangs
/// `badgeOverhang` past its left edge and bottom, and the ring and glow draw past it, so a caller leaves that room round it.
struct TrackerPortraitOnly: View {
    let portrait: SessionPortrait?
    let agent: String
    let status: TrackerStatusStyle
    let isMaster: Bool
    let barColor: NSColor
    /// The disc's outer diameter: the plate's own, or larger where the row wants a bigger portrait (the art scales whole, the badge does not).
    var diameter: CGFloat?
    /// The surface the portrait is on, handed to the `Equatable` pieces below so they redraw when it changes.
    @Environment(\.surfaceLevel) private var surface

    /// A master's disc and ring are `TrackerPlateDesign.panelPortrait`'s; a worker's are its plate's.
    private var artwork: TrackerPlateArtwork {
        isMaster ? TrackerPlateDesign.panelPortrait : WorkerPlateDesign.portraitArtwork
    }
    /// The disc's outer edge in the artwork's coordinates: where the portrait's frame starts, and how wide it is before scaling.
    private var discFrame: CGRect { artwork.discEdge.boundingRect }
    private var badgeDiameter: CGFloat { isMaster ? TrackerPlateDesign.badgeDiameter : WorkerItemMetrics.badgeDiameter }

    var body: some View {
        let nativeDiameter = discFrame.width
        let side = diameter ?? nativeDiameter
        let scale = side / nativeDiameter
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                TrackerPortraitDisc(artwork: artwork, portrait: portrait, surface: surface)
                    .equatable()
                TrackerPortraitStatus(geometry: artwork.statusGeometry, color: status.color, ring: status.ring, finishColor: status.finishColor)
                TrackerPortraitOutline(artwork: artwork, barColor: barColor, surface: surface)
                    .equatable()
            }
            .frame(width: artwork.size.width, height: artwork.size.height, alignment: .topLeading)
            .scaleEffect(scale, anchor: .topLeading)
            .offset(x: -discFrame.minX * scale, y: -discFrame.minY * scale)
            if portrait == nil {
                TrackerAgentMark(agent: agent, shortcutNumber: nil, diameter: side, logoSide: side * TrackerPlateDesign.logoShare)
            } else {
                // Its left edge and bottom edge hang `badgeOverhang` outside the disc's.
                TrackerAgentBadge(agent: agent, diameter: badgeDiameter)
                    .offset(x: -TrackerPlateDesign.badgeOverhang, y: side + TrackerPlateDesign.badgeOverhang - badgeDiameter)
            }
        }
        .frame(width: side, height: side, alignment: .topLeading)
        .accessibilityHidden(true)
    }
}

private extension View {
    /// Sizes a silhouette layer to its canvas plus the margin on every side, offset so the canvas origin stays put.
    func silhouetteFrame(_ canvas: CGSize) -> some View {
        let margin = TrackerPlateDesign.silhouetteMargin
        return frame(width: canvas.width + 2 * margin, height: canvas.height + 2 * margin)
            .offset(x: -margin, y: -margin)
    }
}

/// The plate band: a solid Core Animation shape in the silhouette path's shape, so it hugs the whole plate and portrait.
private struct TrackerGlowView: NSViewRepresentable {
    let path: CGPath
    let color: NSColor

    func makeNSView(context: Context) -> TrackerGlowNSView {
        TrackerGlowNSView()
    }

    func updateNSView(_ view: TrackerGlowNSView, context: Context) {
        view.configure(path: path, color: color)
    }
}

/// The band is a filled shape layer with no shadow or blur, so its edge is hard. It holds one opacity, with no animation.
final class TrackerGlowNSView: NSView {
    static let bandOpacity: Float = 0.6

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func makeBackingLayer() -> CALayer {
        CAShapeLayer()
    }

    func configure(path: CGPath, color: NSColor) {
        guard let shape = layer as? CAShapeLayer else { return }
        shape.isGeometryFlipped = true
        shape.path = path
        shape.fillColor = color.cgColor
        shape.opacity = Self.bandOpacity
    }
}

/// One line of plate text. `baseline` is the y its glyphs stand on, snapped to the display's pixels, and `x` and
/// `width` set the box it aligns within. A baseline half a pixel off the grid snaps up: the SVGs centre each line's
/// cap height in its strip on half points, and the half pixel up keeps the lowercase that fills most lines from
/// sitting on the strip's bottom edge at 1x. The text hangs off a zero-size anchor, so it never grows its container. A line
/// that `castsShadow` has the SVGs' text drop shadow under it.
struct TrackerPlateLine: View {
    let text: String
    let font: NSFont
    let color: NSColor
    let x: CGFloat
    let width: CGFloat
    let baseline: CGFloat
    var alignment: Alignment = .leading
    var castsShadow = false
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .overlay(alignment: .topLeading) {
                label
                    .frame(width: width, alignment: alignment)
                    .alignmentGuide(.top) { $0[.firstTextBaseline] }
            }
            .offset(x: x, y: pixelBaseline)
    }

    /// The baseline on the first whole pixel at or below it.
    private var pixelBaseline: CGFloat {
        (baseline * displayScale - 0.5).rounded(.up) / displayScale
    }

    @ViewBuilder private var label: some View {
        let line = Text(text)
            .font(font.swiftUI)
            .foregroundStyle(color.swiftUI)
            .lineLimit(1)
            .truncationMode(.tail)
        if castsShadow {
            line.shadow(
                color: AppPalette.shadow.swiftUI.opacity(TrackerPlateShadow.textOpacity),
                radius: TrackerPlateShadow.textBlur,
                y: TrackerPlateShadow.textDrop
            )
        } else {
            line
        }
    }
}

/// The elapsed time of a working session as `01m20s`, as the SVGs set it. `content` gets the string, empty when the
/// session has no time to show. A time that counts from an instant redraws once a second on the shared duration clock
/// while it is on screen; a fixed or empty one is drawn once, with no clock.
struct TrackerElapsedTime<Content: View>: View {
    /// The turn's clock, nil while the session does not work: no other state shows a time.
    let clock: TurnClock?
    @ViewBuilder let content: (String) -> Content

    init(clock: TurnClock?, @ViewBuilder content: @escaping (String) -> Content) {
        self.clock = clock
        self.content = content
    }

    init(session: TrackerSession, @ViewBuilder content: @escaping (String) -> Content) {
        self.init(clock: TrackerRenderer.status(for: session).kind == .working ? TurnClock(session) : nil, content: content)
    }

    /// Whether the string changes as time passes: the session counts from an instant and shows a time.
    static func isLive(clock: TurnClock?) -> Bool {
        guard case .since = clock else {
            return false
        }
        return !TrackerRenderer.durationLabel(clock: clock).isEmpty
    }

    var body: some View {
        if Self.isLive(clock: clock) {
            TrackerLiveElapsedTime(clock: clock, content: content)
        } else {
            content(TrackerSession.unitTime(TrackerRenderer.durationLabel(clock: clock)))
        }
    }
}

/// A time that counts. It reads the duration clock, so it redraws once a second, and holds a subscription on it while on
/// screen. The string comes from the instant of the redraw, so a stale tick never shows an old time.
private struct TrackerLiveElapsedTime<Content: View>: View {
    let clock: TurnClock?
    let content: (String) -> Content

    @Environment(\.pageVisibility) private var page

    var body: some View {
        // A hidden page reads no tick, so the shared clock does not redraw it. Reading the flag redraws it on show, from the instant of
        // that redraw: the time is current on the first frame, with no tick waited for.
        if page.isShowing {
            let _ = TrackerPulseClock.durations.time
        }
        content(TrackerSession.unitTime(TrackerRenderer.durationLabel(clock: clock)))
            .modifier(TrackerPulseSubscription(isActive: true, clock: .durations))
    }
}

/// The master plate's text, drawn in the background over the portrait: the project name in its tab, the title and
/// the elapsed time on the title strip, and the snippet on the band below, as the SVG sets them.
struct TrackerPlateText: View {
    let rendered: TrackerRenderedSession
    let projectName: String
    let look: RowLook
    let showSessionID: Bool

    private var session: TrackerSession { rendered.session }
    private var title: String { showSessionID ? session.id : (session.title.isEmpty ? session.id : session.title) }
    private var snippet: String { TrackerRenderer.snippet(for: session) }
    private var titleColor: NSColor { look.text.color }

    var body: some View {
        ZStack(alignment: .topLeading) {
            TrackerPlateLine(
                text: projectName,
                font: AppFonts.monoSmall,
                color: TrackerNameplateColor.barLightness(rendered.groupColor),
                x: TrackerMasterPlate.textX,
                width: TrackerMasterPlate.textRightEdge - TrackerMasterPlate.textX,
                baseline: TrackerMasterPlate.projectBaseline
            )
            TrackerElapsedTime(session: session) { time in
                TrackerPlateTitleRow(title: title, time: time, layout: TrackerMasterPlate.textLayout, color: titleColor)
            }
            if !snippet.isEmpty {
                TrackerPlateLine(
                    text: snippet,
                    font: AppFonts.trackerSummary,
                    color: AppPalette.textMeta,
                    x: TrackerMasterPlate.textX,
                    width: TrackerMasterPlate.textRightEdge - TrackerMasterPlate.textX,
                    baseline: TrackerMasterPlate.snippetBaseline,
                    castsShadow: true
                )
            }
        }
    }
}

/// The title on a plate's title strip, and the time right-aligned on its row while there is one. The time's column fits its string. Shared by the
/// master plate and the worker item, which draws the worker plate at its own width (`layout.rightEdge`).
struct TrackerPlateTitleRow: View {
    let title: String
    let time: String
    let layout: TrackerPlateTextLayout
    let color: NSColor
    /// Where the title must end at the latest, short of something else on the strip (the worker item's TUI badge); nil for the layout's own end.
    var titleEnd: CGFloat?
    /// The tracker's plates cast a soft shadow under the title; the Battle Report's flat ones do not.
    var castsShadow = true

    var body: some View {
        let timeWidth = TrackerPlateTextLayout.timeWidth(for: time)
        let titleWidth = min(layout.titleWidth(time: time), titleEnd.map { $0 - layout.titleX } ?? .infinity)
        return ZStack(alignment: .topLeading) {
            TrackerPlateLine(
                text: title,
                font: AppFonts.trackerTitle,
                color: color,
                x: layout.titleX,
                width: max(titleWidth, 0),
                baseline: layout.titleBaseline,
                castsShadow: castsShadow
            )
            if !time.isEmpty {
                TrackerPlateLine(
                    text: time,
                    font: AppFonts.trackerTime,
                    color: AppPalette.textMeta,
                    x: layout.rightEdge - timeWidth,
                    width: timeWidth,
                    baseline: layout.timeBaseline,
                    alignment: .trailing
                )
            }
        }
    }
}
