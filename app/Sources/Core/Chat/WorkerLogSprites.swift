import CoreGraphics
import Foundation

/// The size a worker's familiar draws at in the Worker Log. A familiar's small art comes in sizes (`company/1.5x`, `1.25x`, `1x`), ordered
/// largest first. On the All tab each familiar stands on its pill at the smallest, and beside the worker tag it stands at the largest.
public enum WorkerLogSpriteSize: Equatable, Sendable {
    case tab
    case focus
    /// One of the designed sizes by its place in the order, largest (0) first: a familiar on its way between its pill and the tag steps
    /// through them.
    case step(Int)

    /// The index into `sizeCount` art sizes, ordered largest first; nil when there are none.
    public func artIndex(sizeCount: Int) -> Int? {
        guard sizeCount > 0 else {
            return nil
        }
        switch self {
        case .focus: return 0
        case .tab: return sizeCount - 1
        case .step(let index): return min(max(index, 0), sizeCount - 1)
        }
    }
}

/// How the Worker Log's pill tabs lie on the row: each pill is as wide as its label and never narrower than the familiar standing on it,
/// so neighbours never overlap.
public enum WorkerLogTabLayout {
    public struct Tab: Equatable, Sendable {
        /// The pill's left edge in the row, and its width.
        public let x: Double
        public let width: Double

        public var centre: Double { x + width / 2 }
    }

    /// The pills in order, `gap` apart. `labelWidths` are the labels' text widths and `minimumWidths` what each pill must hold (a familiar's
    /// resting width, or the master's marker over the All pill); a pill is its label plus `labelPadding` on each side, or the minimum if that is wider.
    public static func tabs(labelWidths: [Double], minimumWidths: [Double], labelPadding: Double, gap: Double) -> [Tab] {
        var x = 0.0
        return labelWidths.enumerated().map { index, label in
            let minimum = minimumWidths.indices.contains(index) ? minimumWidths[index] : 0
            let width = max(label + 2 * labelPadding, minimum).rounded(.up)
            defer { x += width + gap }
            return Tab(x: x, width: width)
        }
    }

    /// The row's width: the right edge of its last pill.
    public static func contentWidth(of tabs: [Tab]) -> Double {
        tabs.last.map { $0.x + $0.width } ?? 0
    }
}

/// What the Worker Log does with each worker's familiar.
public enum WorkerLogSprite {
    /// The points one art pixel draws at: one backing pixel, so the art's own pixels stay whole and crisp (0.5 on a 2x display, where the
    /// small sizes are authored).
    public static func pixelPoints(displayScale: Double) -> Double {
        1 / max(displayScale, 1)
    }

    /// A done worker's familiar is dimmed. Every other status draws it whole.
    public static func isDimmed(_ status: TrackerStatusKind) -> Bool {
        status == .done
    }

    /// The height of the band above the pill row: it holds the tallest figure at the focus size, rounded up to a multiple of `step`, and
    /// the worker tag when there is one, so the row keeps its height between the All tab and a worker's tab. Without art the band is
    /// only as tall as the tag, and nothing when neither shows.
    public static func bandHeight(focusFigureHeight: Double?, tagHeight: Double?, step: Double) -> Double {
        let figure = focusFigureHeight.map { (($0 / step).rounded(.up)) * step } ?? 0
        return max(figure, tagHeight ?? 0)
    }
}

/// Where a worker's familiar stands: on its pill, beside the worker tag, on its way between the two, or nowhere.
public enum WorkerLogSpritePlace: Equatable, Sendable {
    case tab
    case focus
    case moving
    case hidden
}

/// Where each familiar stands as the selection changes, and the slide of the one that moves between its pill and the worker tag.
public struct WorkerLogSpriteMotion: Equatable, Sendable {
    public enum Direction: Equatable, Sendable {
        /// From the pill to the place beside the tag.
        case toFocus
        /// From the place beside the tag back to the pill.
        case toTab
    }

