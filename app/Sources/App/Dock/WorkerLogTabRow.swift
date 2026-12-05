import AppKit
import QuestmasterCore
import SwiftUI

/// The Worker Log's bottom block: a band over the pill row, and the row's insets. The band holds the familiars standing on their pills on the
/// All tab, and the familiar beside the worker tag on a worker's tab, so the block keeps its height between the two.
enum WorkerLogTabMetrics {
    /// The pill row's gap above the panel's bottom edge: about what the header's title keeps from the top edge (its letters sit ~15pt down).
    static let bottomInset = Space.item + Space.row
    /// The gap between the band and the pill row: a standing figure's feet are this far above its pill.
    static let bandGap = Space.item
    /// What the pill row alone takes from the panel's bottom: the row and the inset under it.
    static let reserved = PillTabMetrics.height + bottomInset
    /// The scoop radius plus `Space.item`: the scoop's edge sits 25pt in, 10 up, so the tabs keep 10pt clear of it.
    static let sideInset = ScoopedRectangle.radius + Space.item
    /// A pill's label stands this far in from each edge: clear of the scalloped ends.
    static let labelPadding = Space.item
    /// The master's marker over the All pill: the count's chip and the master's familiar's portrait under it (the design's 20 x 15 chip and
    /// 20pt disc), a `Space.row` apart.
    static let markerWidth: CGFloat = 20
    static let chipHeight: CGFloat = 15
    static let chipRadius: CGFloat = 4.5
    static let chipStroke: CGFloat = 1
    static let chipGap = Space.row
    static let portraitDiameter: CGFloat = 20
    /// The marker's height: the chip, `chipGap`, and the portrait under it.
    static let markerHeight = chipHeight + chipGap + portraitDiameter
    /// The room the familiar beside the worker plate keeps on each side, over the feed's own insets: it stands this much further in from the
    /// panel's left edge (`familiarLeading`) and this much further from the plate (`familiarToPlate`); the plate shortens to keep its right edge.
    static let familiarMargin = Space.row
    static let familiarLeading = WorkerChatMetrics.inset + familiarMargin
    static let familiarToPlate = Space.item + familiarMargin
    /// The named space the block's geometry is read in.
    static let space = "workerLogBottom"
}

/// Where each pill's familiar stands on the row, in the bottom block's space, read as the row lays out and scrolls: the middle of its slot.
/// A reference holder, not state: reading it never redraws anything. A position is kept only while the familiar stands on its pill, so it is
/// where the pill was when the familiar left for the tag.
@MainActor
final class WorkerLogTabPositions {
    private(set) var resting: [String: CGFloat] = [:]

    func report(_ id: String, centreX: CGFloat, resting isResting: Bool) {
        if isResting {
            resting[id] = centreX
        }
    }
}

