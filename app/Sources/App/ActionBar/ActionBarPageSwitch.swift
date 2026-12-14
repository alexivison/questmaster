import AppKit
import QuestmasterCore
import SwiftUI

/// The header's page switch: Terminal | Battle Report in a capsule, the selected page's pill sliding between the two. Core decides the spans and
/// the form the header has room for (`HeaderPageSwitch`); the view draws them and runs the slide once, on the flight easing over `standard`
/// (nothing under Reduce Motion). A click on the page already showing does nothing; a click on the other asks the app to flip
/// (`onSwitch`, the same toggle as ⇧⌘B).
struct ActionBarPageSwitch: View {
    let measure: HeaderPageSwitch
    let form: HeaderPageSwitch.Form
    let selected: HeaderPageSwitch.Page
    let onSwitch: () -> Void

    /// The two names measured in the page font, with the metrics' padding and icon segment.
    static func measure() -> HeaderPageSwitch {
        HeaderPageSwitch(
            terminalLabelWidth: labelWidth("Terminal"), battleReportLabelWidth: labelWidth("Battle Report"),
            labelPadding: Double(ActionBarMetrics.switchLabelPadding), iconSegmentWidth: Double(ActionBarMetrics.switchIconSegment)
        )
    }

    private static func labelWidth(_ text: String) -> Double {
        Double((text as NSString).size(withAttributes: [.font: AppFonts.chat]).width.rounded(.up))
    }

    var body: some View {
        let pill = measure.pill(selected: selected, form: form)
        let look = ActionBarButtonLook.of(active: true, on: false, hovered: false)
        let trackLook = ActionBarButtonLook.of(active: false, on: false, hovered: false)
        let track = Capsule()
        ZStack(alignment: .leading) {
            track.fill(trackLook.fill.color.swiftUI)
            Capsule().fill(look.fill.color.swiftUI)
                .overlay(Capsule().strokeBorder(look.border.color.swiftUI, lineWidth: 1))
                .frame(width: CGFloat(pill.width), height: ActionBarMetrics.switchHeight)
                .offset(x: CGFloat(pill.x))
            HStack(spacing: 0) {
                ForEach(HeaderPageSwitch.Page.allCases, id: \.self) { page in
                    ActionBarPageSegment(
                        page: page, form: form, width: CGFloat(measure.segment(page, form: form).width), isSelected: page == selected,
                        onSwitch: onSwitch
                    )
                }
            }
        }
        .overlay(track.strokeBorder(trackLook.border.color.swiftUI, lineWidth: 1).allowsHitTesting(false))
        .frame(width: CGFloat(measure.width(form: form)), height: ActionBarMetrics.switchHeight)
        .animation(Motion.flightAnimation(.standard), value: selected)
    }
}

/// One segment: its name or glyph in the look's colour (the selected page's at `textSelected`, the other's at `textMeta` and lit under the pointer).
private struct ActionBarPageSegment: View {
    let page: HeaderPageSwitch.Page
    let form: HeaderPageSwitch.Form
    let width: CGFloat
    let isSelected: Bool
    let onSwitch: () -> Void
    @State private var isHovered = false

    var body: some View {
        let look = ActionBarButtonLook.of(active: isSelected, on: false, hovered: isHovered && !isSelected)
        Button(action: { if !isSelected { onSwitch() } }) {
            content(look)
                .frame(width: width, height: ActionBarMetrics.switchHeight)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(tooltip)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private func content(_ look: ActionBarButtonLook) -> some View {
        switch form {
        case .labelled:
            Text(title)
                .font((isSelected ? AppFonts.chatName : AppFonts.chat).swiftUI)
                .foregroundStyle(look.icon.color.swiftUI)
                .lineLimit(1)
                .fixedSize()
        case .icon:
            if let image = icon.image(glyphSide: ActionBarMetrics.iconSide, tint: look.icon.color, filled: look.filled) {
                Image(nsImage: image)
            }
        }
    }

    private var title: String {
        page == .terminal ? "Terminal" : "Battle Report"
    }

    private var icon: AppIcon {
        page == .terminal ? .discShellTerminal : .dashboardPage
    }

    private var tooltip: String {
        let name = page == .terminal ? "Show Terminal" : "Show Battle Report"
        return "\(name)  \(Keymap.Command.toggleDashboard.displayGlyph)"
    }
}

/// The session tally in the header while the Battle Report shows: the first of `HeaderTally.forms` whose whole line fits the room beside the switch
/// (`ViewThatFits`), else nothing. The page's summary bar no longer carries it.
struct ActionBarTally: View {
    let summary: DashboardSummary

    var body: some View {
        let forms = HeaderTally.forms(for: summary)
        ViewThatFits(in: .horizontal) {
            ForEach(Array(forms.enumerated()), id: \.offset) { index, form in
                if index == forms.count - 1 {
                    line(form)
                } else {
                    line(form).fixedSize(horizontal: true, vertical: false)
                }
            }
        }
    }

    private func line(_ form: HeaderTally.Form) -> some View {
        HStack(spacing: ActionBarMetrics.tallyEntryGap) {
            if form.showsTotal {
                Text(summary.totalLabel)
                    .foregroundStyle(AppPalette.textMeta.swiftUI)
            }
            ForEach(form.entries, id: \.kind) { entry in
                switch form.style {
                case .labelled:
                    HStack(spacing: 0) {
                        Text("[\(entry.label)]").foregroundStyle(TrackerRenderer.color(for: entry.kind).swiftUI)
                        Text("(\(entry.count))").foregroundStyle(AppPalette.textMeta.swiftUI)
                    }
                case .dot:
                    HStack(spacing: ActionBarMetrics.tallyDotGap) {
                        Circle().fill(TrackerRenderer.color(for: entry.kind).swiftUI)
                            .frame(width: ActionBarMetrics.tallyDotDiameter, height: ActionBarMetrics.tallyDotDiameter)
                        Text("\(entry.count)").foregroundStyle(AppPalette.textMeta.swiftUI)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(entry.label) \(entry.count)")
                }
            }
        }
        .font(AppFonts.chat.swiftUI)
        .lineLimit(1)
        .allowsHitTesting(false)
    }
}
