import AppKit
import QuestmasterCore
import SwiftUI

/// The Worker Log's bottom block: a band over the tab row, and the row's insets. The band holds the familiars standing over their tabs on the
/// All tab, and the familiar beside the worker tag on a worker's tab, so the block keeps its height between the two.
enum WorkerLogTabMetrics {
    /// The tab row's gap above the panel's bottom edge: about what the header's title keeps from the top edge (its letters sit ~15pt down).
    static let bottomInset = Space.item + Space.row
    /// The gap between the band and the tab row: a standing figure's feet are this far above the row. The design (`Worker Chat (All).png`)
    /// puts the feet 20 above the labels' baseline, which the row's 17-down baseline makes 3; snapped to the scale, 5.
    static let bandGap = Space.row
    /// What the tab row alone takes from the panel's bottom: the row and the inset under it.
    static let reserved = TextTabMetrics.height + bottomInset
    /// The scoop radius plus `Space.item`: the scoop's edge sits 25pt in, 10 up, so the tabs keep 10pt clear of it.
    static let sideInset = ScoopedRectangle.radius + Space.item
    /// What lies between two tab labels: the separator's gap on each side of its diamond.
    static let separatorSpan = 2 * TextTabMetrics.separatorGap + TextTabMetrics.svgDiamondDiagonal
    /// The agent stack over the All tab (`Worker Chat All Tab.png`): one disc per agent, `TrackerPlateDesign.badgeDiameter` across (the design's
    /// 26 snapped to the scale), each `markerStep` right of the one before it (the design's 11, widened to 15 on the user's ask, 2026-12-07, so the discs overlap less) and behind it, with the agent's worker count in
    /// a row over it. The row is `countRow` high and the count's baseline stands `countBaseline` down in it, 4 over the discs' tops as the
    /// design has it. The whole is as tall as the discs and the row.
    static let markerDiameter = TrackerPlateDesign.badgeDiameter
    static let markerStep = Space.item + Space.row
    /// Pi's mark in the stack: its ink is about 14 high in the design, which is 23 of its box (the ink fills 0.59 of it), 2 less than the disc.
    static let markerPiLogoSide = markerDiameter - 2
    static let countRow = ControlHeight.chip
    static let countBaseline: CGFloat = 11
    static let markerHeight = countRow + markerDiameter
    /// The stack's width for `count` discs.
    static func markerWidth(count: Int) -> CGFloat {
        count > 0 ? markerDiameter + CGFloat(count - 1) * markerStep : 0
    }
    /// The room the familiar beside the worker plate keeps on each side, over the feed's own insets: it stands this much further in from the
    /// panel's left edge (`familiarLeading`) and this much further from the plate (`familiarToPlate`); the plate shortens to keep its right edge.
    static let familiarMargin = Space.row
    static let familiarLeading = WorkerChatMetrics.inset + familiarMargin
    static let familiarToPlate = Space.item + familiarMargin
    /// The named space the block's geometry is read in.
    static let space = "workerLogBottom"
}

/// Where each tab's familiar stands on the row, in the bottom block's space, read as the row lays out and scrolls: the middle of its slot.
/// A reference holder, not state: reading it never redraws anything. A position is kept only while the familiar stands on its tab, so it is
/// where the tab was when the familiar left for the tag.
@MainActor
final class WorkerLogTabPositions {
    private(set) var resting: [String: CGFloat] = [:]

    func report(_ id: String, centreX: CGFloat, resting isResting: Bool) {
        if isResting {
            resting[id] = centreX
        }
    }
}