    /// One familiar's slide. It eases out over `MotionStep.standard`.
    public struct Slide: Equatable, Sendable {
        public let workerID: String
        public let direction: Direction
        public let start: TimeInterval

        public static let step = MotionStep.standard

        public func isOver(at now: TimeInterval) -> Bool {
            now >= start + Self.step.seconds
        }

        /// How far along the slide is at `now`, eased: 0 at the start, 1 at the end and after.
        public func progress(at now: TimeInterval) -> Double {
            MotionEasing.eased((now - start) / Self.step.seconds)
        }

        /// The designed size a familiar draws at `now`, as an index into `sizeCount` sizes ordered largest first. It steps through every size
        /// in equal shares of the slide's progress, from the pill's size to the tag's (or back), so no size pops in.
        public func artIndex(sizeCount: Int, at now: TimeInterval) -> Int {
            guard sizeCount > 1 else {
                return 0
            }
            let share = min(sizeCount - 1, Int(progress(at: now) * Double(sizeCount)))
            return direction == .toFocus ? sizeCount - 1 - share : share
        }

        /// Where a familiar is at `now` between `tab` (its pill's place) and `focus` (beside the tag), snapped to the device grid so its
        /// pixels stay crisp.
        public func position(tab: CGPoint, focus: CGPoint, at now: TimeInterval, displayScale: CGFloat) -> CGPoint {
            let from = direction == .toFocus ? tab : focus
            let to = direction == .toFocus ? focus : tab
            let progress = CGFloat(self.progress(at: now))
            func snap(_ value: CGFloat) -> CGFloat { (value * displayScale).rounded() / displayScale }
            return CGPoint(x: snap(from.x + (to.x - from.x) * progress), y: snap(from.y + (to.y - from.y) * progress))
        }
    }

    /// The selected worker tab seen last, or nil for All.
    public private(set) var selectedID: String?
    public private(set) var slide: Slide?
    /// The attached master seen last.
    public private(set) var master: String?
    private var focused: String?
    private var seen = false

    public init() {}

    /// Takes the attached master, the selected tab and the master's workers. The first one seen is the baseline, so opening the log slides
    /// nothing, and neither does a change of master (it restores that master's saved tab). Otherwise a slide plays only when the worker
    /// whose tag shows changes: the familiar that gains the place beside the tag slides from its pill, and the one that leaves it for All
    /// slides back to its pill (when it is still there). A change from one worker to another slides the new one in, and the old one is simply
    /// gone from its pill. A selection that falls back to All because its worker went away, or a tab that gives way to a lone worker, moves
    /// no familiar. `animated` is false under Reduce Motion.
    public mutating func observe(master nextMaster: String?, selectedID next: String?, workerIDs: [String], animated: Bool, at now: TimeInterval) {
        let nextFocused = Self.focusedID(selectedID: next, workerIDs: workerIDs)
        defer {
            master = nextMaster
            selectedID = next
            focused = nextFocused
            seen = true
        }
        guard seen, nextMaster == master else {
            slide = nil
            return
        }
        guard nextFocused != focused else {
            return
        }
        guard animated else {
            slide = nil
            return
        }
        if let nextFocused {
            slide = Slide(workerID: nextFocused, direction: .toFocus, start: now)
        } else if let previous = focused, workerIDs.contains(previous) {
            slide = Slide(workerID: previous, direction: .toTab, start: now)
        } else {
            slide = nil
        }
    }

    /// The slide still under way at `now`, if any.
    public func activeSlide(at now: TimeInterval) -> Slide? {
        slide.flatMap { $0.isOver(at: now) ? nil : $0 }
    }

    /// The worker whose tag shows: the selected tab's, or a master's only worker. Nil on the All tab with two or more workers.
    public static func focusedID(selectedID: String?, workerIDs: [String]) -> String? {
        selectedID ?? (workerIDs.count == 1 ? workerIDs.first : nil)
    }

