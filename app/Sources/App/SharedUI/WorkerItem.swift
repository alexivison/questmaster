import AppKit
import QuestmasterCore
import SwiftUI

/// The worker plate's geometry, drawn at 1x from `Type=Worker.svg` (233 x 44), with the paths the SVG's own. The plate is a
/// slim body the disc overlaps at its left end: the title strip on top and the narration strip under it. Only the straight
/// runs lengthen or shorten with the width the item is given, so the disc, the corners and the strips' ends stay the SVG's.
/// The row is the disc's outer diameter (40) tall, and the disc sits on the 5pt grid.
enum WorkerPlateDesign {
    /// The SVG's own indent: its art, and so the row's coordinates here, put the disc's left edge this far from the row's left edge.
    /// `WorkerItemView` draws the plate this far left, so its frame starts at the disc.
    static let discColumn = Space.section
    /// The row: the disc's outer diameter tall. The disc and its ring stand on its top and bottom edges.
    static let height = ControlHeight.bar
    static let artHeight: CGFloat = 45

    /// The disc's centre in row points, and its outer diameter: the SVG's disc path radius plus half its stroke (19 + 1). The
    /// centre sits on whole points and the diameter is even, so the portrait's frame starts on whole points too.
    static let portraitCenter = CGPoint(x: 20 + discColumn, y: 20)
    static let discDiameter: CGFloat = 40
    /// The agent logo shown on a disc with no class portrait: 0.6 of the disc, 24 of the 40. It sits on whole points in the
    /// disc; a 25 would centre on a half point and blur at 1x.
    static let logoSide = discDiameter * TrackerPlateDesign.logoShare
    static let portraitOrigin = CGPoint(x: portraitCenter.x - discDiameter / 2, y: portraitCenter.y - discDiameter / 2)

    /// The text column's start in row points, `Space.row` past the disc's round edge: 65 (the disc spans 20-60).
    static let textX = portraitCenter.x + discDiameter / 2 + Space.row
    /// Each text line's baseline in row points, as the SVG sets it: the title and time on the title strip (the time half a
    /// point higher), and the narration on the strip below. Each centres its cap height in its strip, so most sit on half
    /// points, which snap half a pixel up at 1x.
    static let titleBaseline: CGFloat = 20.5
    static let timeBaseline: CGFloat = 20
    static let narrationBaseline: CGFloat = 36.5

    static func textLayout(rightEdge: CGFloat) -> TrackerPlateTextLayout {
        TrackerPlateTextLayout(titleX: textX, rightEdge: rightEdge, titleBaseline: titleBaseline, timeBaseline: timeBaseline)
    }

    private static let body = "M22 4.5H227C229.761 4.5 232 6.73858 232 9.5V34.5C232 37.2614 229.761 39.5 227 39.5H22V4.5Z"
    private static let titleStrip = "M25 6.5H227C228.6569 6.5 230 7.8431 230 9.5V23.5C230 24.6046 229.105 25.5 228 25.5H25V6.5Z"
    private static let narrationStrip = "M25 27.5H228C229.105 27.5 230 28.3954 230 29.5V34.5C230 36.1569 228.6569 37.5 227 37.5H25V27.5Z"

    /// The plate with its right edge `plateWidth` from the row's left edge. Building one parses the SVG's paths, so each width's is held: the
    /// plates in a window share a few widths, and a resize drag only passes through new ones (the table starts over at its limit).
    static func artwork(plateWidth: CGFloat) -> TrackerPlateArtwork {
        artworks.value(for: plateWidth) { makeArtwork(plateWidth: plateWidth) }
    }

    /// The portrait's own plate, the disc alone at its fixed width.
    static let portraitArtwork = artwork(plateWidth: discDiameter + discColumn)

    private static let artworks = BoundedCache<CGFloat, TrackerPlateArtwork>(limit: 100)