/// The Worker Log's tabs: All, then one text tab per worker in the tracker's order, pinned under the feed, a diamond between each pair as in
/// the other text tab rows (`TextTab`). On the All tab each worker's familiar stands centred above its own tab and the agent stack above All;
/// they scroll with the tabs, so the side fades cover them too. A tab is as wide as its label and never narrower than what stands on it.
struct WorkerLogTabRow: View {
    let workers: [WorkerLogWorker]
    /// The selected worker's id; nil selects All.
    let selectedID: String?
    /// Whether the panel has the keys, which a selected tab's look follows.
    let areaFocused: Bool
    let stage: WorkerLogSpriteStage
    /// The band's height over the tabs.
    let bandHeight: CGFloat
    /// The agents with workers under the master, which mark the All tab.
    let agentStack: [WorkerLogAgentStack.Entry]
    let positions: WorkerLogTabPositions
    let onSelect: (String?) -> Void
    /// Edit Session on a worker, from its tab's context menu.
    var onEditSession: (String) -> Void = { _ in }

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        // A tab joining or leaving, or an entrance playing, redraws the row on every frame; a still row draws once.
        if stage.isAnimatingTabs {
            // The timeline only triggers redraws: the row reads the stage's one clock, as the whole block does.
            TimelineView(.animation) { _ in
                row(at: stage.now)
            }
        } else {
            row(at: stage.now)
        }
    }

    private func row(at now: TimeInterval) -> some View {
        let entries = stage.entries(at: now)
        let tabs = layout(entries: entries)
        return TabStripScroll(selectedIndex: selectedIndex(in: entries), height: rowHeight, alignment: .leading, topOverflow: headroom(entries: entries)) {
            HStack(alignment: .bottom, spacing: 0) {
                column(index: 0, entry: nil, width: tabs[0].width, presence: 1, phase: nil, at: now)
                    .id(0)
                ForEach(Array(entries.enumerated()), id: \.element.id) { offset, entry in
                    column(
                        index: offset + 1, entry: entry, width: tabs[offset + 1].width, presence: stage.tabsMotion.presence(of: entry.id, at: now),
                        phase: stage.tabsMotion.phase(of: entry.id, at: now), at: now
                    )
                    .id(offset + 1)
                }
            }
        }
    }

    private var rowHeight: CGFloat {
        bandHeight + (bandHeight > 0 ? WorkerLogTabMetrics.bandGap : 0) + TextTabMetrics.height
    }

    /// How far above the band the familiars on the tabs can draw (`WorkerLogSprite.headroom`): the strip opens its top by this much. The band is
    /// as tall as the resting figures, so a bubble, an effect or an entrance rises past it.
    private func headroom(entries: [WorkerLogSpriteStage.Entry]) -> CGFloat {
        let reach = entries.compactMap { entry in
            entry.familiar.flatMap { WorkerLogFamiliarMetrics(classID: $0.classID, size: .tab, displayScale: displayScale)?.reach }
        }.max() ?? 0
        return CGFloat(WorkerLogSprite.headroom(reach: Double(reach), band: Double(bandHeight)))
    }

    /// Index 0 is All; a worker's tab follows it in the row's order.
    private func selectedIndex(in entries: [WorkerLogSpriteStage.Entry]) -> Int {
        selectedID.flatMap { id in entries.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
    }

    /// The tabs' widths, All first: each label's own, or what stands on it if that is wider. The gap between two is the separator's span.
    private func layout(entries: [WorkerLogSpriteStage.Entry]) -> [WorkerLogTabLayout.Tab] {
        let titles = ["All"] + entries.map(\.worker.name)
        let widths = titles.map { Double(($0 as NSString).size(withAttributes: [.font: AppFonts.workerTabSelected]).width) }
        let minimums = [Double(WorkerLogTabMetrics.markerWidth(count: agentStack.count))] + entries.map { entry in
            guard let familiar = entry.familiar,
                  let metrics = WorkerLogFamiliarMetrics(classID: familiar.classID, size: .tab, displayScale: displayScale) else {
                return 0
            }
            return Double(metrics.width)
        }
        return WorkerLogTabLayout.tabs(labelWidths: widths, minimumWidths: minimums, gap: Double(WorkerLogTabMetrics.separatorSpan))
    }

    /// One tab with its band, and the separator before it (all but All). A tab joining or leaving takes `presence` of its place (and its
    /// separator's) in the row and fades with it, so the tabs after it slide over as it opens or closes.
    private func column(index: Int, entry: WorkerLogSpriteStage.Entry?, width: CGFloat, presence: Double, phase: WorkerLogTabsMotion.Phase?, at now: TimeInterval) -> some View {
        let id = entry?.id
        let title = entry?.worker.name ?? "All"
        let selected = !(entry?.isLeaving ?? false) && id == selectedID
        let separator = index > 0 ? WorkerLogTabMetrics.separatorSpan : 0
        return VStack(alignment: .trailing, spacing: WorkerLogTabMetrics.bandGap) {
            if bandHeight > 0 {
                slot(entry: entry, width: width, phase: phase, at: now)
            }
            HStack(spacing: 0) {
                if index > 0 {
                    TextTabSeparator()
                }
                TextTab(
                    title: title,
                    selected: selected,
                    areaFocused: areaFocused,
                    previewHovered: false,
                    width: width,
                    onSelect: {
                        if !(entry?.isLeaving ?? false) {
                            onSelect(id)
                        }
                    }
                )
                .help("Show \(title)")
                .contextMenu {
                    // Not on All and not on a tab that is leaving.
                    if let target = WorkerLogSessionAction.contextMenuTarget(tabID: id, isLeaving: entry?.isLeaving ?? false) {
                        Button("Edit Session…") {
                            onEditSession(target)
                        }
                    }
                }
            }
        }
        .frame(width: separator + width, alignment: .trailing)
        .opacity(presence)
        .frame(width: separator + width, alignment: .leading)
        .frame(width: (separator + width) * CGFloat(presence), alignment: .leading)
    }

    /// The band over a tab: the familiar standing on it while the All tab is selected (and it is not on its way), or the agent stack over
    /// All. It reports where it stands, so a familiar that slides to or from the tag knows where its tab is. A joined familiar waits for its
    /// tab to land, then plays its entrance.
    private func slot(entry: WorkerLogSpriteStage.Entry?, width: CGFloat, phase: WorkerLogTabsMotion.Phase?, at now: TimeInterval) -> some View {
        ZStack(alignment: .bottom) {
            if let entry {
                if let familiar = entry.familiar {
                    // A click on the resting box selects the worker's tab, as a click on its label does; the art's headroom above it is the feed's.
                    let selectable = WorkerLogSprite.takesClick(place: stage.place(of: entry.id, at: now), isLeaving: entry.isLeaving)
                    let select: (() -> Void)? = selectable ? { onSelect(entry.id) } : nil
                    switch stage.tabFamiliar(of: entry, phase: phase, at: now) {
                    case .hidden: EmptyView()
                    case .standing: WorkerLogFamiliarView(familiar: familiar, size: .tab, displayScale: displayScale, onSelect: select)
                    case .entering(let elapsed): WorkerLogFamiliarView(familiar: familiar, size: .tab, displayScale: displayScale, entrance: elapsed, onSelect: select)
                    }
                }
            } else if WorkerLogSpriteMotion.showsAllMarker(selectedID: selectedID) {
                WorkerLogAllMarker(entries: agentStack)
                    .contentShape(Rectangle())
                    .onTapGesture { onSelect(nil) }
            }
        }
        .frame(width: width, height: bandHeight, alignment: .bottom)
        .background {
            if let entry, !entry.isLeaving {
                let resting = stage.place(of: entry.id, at: now) == .tab
                GeometryReader { proxy in
                    Color.clear
                        .onChange(of: proxy.frame(in: .named(WorkerLogTabMetrics.space)).midX, initial: true) { _, centreX in
                            positions.report(entry.id, centreX: centreX, resting: resting)
                        }
                }
            }
        }
    }
}

