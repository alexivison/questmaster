import AppKit
import QuestmasterCore
import SwiftUI

/// Geometry of the Worker Log's worker tag, measured from the user's `Chat Worker Tag.png` and the Worker Log mock it sits
/// in (no SVG came with them, so the plate is traced from the PNG): a plate as wide as the log's content, 50 high, with a
/// notch cut from each corner, a 1pt `line` border inside its `item` fill and the raised shadow. The portrait disc is the
/// tracker's worker disc (40 across, a 2pt stroke), `inset` from the plate's left edge; the title, the model and the
/// time stand 10 from the disc and from the right edge. All three lines are the chat font (12pt): the title and the time
/// in `textBody`, the model and effort in `textMeta`, a `line` dot between the two. The title and the time share one
/// baseline and the model line has its own, measured from the plate's top; the TUI badge sits under the time on the
/// model line's.
enum WorkerTagMetrics {
    static let height: CGFloat = 50
    /// The plate's left edge to the disc, and the time's right edge to the plate's.
    static let inset = Space.item
    /// The disc to the text, and the text to the time.
    static let textGap = Space.item
    static let discDiameter = TrackerPlateDesign.workerDiscDiameter
    static let discStroke: CGFloat = 2
    /// How far each corner is cut: a straight run, a diagonal and a step, each half this across. Plate art, like the
    /// tracker plates' ornaments, not spacing.
    static let notch: CGFloat = 8
    /// The baselines, down from the plate's top.
    static let titleBaseline: CGFloat = 21
    static let detailBaseline: CGFloat = 38
    /// The health pips' strip, as the tracker plate's narration strip: a band on the detail row from the disc's right edge to the plate's right
    /// edge, which the model line is drawn over. It spans the line's ink (about 29 to 41) with 4 to spare, from `pipsTop` to `pipsBottomInset` above the plate's bottom.
    static let pipsTop = 5 * Space.row
    static let pipsBottomInset = Space.row
    static let pipsStart = discOrigin.x + discDiameter

    /// The time shares the title's line in every mode, as the TUI mock draws it, so nothing moves when a worker switches
    /// between headless and a TUI: the TUI badge sits under it on the detail line.
    static let timeBaseline = titleBaseline

    /// Where the disc starts in the plate, and its centre.
    static let discOrigin = CGPoint(x: inset, y: (height - discDiameter) / 2)
    static let discCenter = CGPoint(x: discOrigin.x + discDiameter / 2, y: height / 2)
    /// Where the text starts: `textGap` past the disc.
    static let textX = inset + discDiameter + textGap

    /// One character of the chat font: the time's six characters and the dot's two-character cell are counted in these.
    static var advance: CGFloat {
        ("0" as NSString).size(withAttributes: [.font: AppFonts.chat]).width
    }
    /// The time is always six characters (`12m56s`, `01h30m`), so its column is that wide.
    static var timeWidth: CGFloat { (6 * advance).rounded(.up) }
    /// The gap between the model and the effort, the dot centred in it.
    static var separatorWidth: CGFloat { 2 * advance }

    /// The TUI badge, on the detail line against the right inset: the terminal glyph, `modeGap`, then the label, both in
    /// the Possession teal. The glyph side is the mock's ink (about 12 by 11 against the plate's 50) on the nearest 5, and
    /// the glyph's centre stands `modeGlyphLift` above the label's baseline, level with the capitals.
    static let modeLabel = "TUI"
    static let modeGlyphSide: CGFloat = 15
    static let modeGap = Space.row
    static let modeGlyphLift: CGFloat = 4
    /// The badge's width: the glyph, its gap and the label's characters.
    static var modeWidth: CGFloat { modeGlyphSide + modeGap + (CGFloat(modeLabel.count) * advance).rounded(.up) }
}

/// The tag's outline: the plate with a notch cut from each of its corners, so the body's four corners step out to an ear on
/// each side. Clockwise from the body's top-left corner; the notch is a straight run down, a diagonal and a step out.
struct WorkerTagPlateShape: Shape {
    func path(in rect: CGRect) -> Path {
        let notch = WorkerTagMetrics.notch
        let half = notch / 2
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + notch, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - notch, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - notch, y: rect.minY + half))
        path.addLine(to: CGPoint(x: rect.maxX - half, y: rect.minY + notch))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + notch))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - notch))
        path.addLine(to: CGPoint(x: rect.maxX - half, y: rect.maxY - notch))
        path.addLine(to: CGPoint(x: rect.maxX - notch, y: rect.maxY - half))
        path.addLine(to: CGPoint(x: rect.maxX - notch, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + notch, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + notch, y: rect.maxY - half))
        path.addLine(to: CGPoint(x: rect.minX + half, y: rect.maxY - notch))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - notch))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + notch))
        path.addLine(to: CGPoint(x: rect.minX + half, y: rect.minY + notch))
        path.addLine(to: CGPoint(x: rect.minX + notch, y: rect.minY + half))
        path.closeSubpath()
        return path
    }
}