    /// Where `workerID`'s familiar stands at `now`. With two or more workers the pills show familiars on the All tab only; the tab's worker
    /// stands beside the tag, and the others are gone. A lone worker stands beside its tag, with no tabs.
    public func place(of workerID: String, workerIDs: [String], at now: TimeInterval) -> WorkerLogSpritePlace {
        if let slide = activeSlide(at: now), slide.workerID == workerID {
            return .moving
        }
        guard let focused = Self.focusedID(selectedID: selectedID, workerIDs: workerIDs) else {
            return .tab
        }
        // A familiar returning to All is on its way; the others stand on their pills the moment the tab is All.
        return focused == workerID ? .focus : .hidden
    }
}

/// What a pill's band draws for a worker's familiar.
public enum WorkerLogPillFamiliar: Equatable, Sendable {
    case hidden
    case standing
    /// Playing its entrance, `elapsed` seconds in.
    case entering(elapsed: TimeInterval)
}

extension WorkerLogSpriteMotion {
    /// What `id`'s pill shows for its familiar at `now`. Pills show familiars on the All tab only: on a worker's tab none does, a worker
    /// whose pill is fading out included, and a familiar on its way to or from the tag (or standing beside it) is not on its pill. A joined
    /// familiar waits for its pill to land (`phase`), then plays its entrance.
    public func pillFamiliar(
        of id: String, isLeaving: Bool, phase: WorkerLogTabsMotion.Phase?, workerIDs: [String], at now: TimeInterval
    ) -> WorkerLogPillFamiliar {
        guard selectedID == nil else {
            return .hidden
        }
        if isLeaving {
            return .standing
        }
        guard place(of: id, workerIDs: workerIDs, at: now) == .tab else {
            return .hidden
        }
        switch phase {
        case .waiting: return .hidden
        case .entering(let elapsed): return .entering(elapsed: elapsed)
        case nil: return .standing
        }
    }

    /// Whether the master's count and portrait stand over the All pill: on the All tab, where the band's other corner is empty. On a worker's
    /// tab that corner holds the worker's familiar.
    public static func showsAllMarker(selectedID: String?) -> Bool {
        selectedID == nil
    }
}

/// How the Worker Log's pills come and go. A worker that joins the attached master's row fades its pill in while the row opens room for it (the
/// pills after it slide over), then its familiar's entrance plays on the landed pill, so the pedestal comes first. A worker that leaves fades its
/// pill and familiar out while the row closes the gap. Each runs over `MotionStep.standard`.
///
/// Nothing plays when the row is first seen, when the attached master changes (the baseline), when the row had no worker before, or under
/// Reduce Motion: the row is simply what it is. Pure: the App feeds each update's live workers and draws what this says.
public struct WorkerLogTabsMotion: Equatable, Sendable {
    /// Where a joined familiar's entrance stands: waiting for its pill to land (it is not drawn yet), or playing its entrance `elapsed` seconds in.
    public enum Phase: Equatable, Sendable {
        case waiting
        case entering(elapsed: TimeInterval)
    }

    /// A worker on its way out: it stood after `after` in the row (nil for first), and is drawn until its fade is over.
    public struct Departure: Equatable, Sendable {
        public let id: String
        public let after: String?

        public init(id: String, after: String?) {
            self.id = id
            self.after = after
        }
    }

    /// The pill's fade and the row's slide: one step.
    public static let step = MotionStep.standard

    private struct Join: Equatable, Sendable {
        let start: TimeInterval
        /// How long the familiar's entrance plays (nil when its art has none: it pops in on the landed pill).
        let entranceSeconds: TimeInterval?

        func isOver(at now: TimeInterval) -> Bool {
            now >= start + WorkerLogTabsMotion.step.seconds + (entranceSeconds ?? 0)
        }
    }

    private struct Leave: Equatable, Sendable {
        let start: TimeInterval
        /// How present the pill was when it left: a pill still fading in leaves from where it had got to.
        let from: Double
        let after: String?
        /// Where it stood in the row it left, to keep several leavers in order.
        let index: Int