/// The agent stack over the All tab (`Worker Chat All Tab.png`): one dark disc per agent with workers under the master, each holding the agent's
/// logo, overlapping left to right with the leftmost in front and a soft shadow, and the agent's worker count centred in a row above it.
struct WorkerLogAllMarker: View {
    let entries: [WorkerLogAgentStack.Entry]

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                VStack(spacing: 0) {
                    BaselineText("\(entry.count)", font: AppFonts.monoSmall, color: AppPalette.muted, baseline: WorkerLogTabMetrics.countBaseline)
                        .frame(width: WorkerLogTabMetrics.markerDiameter, height: WorkerLogTabMetrics.countRow)
                    TrackerAgentBadge(
                        agent: entry.agent, diameter: WorkerLogTabMetrics.markerDiameter, border: AppPalette.line, piLogoSide: WorkerLogTabMetrics.markerPiLogoSide
                    )
                    .elevation(.raised, of: Circle())
                }
                .offset(x: CGFloat(index) * WorkerLogTabMetrics.markerStep)
                .zIndex(Double(entries.count - index))
            }
        }
        .frame(width: WorkerLogTabMetrics.markerWidth(count: entries.count), height: WorkerLogTabMetrics.markerHeight, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entries.map { "\($0.count) \(AgentKind.displayName(for: $0.agent))" }.joined(separator: ", "))
    }
}
