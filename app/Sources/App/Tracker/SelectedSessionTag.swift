import AppKit
import QuestmasterCore
import SwiftUI

/// The attached plate's title, id and project, whether its class has a sprite or not. Shell rows and missing attachments
/// have no banner or reserved avatar slot.
struct SelectedSessionTagContent {
    let title: String
    let id: String
    let projectName: String
    let projectColor: NSColor
    /// The session's health score; nil draws the project's bar whole, with no pips.
    var healthScore: Double? = nil

    static func make(currentTerminalSessionID: String?, tracker: TrackerRenderedTracker) -> SelectedSessionTagContent? {
        guard let id = TerminalSessionChipResolver.cleanSessionID(currentTerminalSessionID),
              let match = matchingPlate(id: id, tracker: tracker) else {
            return nil
        }
        let title = match.rendered.session.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return SelectedSessionTagContent(
            title: title.isEmpty ? match.rendered.session.id : title,
            id: match.rendered.session.id,
            projectName: match.repoName.isEmpty ? "ungrouped" : match.repoName,
            projectColor: TrackerNameplateColor.barLightness(match.rendered.groupColor),
            healthScore: match.rendered.session.healthScore
        )
    }

    private static func matchingPlate(id: String, tracker: TrackerRenderedTracker) -> (repoName: String, rendered: TrackerRenderedSession)? {
        for repo in tracker.repos {
            for group in repo.groups {
                if let rendered = group.root.session.id == id ? group.root : group.workers.first(where: { $0.session.id == id }) {
                    return (repo.repo.name, rendered)
                }
            }
        }
        return nil
    }
}

/// The tag's geometry, from `Main Chat Session Tag.svg` on the spacing scale: the id tab 15 high over a frame that holds the
/// title's band and the project's bar inside a rim. The rim and the corner radii are the SVG's own.
enum SelectedSessionTagMetrics {
    /// The frame's rim, which also divides the band from the bar (the SVG's 1.5 stroke).
    static let borderWidth: CGFloat = 1.5
    static let tabHeight = ControlHeight.chip
    /// The tab sits this far in from each side of the frame.
    static let tabInset = Space.row
    static let tabRadius: CGFloat = 4
    static let frameRadius: CGFloat = 5
    /// The curve the rim encloses: the band and the bar clip to it, so neither draws over the rim's rounded corners.
    static var innerRadius: CGFloat { frameRadius - borderWidth }
    static let bandHeight = Space.section
    static let barHeight = Space.item
    /// The title's padding on each side of its band.
    static let titlePadding = Space.item
    /// The banner spans a master plate's width, regardless of the title's length.
    static let width = TrackerAvatarMetrics.slotWidth

    /// The frame's height: a rim above the band, a rim between the band and the bar, and a rim below the bar.
    static var frameHeight: CGFloat { 3 * borderWidth + bandHeight + barHeight }
    static var height: CGFloat { tabHeight + frameHeight }
}

/// The attached session's banner beneath the avatar: its id on a tab, its title on a band and its project on a bar in
/// the project's colour. With a health score the bar is ten equal health pips, filled ones in the project's colour. The band and the bar clip to the rim's inner curve. It spans a master plate's width and truncates long titles. The frame casts the raised shadow.
/// A click copies the id.
struct SelectedSessionTag: View {
    let content: SelectedSessionTagContent
    let onCopyID: (String) -> Void

    var body: some View {
        let width = SelectedSessionTagMetrics.width
        VStack(spacing: 0) {
            idTab(width: width - 2 * SelectedSessionTagMetrics.tabInset)
            frame(width: width)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard !content.id.isEmpty else { return }
            onCopyID(content.id)
        }
    }

    private func idTab(width: CGFloat) -> some View {
        let radius = SelectedSessionTagMetrics.tabRadius
        return Text(content.id)
            .font(AppFonts.monoSmall.swiftUI)
            .foregroundStyle(AppPalette.textMeta.swiftUI)
            .lineLimit(1)
            .frame(width: width, height: SelectedSessionTagMetrics.tabHeight)
            .background(
                UnevenRoundedRectangle(
                    topLeadingRadius: radius, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: radius, style: .circular
                )
                .fill(AppPalette.panel.swiftUI)
            )
    }

    /// The project's bar: whole in the project's colour, or the health pips across it with filled ones in that colour.
    private var projectBar: some View {
        Canvas { context, size in
            let color = content.projectColor.swiftUI
            guard let score = content.healthScore else {
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(color))
                return
            }
            // Ten equal pips from edge to edge: the points left over widen the slits.
            let frames = TrackerHealthPips.flushFrames(start: 0, end: size.width.rounded(.down), minGap: TrackerHealthPipsMetrics.gap)
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(AppPalette.well.swiftUI))
            context.drawHealthPips(frames, filled: TrackerHealthPips.filled(score: score), color: color, rowY: 0, height: size.height)
        }
    }

    private func frame(width: CGFloat) -> some View {
        let radius = SelectedSessionTagMetrics.frameRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
        return VStack(spacing: SelectedSessionTagMetrics.borderWidth) {
            Text(content.title)
                .font(AppFonts.trackerPanelTitle.swiftUI)
                .foregroundStyle(AppPalette.textBody.swiftUI)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, SelectedSessionTagMetrics.titlePadding)
                .frame(maxWidth: .infinity)
                .frame(height: SelectedSessionTagMetrics.bandHeight)
                .background(AppPalette.item.swiftUI)
            Text(content.projectName)
                .font(AppFonts.monoSmall.swiftUI)
                .foregroundStyle(AppPalette.textBody.swiftUI)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: SelectedSessionTagMetrics.barHeight)
                .background(projectBar)
        }
        .clipShape(RoundedRectangle(cornerRadius: SelectedSessionTagMetrics.innerRadius, style: .circular))
        .padding(SelectedSessionTagMetrics.borderWidth)
        .frame(width: width)
        .background(shape.fill(AppPalette.line.swiftUI))
        .elevation(.raised, of: shape)
    }
}