/// The worker tag: the worker's portrait and ring, its title over `model · effort`, and, while it works, the time its
/// current turn has run. It fills the width it is given and is `WorkerTagMetrics.height` high. What it shows, and when,
/// is `WorkerTag`'s.
struct WorkerTagView: View {
    let tag: WorkerTag

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                plate(width: proxy.size.width)
                    .frame(width: proxy.size.width, height: WorkerTagMetrics.height)
                portrait
                texts(width: proxy.size.width)
            }
        }
        .frame(height: WorkerTagMetrics.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([tag.title] + tag.runtime + (tag.runsAsTUI ? [WorkerTagMetrics.modeLabel] : [])).joined(separator: ", "))
    }

    private func plate(width: CGFloat) -> some View {
        WorkerTagPlateShape()
            .fill(AppPalette.item.swiftUI)
            .overlay {
                if let score = tag.healthScore {
                    WorkerTagHealthPips(score: score, width: width)
                        .clipShape(WorkerTagPlateShape())
                }
            }
            .overlay(
                // Half of a stroke twice as wide lands inside the plate.
                WorkerTagPlateShape()
                    .stroke(AppPalette.line.swiftUI, lineWidth: 2 * Token.Size.divider)
                    .clipShape(WorkerTagPlateShape())
            )
            .elevation(.raised, of: WorkerTagPlateShape())
    }

    /// The tracker's worker disc: the fill and portrait under the status ring, the stroke over it. A worker with no known
    /// class has no familiar, so the agent's logo sits on the disc, as it does on its plate.
    private var portrait: some View {
        let status = TrackerRenderer.status(for: tag.worker)
        return ZStack(alignment: .topLeading) {
            WorkerTagDisc(portrait: tag.portrait)
                .offset(x: WorkerTagMetrics.discOrigin.x, y: WorkerTagMetrics.discOrigin.y)
            TrackerPortraitStatus(
                geometry: TrackerPortraitStatusGeometry(
                    center: WorkerTagMetrics.discCenter,
                    pathRadius: (WorkerTagMetrics.discDiameter - WorkerTagMetrics.discStroke) / 2,
                    stroke: WorkerTagMetrics.discStroke
                ),
                color: status.color,
                ring: .ring(status: status.kind, cast: nil),
                finishColor: status.finishColor
            )
            WorkerTagDiscOutline()
                .offset(x: WorkerTagMetrics.discOrigin.x, y: WorkerTagMetrics.discOrigin.y)
            if tag.portrait == nil {
                TrackerAgentMark(
                    agent: tag.worker.agent,
                    shortcutNumber: nil,
                    diameter: WorkerTagMetrics.discDiameter,
                    logoSide: TrackerPlateDesign.workerLogoSide
                )
                .offset(x: WorkerTagMetrics.discOrigin.x, y: WorkerTagMetrics.discOrigin.y)
            }
        }
    }

    @ViewBuilder
    private func texts(width: CGFloat) -> some View {
        let showsTime = tag.isWorking
        let timeSpace = showsTime ? WorkerTagMetrics.timeWidth + WorkerTagMetrics.textGap : 0
        let lineWidth = max(width - WorkerTagMetrics.textX - WorkerTagMetrics.inset, 0)
        BaselineText(tag.title, font: AppFonts.chat, color: AppPalette.textBody, baseline: WorkerTagMetrics.titleBaseline)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(width: max(lineWidth - timeSpace, 0), alignment: .leading)
            .offset(x: WorkerTagMetrics.textX)
        if !tag.runtime.isEmpty {
            // The time is on the title's line, so this line runs under the time's column, up to the TUI badge when
            // there is one.
            let badgeSpace = tag.runsAsTUI ? WorkerTagMetrics.modeWidth + WorkerTagMetrics.textGap : 0
            WorkerTagRuntime(parts: tag.runtime)
                .alignmentGuide(.top) { $0[.firstTextBaseline] - WorkerTagMetrics.detailBaseline }
                .frame(width: max(lineWidth - badgeSpace, 0), height: WorkerTagMetrics.height, alignment: .topLeading)
                .offset(x: WorkerTagMetrics.textX)
        }
        if tag.runsAsTUI {
            WorkerTagModeBadge()
                .alignmentGuide(.top) { $0[.firstTextBaseline] - WorkerTagMetrics.detailBaseline }
                .frame(width: lineWidth, height: WorkerTagMetrics.height, alignment: .topTrailing)
                .offset(x: WorkerTagMetrics.textX)
        }
        if showsTime {
            WorkerTagTurnTime(tag: tag)
                .frame(width: WorkerTagMetrics.timeWidth, alignment: .trailing)
                .offset(x: width - WorkerTagMetrics.inset - WorkerTagMetrics.timeWidth)
        }
    }
}

/// The worker's health pips (`TrackerHealthPips`, drawn as the tracker's plates and session banner draw them) on a recessed strip over the detail
/// row, as the tracker plate's narration strip: ten equal pips from the disc's right edge to the plate's right edge, filled in the health colour as
/// far as the score reaches. The disc and the model line draw over it.
private struct WorkerTagHealthPips: View {
    let score: Double
    let width: CGFloat