    private static func makeArtwork(plateWidth: CGFloat) -> TrackerPlateArtwork {
        TrackerPlateArtwork(
            size: CGSize(width: plateWidth + Space.row, height: artHeight),
            shorteningBy: 232 + discColumn - TrackerPlateDesign.svgDiscInset - plateWidth,
            tab: nil,
            body: body,
            titleStrip: titleStrip,
            bar: nil,
            snippetStrip: narrationStrip,
            disc: TrackerPlateDisc(center: CGPoint(x: 22, y: 22), radius: 19, stroke: 2),
            ornaments: [],
            offset: CGSize(width: discColumn - TrackerPlateDesign.svgDiscInset, height: 0)
        )
    }
}

/// The worker item's own geometry: the agent badge on the disc, the TUI badge on the title strip, and the session id at the narration strip's right end.
enum WorkerItemMetrics {
    /// The narration line ends this far short of the session id, and the TUI badge this far short of the turn's time.
    static let textGap = Space.item

    /// The agent badge on a class portrait's disc (`Type=Worker`'s Focus mock): a round badge `badgeDiameter` across holding the agent's logo, ringed like the disc, its left edge and its bottom edge `badgeOverhang` outside the disc's (the mock measured 4 and 5).
    static let badgeDiameter: CGFloat = 20
    static let badgeOverhang = Space.row
    /// The badge's frame origin in row points.
    static let badgeOrigin = CGPoint(
        x: WorkerPlateDesign.portraitOrigin.x - badgeOverhang,
        y: WorkerPlateDesign.portraitOrigin.y + WorkerPlateDesign.discDiameter + badgeOverhang - badgeDiameter
    )

    /// The session id's width on the strip: its characters in the strip's font, rounded up so it never truncates.
    static func idWidth(_ id: String) -> CGFloat {
        (id as NSString).size(withAttributes: [.font: AppFonts.workerStrip]).width.rounded(.up)
    }

    /// The TUI badge on the title strip: the terminal glyph, `modeGap`, then the label in the time's font, both in the Possession teal. The
    /// label stands on the time's baseline and the glyph's centre `modeGlyphLift` above it, level with the capitals.
    static let modeLabel = "TUI"
    static let modeGlyphSide = Space.item
    static let modeGap = Space.row
    static let modeGlyphLift: CGFloat = 4

    /// One character of the badge's label font, which the label's width is counted in.
    static var advance: CGFloat {
        ("0" as NSString).size(withAttributes: [.font: AppFonts.trackerTime]).width
    }
    /// The label's width: its characters, rounded up so it never truncates.
    static var modeLabelWidth: CGFloat { (CGFloat(modeLabel.count) * advance).rounded(.up) }
    /// The badge's width: the glyph, its gap and the label.
    static var modeWidth: CGFloat { modeGlyphSide + modeGap + modeLabelWidth }
}

/// The worker item, one component for everywhere a worker is shown as a plate: the Worker Log's tag now, a dashboard later. It is the
/// worker's plate from `Type=Worker.svg`: the disc overlapping the slim plate's left end with the status ring and the class portrait and,
/// at its bottom-left, the agent's logo in a badge (a worker with no known class shows its agent's logo on the disc itself, and no badge),
/// the raised shadow, the title strip with the worker's title and, while it works, the time its current turn has run (the tracker's live
/// `TrackerElapsedTime`; "compacting" in its place while it compacts, working or not) with the TUI badge left of it when the worker runs as a TUI, and the narration strip with `strip` over the
/// worker's health pips, then the session id at its right end. It fills the width it is given, from the disc's left
/// edge, and is `WorkerPlateDesign.height` high. Everything it shows comes from `worker` except what differs by place:
///
/// - `title`: the worker's whole title (the item truncates it by width).
/// - `strip`: the narration strip's text. The Worker Log passes `model · effort`; the tracker once passed the worker's narration.
struct WorkerItemView: View {
    let worker: TrackerSession
    let title: String
    let strip: String
    /// Whether the title strip shows the turn's time and the narration strip the session id. The Dashboard's row shows both beside the plate.
    var showsTime = true
    var showsID = true
    /// Whether the TUI badge stands before the title (the Dashboard pane's header) rather than at the strip's right end.
    var badgeLeadsTitle = false
    /// Whether the TUI badge shows while the worker runs as a TUI; a compact list of plates leaves it out.
    var showsMode = true
    /// Whether the session id stands on the title line, right-aligned, instead of on the narration strip over the health bar (the Dashboard pane's plates).
    var idOnTitleLine = false

