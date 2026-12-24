import AppKit
import QuestmasterCore
import SwiftUI

/// The Limits section pinned at the sidebar's foot: a row for each account that has reported one. It reads the store itself and counts on the
/// page's clock, so its times and ages redraw nothing else. It is no stop of the sidebar's keys, and a click does nothing.
struct DashboardLimitsSection: View {
    let store: DashboardStore
    @Environment(\.pageVisibility) private var page

    var body: some View {
        let accounts = store.usageLimits
        if !accounts.isEmpty {
            if page.isShowing {
                let _ = TrackerPulseClock.durations.time
            }
            let rows = DashboardLimits.rows(for: accounts, now: Date.now)
            VStack(alignment: .leading, spacing: DashboardLayout.sidebarSpacing) {
                if !rows.isEmpty {
                    DashboardSectionHeader(title: "Limits", titleColor: AppPalette.textBody)
                    ForEach(rows) { DashboardLimitsRowView(row: $0) }
                }
            }
            .padding(.top, rows.isEmpty ? 0 : DashboardLayout.sidebarSpacing)
            .modifier(TrackerPulseSubscription(isActive: !rows.isEmpty, clock: .durations))
        }
    }
}

/// An account's row: its agent's logo, then the 5-hour and the weekly line, each a label, ten pips, the percent and when the window starts
/// over. The tooltip has the exact figures.
private struct DashboardLimitsRowView: View {
    let row: DashboardLimits.Row

    var body: some View {
        HStack(spacing: Space.item) {
            Group {
                if let image = TrackerAgentMark.image(for: row.account, side: DashboardLayout.limitLogoSide, tint: AppPalette.agentMarkTint) {
                    Image(nsImage: image)
                }
            }
            .frame(width: DashboardLayout.limitLogoSide)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(row.lines) { line($0) }
            }
        }
        .padding(.horizontal, Space.item)
        .frame(height: DashboardLayout.limitRowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppPalette.panel.swiftUI, in: RoundedRectangle(cornerRadius: DashboardLayout.rowRadius))
        .opacity(row.isDimmed ? DashboardLayout.limitStaleOpacity : 1)
        .help(row.tooltip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.account) limits")
        .accessibilityValue(row.tooltip)
    }

    private func line(_ line: DashboardLimits.Line) -> some View {
        HStack(spacing: 0) {
            Text(line.label)
                .foregroundStyle(AppPalette.textMeta.swiftUI)
                .frame(width: DashboardLayout.limitLabelWidth, alignment: .leading)
            pips(line)
            Text(line.percent)
                .foregroundStyle(line.look.percent.color.swiftUI)
                .frame(width: DashboardLayout.limitPercentWidth, alignment: .trailing)
            Text(line.reset)
                .foregroundStyle(line.look.reset.color.swiftUI)
                .frame(width: DashboardLayout.limitResetWidth, alignment: .trailing)
        }
        .font(AppFonts.dashboardChat.swiftUI)
        .lineLimit(1)
        .frame(height: DashboardLayout.limitLineHeight)
    }

    private func pips(_ line: DashboardLimits.Line) -> some View {
        Canvas { context, size in
            let frames = TrackerHealthPips.flushFrames(start: 0, end: size.width, minGap: TrackerHealthPipsMetrics.gap)
            for (index, frame) in frames.enumerated() {
                let pip = CGRect(x: frame.x, y: 0, width: frame.width, height: size.height)
                let ink = index < line.filledPips ? line.look.pips : line.look.emptyPips
                context.fill(Path(roundedRect: pip, cornerRadius: DashboardLayout.limitPipRadius), with: .color(ink.color.swiftUI))
            }
        }
        .frame(width: DashboardLayout.limitPipsWidth, height: DashboardLayout.limitPipHeight)
    }
}
