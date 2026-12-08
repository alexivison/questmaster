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
            text
                .font(AppFonts.monoSmall.swiftUI)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.trailing, DashboardLayout.pillPadding)
        .frame(height: DashboardLayout.pillHeight)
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
        .frame(width: DashboardLayout.pillHeight, height: DashboardLayout.pillHeight)
    }

    /// The parts joined by a dim dot, as one run so it truncates as text does.
    private var text: Text {
        let dot = Text(" \u{00B7} ").foregroundStyle(AppPalette.textMeta.swiftUI)
        return parts.enumerated().reduce(Text("")) { text, entry in
            let part = Text(entry.element).foregroundStyle(AppPalette.muted.swiftUI)
            return entry.offset == 0 ? part : text + dot + part
        }
    }
}

/// A small clock: a ring and two hands.
struct DashboardClockGlyph: View {
    var body: some View {
        let side = DashboardLayout.clockSide
        ZStack {
            Circle().stroke(AppPalette.textMeta.swiftUI, lineWidth: Token.Size.divider)
            DashboardLayout.clockHands(in: side).stroke(AppPalette.textMeta.swiftUI, lineWidth: Token.Size.divider)
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

/// The master's plate: the tracker's own plate art and text, minus what the row shows beside it (the snippet and the turn's time), with the
/// session id in the tab.
struct DashboardMasterPlate: View {
    let rendered: TrackerRenderedSession
    let projectName: String

    private typealias Plate = TrackerMasterPlate
    private var session: TrackerSession { rendered.session }
    private var portrait: SessionPortrait? { SessionPortrait(session: session) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            TrackerNameplateBackground(
                artwork: Plate.artwork,
                rowHeight: Plate.canvasSize.height,
                color: rendered.groupColor,
                showsCursor: false,
                isRecoloring: false,
                statusColor: rendered.status.color,
                ring: .ring(status: rendered.status.kind),
                finishColor: rendered.status.finishColor,
                portrait: portrait,
                healthScore: session.healthScore,
                text: TrackerPlateText(
                    rendered: rendered,
                    projectName: projectName,
                    look: RowLook.pick(highlighted: false, areaFocused: true),
                    showSessionID: false,
                    showsSnippet: false,
                    showsTime: false,
                    showsIDInTab: true
                )
            )
            if portrait == nil {
                TrackerAgentMark(
                    agent: session.agent,
                    shortcutNumber: nil,
                    diameter: Plate.portraitDiameter,
                    logoSide: Plate.logoSide
                )
                .offset(x: Plate.portraitOrigin.x, y: Plate.portraitOrigin.y)
            } else {
                TrackerAgentBadge(agent: session.agent)
                    .offset(x: Plate.badgeOrigin.x, y: Plate.badgeOrigin.y)
            }
        }
        .frame(width: Plate.canvasSize.width, height: Plate.canvasSize.height, alignment: .topLeading)
    }
}

/// The state line over a row's text: the clock and how long ago the session last spoke, its state in brackets in the state's colour, and
/// the turn's time in parentheses while it works.
struct DashboardStateLine: View {
    let session: TrackerSession
    let status: TrackerStatusStyle

    var body: some View {
        HStack(spacing: Space.row) {
            if let spoke = session.lastChatAt {
                DashboardClockGlyph()
                // The age moves by the minute.
                TimelineView(.everyMinute) { context in
                    Text(DashboardAge.label(since: spoke, now: context.date))
                        .font(AppFonts.chat.swiftUI)
                        .foregroundStyle(AppPalette.text.swiftUI)
                }
                .fixedSize()
            }
            Text("[\(status.classification.label.prefix(1).uppercased() + status.classification.label.dropFirst())]")
                .font(AppFonts.chat.swiftUI)
                .foregroundStyle(status.color.swiftUI)
                .fixedSize()
            TrackerElapsedTime(session: session) { time in
                if !time.isEmpty {
                    Text("(\(time))")
                        .font(AppFonts.chat.swiftUI)
                        .foregroundStyle(AppPalette.textMeta.swiftUI)
                        .fixedSize()
                }
            }
        }
        .frame(height: DashboardLayout.stateLineHeight, alignment: .leading)
    }
}
