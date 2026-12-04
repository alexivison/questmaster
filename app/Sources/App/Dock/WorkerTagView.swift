import AppKit
import QuestmasterCore
import SwiftUI

/// Geometry of the Worker Log's worker tag. The tag is the tracker's worker plate (`TrackerPlateDesign.workerArtwork`, the slim body with its
/// title strip and narration strip, the disc overlapping its left end, the raised shadow and the status ring), drawn by the tracker's own parts
/// (`TrackerNameplateBackground`, `TrackerPlateTitleRow`, `TrackerPlateLine`) at the log's width, so the two look the same. What is the tag's
/// own: the narration strip says `model · effort`, and the TUI badge stands at that strip's right end.
enum WorkerTagMetrics {
    /// The plate's row: the disc's outer diameter tall. The disc and its ring stand on its top and bottom edges.
    static let height = TrackerPlateDesign.workerSize.height
    /// The tracker's worker row starts this far left of its disc; the tag starts at the disc, so it is drawn this far left.
    static let discColumn = TrackerPlateDesign.workerShift
    /// The narration line ends this far short of the TUI badge.
    static let textGap = Space.item

    /// The TUI badge, on the narration strip's right end: the terminal glyph, `modeGap`, then the label, both in the Possession teal. The glyph
    /// fills the strip (`modeGlyphSide`) and its centre stands `modeGlyphLift` above the label's baseline, level with the capitals.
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

/// The worker tag: the tracker's worker plate for the worker's row, with the title and, while it works, the time its current turn has run, and on the
/// narration strip `model · effort` over the health pips. It fills the width it is given and is `WorkerTagMetrics.height` high. What it shows, and
/// when, is `WorkerTag`'s.
struct WorkerTagView: View {
    let tag: WorkerTag

    var body: some View {
        GeometryReader { proxy in
            let role = TrackerNameplateRole.worker
            let artwork = TrackerPlateDesign.workerArtwork(plateWidth: proxy.size.width + WorkerTagMetrics.discColumn)
            let status = TrackerRenderer.status(for: tag.worker)
            ZStack(alignment: .topLeading) {
                TrackerNameplateBackground(
                    role: role,
                    color: AppPalette.line,
                    showsCursor: false,
                    isRecoloring: false,
                    statusColor: status.color,
                    ring: .ring(status: status.kind, cast: nil),
                    finishColor: status.finishColor,
                    portrait: tag.portrait,
                    healthScore: tag.healthScore,
                    artworkOverride: artwork,
                    text: WorkerTagText(tag: tag, rightEdge: artwork.plateWidth - Space.item)
                )
                // A worker with no known class has no familiar, so the agent's logo sits on the disc, as it does on its plate.
                if tag.portrait == nil {
                    TrackerAgentMark(agent: tag.worker.agent, shortcutNumber: nil, diameter: role.portraitDiameter, logoSide: role.logoSide)
                        .offset(x: role.portraitOrigin.x, y: role.portraitOrigin.y)
                }
            }
            .offset(x: -WorkerTagMetrics.discColumn)
        }
        .frame(height: WorkerTagMetrics.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([tag.title] + tag.runtime + (tag.runsAsTUI ? [WorkerTagMetrics.modeLabel] : [])).joined(separator: ", "))
    }
}

/// The tag's text, in the plate's canvas as the tracker's is: the title and the live time on the title strip (the time only while the worker works,
/// as on the plate), then `model · effort` as the plate's narration on the strip under it, ending short of the TUI badge when there is one.
private struct WorkerTagText: View {
    let tag: WorkerTag
    /// The text column's right edge in the plate's canvas.
    let rightEdge: CGFloat

    private var role: TrackerNameplateRole { .worker }
    private var narration: String { tag.runtime.joined(separator: " \u{00B7} ") }

    var body: some View {
        let badgeSpace = tag.runsAsTUI ? WorkerTagMetrics.modeWidth + WorkerTagMetrics.textGap : 0
        ZStack(alignment: .topLeading) {
            TrackerElapsedTime(session: tag.worker) { time in
                TrackerPlateTitleRow(
                    title: tag.title, time: time, role: role, color: RowLook.pick(highlighted: false, areaFocused: true).text.color, rightEdge: rightEdge
                )
            }
            if !narration.isEmpty {
                TrackerPlateLine(
                    text: narration,
                    font: AppFonts.trackerSummary,
                    color: AppPalette.textMeta,
                    x: role.snippetX,
                    width: max(rightEdge - badgeSpace - role.snippetX, 0),
                    baseline: role.snippetBaseline,
                    castsShadow: true
                )
            }
            if tag.runsAsTUI {
                WorkerTagModeBadge(rightEdge: rightEdge, baseline: role.snippetBaseline)
            }
        }
    }
}

/// The TUI badge: the terminal glyph and "TUI" in the Possession teal, on the narration strip's right end, shown while the worker runs as a TUI.
/// The label stands on the narration's baseline (drawn as a plate line, so it snaps as the narration does) and the glyph's centre sits
/// `modeGlyphLift` above it, on the device grid.
private struct WorkerTagModeBadge: View {
    let rightEdge: CGFloat
    let baseline: CGFloat
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let top = ((baseline - WorkerTagMetrics.modeGlyphLift - WorkerTagMetrics.modeGlyphSide / 2) * displayScale).rounded() / displayScale
        ZStack(alignment: .topLeading) {
            if let image = AppIcon.discShellTerminal.image(glyphSide: WorkerTagMetrics.modeGlyphSide, tint: AppPalette.chatPossession) {
                Image(nsImage: image)
                    .offset(x: rightEdge - WorkerTagMetrics.modeWidth, y: top)
            }
            TrackerPlateLine(
                text: WorkerTagMetrics.modeLabel,
                font: AppFonts.trackerTime,
                color: AppPalette.chatPossession,
                x: rightEdge - WorkerTagMetrics.modeLabelWidth,
                width: WorkerTagMetrics.modeLabelWidth,
                baseline: baseline,
                alignment: .trailing
            )
        }
    }
}
