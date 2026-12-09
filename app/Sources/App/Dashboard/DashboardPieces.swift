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
}

/// `model · effort` in muted text with a dimmer dot. When it is short of room only the model gives way, cut in its middle: the effort
/// after it is never cut.
struct DashboardRuntimeText: View {
    let parts: [String]

    var body: some View {
        HStack(spacing: 0) {
            if let model = parts.first {
                Text(model)
                    .foregroundStyle(AppPalette.muted.swiftUI)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            ForEach(Array(parts.dropFirst().enumerated()), id: \.offset) { _, part in
                Text(" \u{00B7} ")
                    .foregroundStyle(AppPalette.textMeta.swiftUI)
                    .fixedSize()
                Text(part)
                    .foregroundStyle(AppPalette.muted.swiftUI)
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
        let side = DashboardLayout.clockSide
        ZStack {
            Circle().stroke(AppPalette.text.swiftUI, lineWidth: Token.Size.divider)
            DashboardLayout.clockHands(in: side).stroke(AppPalette.text.swiftUI, lineWidth: Token.Size.divider)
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
    /// The plate's right edge from its left: the pane stretches the tracker's plate across its width.
    let width: CGFloat

    private typealias Plate = TrackerMasterPlate
    private var session: TrackerSession { rendered.session }
    private var portrait: SessionPortrait? { SessionPortrait(session: session) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            TrackerNameplateBackground(
                artwork: TrackerPlateDesign.topLevel(plateWidth: width, docked: true),
                rowHeight: Plate.canvasSize.height,
                color: rendered.groupColor,
                showsCursor: false,
                isRecoloring: false,
                statusColor: rendered.status.color,
                ring: rendered.status.ring,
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
                    showsIDInTab: true,
                    projectBaseline: TrackerPlateDesign.dockedProjectBaseline,
                    plateWidth: width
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
        .frame(width: width, height: Plate.canvasSize.height, alignment: .topLeading)
    }
}

/// A label in brackets in a state's colour: `[Working]`, `[Blocked]`, `[Low Health]`. The list's state tags and the sidebar's Attention tags are this.
struct DashboardBracketTag: View {
    let label: String
    let color: NSColor

    var body: some View {
        Text("[\(label)]")
            .font(AppFonts.chat.swiftUI)
            .foregroundStyle(color.swiftUI)
            .fixedSize()
    }
}

/// A session's state in brackets in the state's colour, and the turn's time in parentheses while it works: `[Working](1h30m)`. The time is
/// meta text in a worker's meta block and body text in a master's header and the pane's state line, as the design draws them.
struct DashboardStateTag: View {
    let session: TrackerSession
    let status: TrackerStatusStyle
    var timeColor = AppPalette.textMeta

    var body: some View {
        HStack(spacing: 0) {
            DashboardBracketTag(label: status.classification.label.prefix(1).uppercased() + status.classification.label.dropFirst(), color: status.color)
            TrackerElapsedTime(session: session) { time in
                if !time.isEmpty {
                    Text("(\(time))")
                        .font(AppFonts.chat.swiftUI)
                        .foregroundStyle(timeColor.swiftUI)
                        .fixedSize()
                }
            }
        }
    }
}

/// The clock and the session's age, from when it was created: `2d 3h 40m`. Nothing for a row that reports no creation time.
struct DashboardAgeClock: View {
    let session: TrackerSession

    var body: some View {
        if let created = session.createdAt {
            HStack(spacing: Space.row) {
                DashboardClockGlyph()
                // The age moves by the minute.
                TimelineView(.everyMinute) { context in
                    Text(DashboardAge.label(since: created, now: context.date))
                        .font(AppFonts.chat.swiftUI)
                        .foregroundStyle(AppPalette.text.swiftUI)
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
            .frame(height: DashboardLayout.composeHeight)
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