    var body: some View {
        Canvas { context, size in
            let strip = Path(CGRect(
                x: WorkerTagMetrics.pipsStart, y: WorkerTagMetrics.pipsTop,
                width: size.width - WorkerTagMetrics.pipsStart, height: size.height - WorkerTagMetrics.pipsBottomInset - WorkerTagMetrics.pipsTop
            ))
            context.fill(strip, with: .color(AppPalette.panel.swiftUI))
            let frames = TrackerHealthPips.frames(start: WorkerTagMetrics.pipsStart, end: size.width.rounded(), gap: TrackerHealthPipsMetrics.gap)
            context.drawHealthPips(
                frames, filled: TrackerHealthPips.filled(score: score), color: AppPalette.health.swiftUI,
                rowY: WorkerTagMetrics.pipsTop, height: strip.boundingRect.height
            )
            context.fillInnerShadow(strip, .strip)
        }
        .frame(width: width, height: WorkerTagMetrics.height)
        .allowsHitTesting(false)
    }
}

/// `model · effort` on one line in `textMeta`, a `line` dot centred in the gap between them. A part that is unknown is left
/// out with its dot.
private struct WorkerTagRuntime: View {
    let parts: [String]

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                if index > 0 {
                    Text("\u{00B7}")
                        .font(AppFonts.chat.swiftUI)
                        .foregroundStyle(AppPalette.line.swiftUI)
                        .frame(width: WorkerTagMetrics.separatorWidth)
                }
                Text(part)
                    .font(AppFonts.chat.swiftUI)
                    .foregroundStyle(AppPalette.textMeta.swiftUI)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }
}

/// The TUI badge: the terminal glyph and "TUI" in the Possession teal, shown while the worker runs as a TUI. Its baseline is
/// the label's, and the glyph's centre sits `modeGlyphLift` above it.
private struct WorkerTagModeBadge: View {
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: WorkerTagMetrics.modeGap) {
            if let image = AppIcon.discShellTerminal.image(glyphSide: WorkerTagMetrics.modeGlyphSide, tint: AppPalette.chatPossession) {
                Image(nsImage: image)
                    .alignmentGuide(.firstTextBaseline) { $0.height / 2 + WorkerTagMetrics.modeGlyphLift }
            }
            Text(WorkerTagMetrics.modeLabel)
                .font(AppFonts.chat.swiftUI)
                .foregroundStyle(AppPalette.chatPossession.swiftUI)
                .lineLimit(1)
        }
        .fixedSize()
    }
}

/// The turn's time, counting once a second on the tracker's shared duration clock while the tag is on screen. The string
/// comes from the instant of the redraw, so a stale tick never shows an old time.
private struct WorkerTagTurnTime: View {
    let tag: WorkerTag

    var body: some View {
        let _ = TrackerPulseClock.durations.time
        BaselineText(
            tag.turnTime(at: Date()) ?? "",
            font: AppFonts.chat,
            color: AppPalette.textBody,
            baseline: WorkerTagMetrics.timeBaseline
        )
        .lineLimit(1)
        .modifier(TrackerPulseSubscription(isActive: true, clock: .durations))
    }
}

/// The disc's fill, the portrait on it (washed toward the panel as on the plates) and the disc's inner shadow: the layer
/// the status ring sits over.
private struct WorkerTagDisc: View {
    let portrait: SessionPortrait?

    var body: some View {
        Canvas { context, size in
            let edge = Path(ellipseIn: CGRect(origin: .zero, size: size))
            context.fill(edge, with: .color(TrackerPlateDesign.discFill.swiftUI))
            if let portrait {
                context.drawPortrait(portrait, in: edge, strength: TrackerPlateDesign.portraitStrength)
            }
            context.fillInnerShadow(edge, .discInner)
        }
        .frame(width: WorkerTagMetrics.discDiameter, height: WorkerTagMetrics.discDiameter)
    }
}

/// The disc's stroke, over the ring, in the plate's border colour. It takes the disc's inner shadow where it covers it, so
/// the ring under it keeps its own colour.
private struct WorkerTagDiscOutline: View {
    var body: some View {
        Canvas { context, size in
            let stroke = WorkerTagMetrics.discStroke
            let edge = Path(ellipseIn: CGRect(origin: .zero, size: size))
            let center = Path(ellipseIn: CGRect(origin: .zero, size: size).insetBy(dx: stroke / 2, dy: stroke / 2))
            let band = Path(center.cgPath.copy(strokingWithWidth: stroke, lineCap: .butt, lineJoin: .miter, miterLimit: 10))
            context.drawLayer { ring in
                ring.clip(to: band)
                ring.stroke(center, with: .color(AppPalette.line.swiftUI), lineWidth: stroke)
                ring.fillInnerShadow(edge, .discInner)
            }
        }
        .frame(width: WorkerTagMetrics.discDiameter, height: WorkerTagMetrics.discDiameter)
    }
}