    private var portrait: SessionPortrait? { SessionPortrait(session: worker) }
    private var runsAsTUI: Bool { showsMode && HeadlessJump.runsAsTUI(worker) }

    var body: some View {
        GeometryReader { proxy in
            let artwork = WorkerPlateDesign.artwork(plateWidth: proxy.size.width + WorkerPlateDesign.discColumn)
            let status = TrackerRenderer.status(for: worker)
            ZStack(alignment: .topLeading) {
                TrackerNameplateBackground(
                    artwork: artwork,
                    rowHeight: WorkerPlateDesign.height,
                    color: AppPalette.line,
                    showsCursor: false,
                    isRecoloring: false,
                    statusColor: status.color,
                    ring: status.ring,
                    finishColor: status.finishColor,
                    portrait: portrait,
                    healthScore: worker.healthScore,
                    text: WorkerItemText(
                        worker: worker, title: title, strip: strip, runsAsTUI: runsAsTUI, rightEdge: artwork.plateWidth - Space.item,
                        showsTime: showsTime, showsID: showsID, badgeLeadsTitle: badgeLeadsTitle,
                        idOnTitleLine: idOnTitleLine
                    )
                )
                if portrait == nil {
                    // A worker with no known class has no familiar, so the agent's logo sits on the disc.
                    TrackerAgentMark(
                        agent: worker.agent, shortcutNumber: nil, diameter: WorkerPlateDesign.discDiameter, logoSide: WorkerPlateDesign.logoSide
                    )
                    .offset(x: WorkerPlateDesign.portraitOrigin.x, y: WorkerPlateDesign.portraitOrigin.y)
                } else {
                    TrackerAgentBadge(agent: worker.agent, diameter: WorkerItemMetrics.badgeDiameter)
                        .offset(x: WorkerItemMetrics.badgeOrigin.x, y: WorkerItemMetrics.badgeOrigin.y)
                }
            }
            .offset(x: -WorkerPlateDesign.discColumn)
        }
        .frame(height: WorkerPlateDesign.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([title, strip, worker.id] + (runsAsTUI ? [WorkerItemMetrics.modeLabel] : [])).filter { !$0.isEmpty }.joined(separator: ", "))
    }
}

/// The item's text, in the plate's canvas as the master plate's is: the title and the live time on the title strip (the time only while the
/// worker works), with the TUI badge at the strip's right end, left of the time when there is one; then `strip` on the strip under it and the
/// worker's session id at that strip's right end.
private struct WorkerItemText: View {
    let worker: TrackerSession
    let title: String
    let strip: String
    let runsAsTUI: Bool
    /// The text column's right edge in the plate's canvas.
    let rightEdge: CGFloat
    let showsTime: Bool
    let showsID: Bool
    var badgeLeadsTitle = false
    var idOnTitleLine = false