        func isOver(at now: TimeInterval) -> Bool {
            now >= start + WorkerLogTabsMotion.step.seconds
        }
    }

    /// The attached master whose row was last observed, nil before any.
    public private(set) var master: String?
    private var live: [String] = []
    private var joins: [String: Join] = [:]
    private var leaves: [String: Leave] = [:]

    public init() {}

    /// Observes the attached master's live workers (in the tracker's order) at `now`. `entranceSeconds` gives how long each one's familiar
    /// entrance plays, for those whose art has one. `animated` is false under Reduce Motion, which keeps nothing in flight.
    public mutating func observe(master: String?, live: [String], entranceSeconds: [String: TimeInterval], at now: TimeInterval, animated: Bool) {
        guard let master, animated, master == self.master, !self.live.isEmpty else {
            self.master = master
            self.live = live
            joins = [:]
            leaves = [:]
            return
        }
        let before = self.live
        let current = Set(live)
        for id in live where !before.contains(id) {
            joins[id] = Join(start: now, entranceSeconds: entranceSeconds[id])
            leaves[id] = nil
        }
        for (index, id) in before.enumerated() where !current.contains(id) {
            let from = presence(of: id, at: now)
            joins[id] = nil
            leaves[id] = Leave(start: now, from: from, after: index > 0 ? before[index - 1] : nil, index: index)
        }
        self.live = live
        joins = joins.filter { !$0.value.isOver(at: now) }
        leaves = leaves.filter { !$0.value.isOver(at: now) }
    }

    /// How much of its pill's place `id` takes at `now`, from 0 to 1: a joined pill opens its room (and fades in) as this rises, a leaving one
    /// closes it (and fades out) as this falls. 1 for a worker standing in the row.
    public func presence(of id: String, at now: TimeInterval) -> Double {
        if let join = joins[id] {
            return MotionEasing.eased((now - join.start) / Self.step.seconds)
        }
        if let leave = leaves[id] {
            return leave.from * (1 - MotionEasing.eased((now - leave.start) / Self.step.seconds))
        }
        return 1
    }

    /// Where a joined familiar's entrance stands at `now`: waiting for its pill to land, or playing with the seconds in. Nil when it did not
    /// join, or its entrance is over (or it has none) and it stands on its pose.
    public func phase(of id: String, at now: TimeInterval) -> Phase? {
        guard let join = joins[id], !join.isOver(at: now) else {
            return nil
        }
        let elapsed = now - join.start - Self.step.seconds
        return elapsed < 0 ? .waiting : .entering(elapsed: elapsed)
    }

    /// The workers still fading out at `now`, the newest to leave first (workers that left together in their row order).
    public func departures(at now: TimeInterval) -> [Departure] {
        leaves.filter { !$0.value.isOver(at: now) }
            .sorted { ($1.value.start, $0.value.index) < ($0.value.start, $1.value.index) }
            .map { Departure(id: $0.key, after: $0.value.after) }
    }

    /// The row's ids at `now`: the live workers, with each one on its way out back where it stood. A leaver stood after a worker that was
    /// still in the row when it left, so it is the newest to leave that goes in first: a worker that left earlier may have stood after it.
    public func row(at now: TimeInterval) -> [String] {
        var ids = live
        for departure in departures(at: now) {
            if let after = departure.after, let index = ids.firstIndex(of: after) {
                ids.insert(departure.id, at: index + 1)
            } else if departure.after == nil {
                ids.insert(departure.id, at: 0)
            } else {
                ids.append(departure.id)
            }
        }
        return ids
    }

    /// Whether a pill or an entrance is still in motion at `now`.
    public func isActive(at now: TimeInterval) -> Bool {
        endTime.map { now < $0 } ?? false
    }

    /// When the last motion in flight ends, nil with none.
    public var endTime: TimeInterval? {
        let ends = joins.values.map { $0.start + Self.step.seconds + ($0.entranceSeconds ?? 0) } + leaves.values.map { $0.start + Self.step.seconds }
        return ends.max()
    }
}