/// The Worker Log's tabs: All, then one pill per worker in the tracker's order, pinned under the feed. The selected tab is the filled
/// pill. On the All tab each worker's familiar stands centred above its own pill and the master's count and portrait above All; they scroll
/// with the pills, so the side fades cover them too. A pill is as wide as its label and never narrower than the familiar on it.
struct WorkerLogTabRow: View {
    let workers: [WorkerLogWorker]
    /// The selected worker's id; nil selects All.
    let selectedID: String?
    /// Whether the panel has the keys, which a selected tab's look follows.
    let areaFocused: Bool
    let stage: WorkerLogSpriteStage
    /// The band's height over the pills.
    let bandHeight: CGFloat
    /// The master's familiar, which marks the All tab.
    let masterPortrait: SessionPortrait?
    let positions: WorkerLogTabPositions
    let onSelect: (String?) -> Void
    /// Edit Session on a worker, from its pill's context menu.
    var onEditSession: (String) -> Void = { _ in }

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        // A pill joining or leaving, or an entrance playing, redraws the row on every frame; a still row draws once.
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
                column(index: 0, entry: nil, width: tabs[0].width, presence: 1, phase: nil, isLast: entries.isEmpty, at: now)
                    .id(0)
                ForEach(Array(entries.enumerated()), id: \.element.id) { offset, entry in
                    column(
                        index: offset + 1, entry: entry, width: tabs[offset + 1].width, presence: stage.tabsMotion.presence(of: entry.id, at: now),
                        phase: stage.tabsMotion.phase(of: entry.id, at: now), isLast: offset == entries.count - 1, at: now
                    )
                    .id(offset + 1)
                }
            }
        }
    }

    private var rowHeight: CGFloat {
        bandHeight + (bandHeight > 0 ? WorkerLogTabMetrics.bandGap : 0) + PillTabMetrics.height
    }

    /// How far above the band the familiars on the pills can draw (`WorkerLogSprite.headroom`): the strip opens its top by this much. The band is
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

    /// The pills' widths, All first: each label's own, or what stands on it if that is wider.
    private func layout(entries: [WorkerLogSpriteStage.Entry]) -> [WorkerLogTabLayout.Tab] {
        let titles = ["All"] + entries.map(\.worker.name)
        let widths = titles.map { Double(($0 as NSString).size(withAttributes: [.font: AppFonts.pillTab]).width) }
        let minimums = [Double(WorkerLogTabMetrics.markerWidth)] + entries.map { entry in
            guard let familiar = entry.familiar,
                  let metrics = WorkerLogFamiliarMetrics(classID: familiar.classID, size: .tab, displayScale: displayScale) else {
                return 0
            }
            return Double(metrics.width)
        }
        return WorkerLogTabLayout.tabs(
            labelWidths: widths, minimumWidths: minimums, labelPadding: Double(WorkerLogTabMetrics.labelPadding), gap: Double(PillTabMetrics.spacing)
        )
    }

    /// One pill with its band. A pill joining or leaving takes `presence` of its place (and its gap) in the row and fades with it, so the pills
    /// after it slide over as it opens or closes.
    private func column(index: Int, entry: WorkerLogSpriteStage.Entry?, width: CGFloat, presence: Double, phase: WorkerLogTabsMotion.Phase?, isLast: Bool, at now: TimeInterval) -> some View {
        let id = entry?.id
        let title = entry?.worker.name ?? "All"
        let selected = !(entry?.isLeaving ?? false) && id == selectedID
        let gap = isLast ? 0 : PillTabMetrics.spacing
        return VStack(spacing: WorkerLogTabMetrics.bandGap) {
            if bandHeight > 0 {
                slot(entry: entry, width: width, phase: phase, at: now)
            }
            PillTab(
                title: title,
                icon: nil,
                look: .tab(selected: selected, areaFocused: areaFocused),
                selected: selected,
                help: "Show \(title)",
                accessibilityLabel: title,
                width: width
            )
            .onTapGesture {
                if !(entry?.isLeaving ?? false) {
                    onSelect(id)
                }
            }
            .contextMenu {
                // Not on All and not on a pill that is leaving.
                if let target = WorkerLogSessionAction.contextMenuTarget(pillID: id, isLeaving: entry?.isLeaving ?? false) {
                    Button("Edit Session…") {
                        onEditSession(target)
                    }
                }
            }
        }
        .frame(width: width)
        .opacity(presence)
        .frame(width: width, alignment: .leading)
        .frame(width: (width + gap) * CGFloat(presence), alignment: .leading)
    }

    /// The band over a pill: the familiar standing on it while the All tab is selected (and it is not on its way), or the master's marker
    /// over All. It reports where it stands, so a familiar that slides to or from the tag knows where its pill is. A joined familiar waits
    /// for its pill to land, then plays its entrance.
    private func slot(entry: WorkerLogSpriteStage.Entry?, width: CGFloat, phase: WorkerLogTabsMotion.Phase?, at now: TimeInterval) -> some View {
        ZStack(alignment: .bottom) {
            if let entry {
                if let familiar = entry.familiar {
                    // A click on the resting box selects the worker's tab, as a click on its pill does; the art's headroom above it is the feed's.
                    let selectable = WorkerLogSprite.takesClick(place: stage.place(of: entry.id, at: now), isLeaving: entry.isLeaving)
                    let select: (() -> Void)? = selectable ? { onSelect(entry.id) } : nil
                    switch stage.pillFamiliar(of: entry, phase: phase, at: now) {
                    case .hidden: EmptyView()
                    case .standing: WorkerLogFamiliarView(familiar: familiar, size: .tab, displayScale: displayScale, onSelect: select)
                    case .entering(let elapsed): WorkerLogFamiliarView(familiar: familiar, size: .tab, displayScale: displayScale, entrance: elapsed, onSelect: select)
                    }
                }
            } else if WorkerLogSpriteMotion.showsAllMarker(selectedID: selectedID) {
                WorkerLogAllMarker(count: workers.count, portrait: masterPortrait)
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

/// The master's count of workers in a chip over the small portrait of its familiar, above the All pill on the All tab: the count is the total.
struct WorkerLogAllMarker: View {
    let count: Int
    let portrait: SessionPortrait?

    var body: some View {
        VStack(spacing: WorkerLogTabMetrics.chipGap) {
            Text("\(count)")
                .font(Font(AppFonts.monoSmall))
                .foregroundStyle(AppPalette.text.swiftUI)
                .frame(minWidth: WorkerLogTabMetrics.markerWidth, minHeight: WorkerLogTabMetrics.chipHeight)
                .background(RoundedRectangle(cornerRadius: WorkerLogTabMetrics.chipRadius).fill(AppPalette.panel.swiftUI))
                .overlay(
                    RoundedRectangle(cornerRadius: WorkerLogTabMetrics.chipRadius)
                        .stroke(AppPalette.line.swiftUI, lineWidth: WorkerLogTabMetrics.chipStroke)
                )
            if let portrait {
                SessionPortraitDisc(portrait: portrait, diameter: WorkerLogTabMetrics.portraitDiameter)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(count) workers")
    }
}