    var body: some View {
        // The narration strip's right end holds the session id; the model line ends `textGap` short of it.
        let id = showsID ? worker.id.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let idWidth = min(WorkerItemMetrics.idWidth(id), max(rightEdge - WorkerPlateDesign.textX, 0))
        ZStack(alignment: .topLeading) {
            TrackerElapsedTime(session: worker) { shownTime in
                let time = showsTime ? TrackerCompactingOverlay.timeSlot(for: worker, turnTime: shownTime) : ""
                // The title strip's right end, from the right: the time (while the worker works, or "compacting" while it compacts), then the TUI badge `textGap` short of it;
                // the title ends the title row's own gap short of the badge.
                let badgeRight = time.isEmpty ? rightEdge : rightEdge - TrackerPlateTextLayout.timeWidth(for: time) - WorkerItemMetrics.textGap
                // Leading, the badge stands at the title's start and the title starts `textGap` past it.
                let leads = runsAsTUI && badgeLeadsTitle
                let titleLayout = leads
                    ? TrackerPlateTextLayout(
                        titleX: WorkerPlateDesign.textX + WorkerItemMetrics.modeWidth + WorkerItemMetrics.textGap, rightEdge: rightEdge,
                        titleBaseline: WorkerPlateDesign.titleBaseline, timeBaseline: WorkerPlateDesign.timeBaseline
                    )
                    : WorkerPlateDesign.textLayout(rightEdge: rightEdge)
                ZStack(alignment: .topLeading) {
                    TrackerPlateTitleRow(
                        title: title, time: time, layout: titleLayout,
                        color: RowLook.pick(highlighted: false, areaFocused: true).text.color,
                        titleEnd: titleEnd(leads: leads, badgeRight: badgeRight, idWidth: idWidth)
                    )
                    if runsAsTUI {
                        WorkerItemModeBadge(
                            rightEdge: leads ? WorkerPlateDesign.textX + WorkerItemMetrics.modeWidth : badgeRight,
                            baseline: WorkerPlateDesign.timeBaseline
                        )
                    }
                }
            }
            if !strip.isEmpty {
                TrackerPlateLine(
                    text: strip,
                    font: AppFonts.workerStrip,
                    // The model line takes the title's colour; the session id beside it stays meta.
                    color: RowLook.pick(highlighted: false, areaFocused: true).text.color,
                    x: WorkerPlateDesign.textX,
                    width: max(rightEdge - idWidth - WorkerItemMetrics.textGap - WorkerPlateDesign.textX, 0),
                    baseline: WorkerPlateDesign.narrationBaseline,
                    castsShadow: true
                )
            }
            if !id.isEmpty {
                TrackerPlateLine(
                    text: id,
                    font: AppFonts.workerStrip,
                    color: AppPalette.textMeta,
                    x: rightEdge - idWidth,
                    width: idWidth,
                    baseline: idOnTitleLine ? WorkerPlateDesign.timeBaseline : WorkerPlateDesign.narrationBaseline,
                    alignment: .trailing,
                    castsShadow: true
                )
            }
        }
    }
}

extension WorkerItemText {
    /// Where the title must end, short of what shares its line: the TUI badge at the right end, or the id when it stands on the title line.
    fileprivate func titleEnd(leads: Bool, badgeRight: CGFloat, idWidth: CGFloat) -> CGFloat? {
        let badge: CGFloat? = runsAsTUI && !leads ? badgeRight - WorkerItemMetrics.modeWidth - TrackerPlateTextLayout.titleTimeGap : nil
        let id: CGFloat? = idOnTitleLine && idWidth > 0 ? rightEdge - idWidth - WorkerItemMetrics.textGap : nil
        switch (badge, id) {
        case let (badge?, id?): return min(badge, id)
        case let (badge?, nil): return badge
        case let (nil, id?): return id
        case (nil, nil): return nil
        }
    }
}

/// The TUI badge: the terminal glyph and "TUI" in the Possession teal, on the title strip's right end (left of the turn's time while there is
/// one), shown while the worker runs as a TUI. The label stands on the time's baseline (drawn as a plate line, so it snaps as the time does)
/// and the glyph's centre sits
/// `modeGlyphLift` above it, on the device grid.
struct WorkerItemModeBadge: View {
    let rightEdge: CGFloat
    let baseline: CGFloat
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let top = ((baseline - WorkerItemMetrics.modeGlyphLift - WorkerItemMetrics.modeGlyphSide / 2) * displayScale).rounded() / displayScale
        ZStack(alignment: .topLeading) {
            if let image = AppIcon.discShellTerminal.image(glyphSide: WorkerItemMetrics.modeGlyphSide, tint: AppPalette.chatPossession) {
                Image(nsImage: image)
                    .offset(x: rightEdge - WorkerItemMetrics.modeWidth, y: top)
            }
            TrackerPlateLine(
                text: WorkerItemMetrics.modeLabel,
                font: AppFonts.trackerTime,
                color: AppPalette.chatPossession,
                x: rightEdge - WorkerItemMetrics.modeLabelWidth,
                width: WorkerItemMetrics.modeLabelWidth,
                baseline: baseline,
                alignment: .trailing
            )
        }
    }
}
