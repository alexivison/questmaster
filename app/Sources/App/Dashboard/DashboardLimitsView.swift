import AppKit
import QuestmasterCore
import SwiftUI

/// The Limits section pinned at the sidebar's foot: a row for each account that has reported one. It reads the store itself and counts on the
/// page's clock, so its times and ages redraw nothing else. It is no stop of the sidebar's keys; a click on Claude's row reads its usage again.
struct DashboardLimitsSection: View {
    let store: DashboardStore
    var previewHovered = false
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
                    ForEach(rows) { row in
                        DashboardLimitsRowView(
                            row: row, isRefreshing: row.canRefresh && store.usageRefresh.isRunning, previewHovered: previewHovered,
                            onClick: { store.usageRefresh.start(row) }
                        )
                    }
                }
            }
            .padding(.top, rows.isEmpty ? 0 : DashboardLayout.sidebarSpacing)
            .modifier(TrackerPulseSubscription(isActive: !rows.isEmpty, clock: .durations))
        }
    }
}

/// An account's row: its agent's logo, then the 5-hour and the weekly line, each a label, ten pips, the percent and when the window starts
/// over. The tooltip has the exact figures. A row that can be refreshed is clickable all over, takes the sidebar rows' hover outline, and
/// while its usage is being read has the working spinner where its logo stands.
private struct DashboardLimitsRowView: View {
    let row: DashboardLimits.Row
    let isRefreshing: Bool
    let previewHovered: Bool
    let onClick: () -> Void

    private var opacity: Double { row.isDimmed ? DashboardLayout.limitStaleOpacity : 1 }

    var body: some View {
        HStack(spacing: Space.item) {
            mark
                .frame(width: DashboardLayout.limitLogoSide)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(row.lines) { line($0) }
            }
            .opacity(opacity)
        }
        .padding(.horizontal, Space.item)
        .frame(height: DashboardLayout.limitRowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if row.canRefresh {
                DashboardSidebarRowSurface(
                    look: DashboardLook.sidebarRow(isActive: false, isCursor: false, areaFocused: false), previewHovered: previewHovered,
                    fillOpacity: opacity
                )
            } else {
                RoundedRectangle(cornerRadius: DashboardLayout.rowRadius).fill(AppPalette.panel.swiftUI).opacity(opacity)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onClick)
        .help(row.tooltip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.account) limits")
        .accessibilityValue(row.tooltip)
        .accessibilityAddTraits(row.canRefresh ? .isButton : [])
    }

    @ViewBuilder
    private var mark: some View {
        if isRefreshing {
            SpinnerRingView(stroke: ShellMetrics.dockTopBarSpinnerStroke)
                .frame(width: DashboardLayout.limitLogoSide, height: DashboardLayout.limitLogoSide)
        } else if let image = TrackerAgentMark.image(for: row.account, side: DashboardLayout.limitLogoSide, tint: AppPalette.agentMarkTint) {
            Image(nsImage: image)
                .opacity(opacity)
        }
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
