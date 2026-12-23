// CGFloat comes from CoreGraphics on Apple platforms. Without this import, a release build with the Command Line Tools'
// macOS 26.5 SDK crashes deserializing this file's CGFloat functions into the app (#876 dropped it for Linux).
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// The size a worker's familiar draws at in the Worker Log. A familiar's small art comes in sizes (`company/1.5x`, `1.25x`, `1x`), ordered
/// largest first. On the All tab each familiar stands on its tab at the smallest, and beside the worker tag it stands at the largest.
public enum WorkerLogSpriteSize: Equatable, Sendable {
    case tab
    case focus
    /// One of the designed sizes by its place in the order, largest (0) first: a familiar on its way between its tab and the tag steps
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

/// How the Worker Log's text tabs lie on the row: each tab is as wide as its label and never narrower than the familiar standing on it,
/// so neighbours never overlap.
public enum WorkerLogTabLayout {
    public struct Tab: Equatable, Sendable {
        /// The tab's left edge in the row, and its width.
        public let x: Double
        public let width: Double

        public var centre: Double { x + width / 2 }
    }

    /// The tabs in order, `gap` apart (the separator's span: what lies between two labels). `labelWidths` are the labels' text widths and
    /// `minimumWidths` what each tab must hold (a familiar's resting width, or the agent stack over the All tab); a tab is its label, or the
    /// minimum if that is wider.
    public static func tabs(labelWidths: [Double], minimumWidths: [Double], gap: Double) -> [Tab] {
        var x = 0.0
        return labelWidths.enumerated().map { index, label in
            let minimum = minimumWidths.indices.contains(index) ? minimumWidths[index] : 0
            let width = max(label, minimum).rounded(.up)
            defer { x += width + gap }
            return Tab(x: x, width: width)
        }
    }

    /// The row's width: the right edge of its last tab.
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

    /// How far above the band's top the art can draw: `reach`, the height above the band's bottom edge of the highest thing the familiar
    /// can draw (`TrackerAvatarAnimation.highestDrawnRow`), less the band's own height. Zero when the art stays inside the band.
    public static func headroom(reach: Double, band: Double) -> Double {
        max(reach - band, 0)
    }

    /// Whether a click on a familiar's resting box selects its worker's tab. Only a familiar standing on its tab does: not one beside the tag,
    /// on its way there, or hidden, and not one whose tab is fading out. The click area is the resting box alone, never the art's headroom
    /// above it, where a click belongs to the feed (the view puts the target on the box).
    public static func takesClick(place: WorkerLogSpritePlace, isLeaving: Bool) -> Bool {
        place == .tab && !isLeaving
    }

    /// The height of the band above the tab row: exactly as tall as the highest thing in it, so the feed's last line stands `feedGap` above
    /// that thing's top and nothing more. On a worker's tab (and for a lone worker) that is the plate's disc or the familiar beside it,
    /// whichever is higher. On the All tab it is the highest resting familiar at the tab size, or the master's marker over the All tab
    /// when that is higher; a figure's bubble and idle effects draw past their box and do not count. With no art the All tab has no band.
    public static func bandHeight(showsTag: Bool, tagHeight: Double, focusFigureHeight: Double?, tabFigureHeight: Double?, markerHeight: Double) -> Double {
        if showsTag {
            return max(tagHeight, focusFigureHeight ?? 0)
        }
        guard let tabFigureHeight else {
            return 0
        }
        return max(tabFigureHeight, markerHeight)
    }
}

extension TrackerAvatarAnimation {
    /// The highest row anything of this familiar's can draw on, counted from the top of its still frame's canvas: negative above it. Every
    /// pose, the idle's breathing and its fidgets draw on that canvas (row 0 is its top); the idle's effects stand on a canvas `characterAt.y`
    /// rows higher, the entrance's effects and parts start at their own rows (which can be above the canvas), and the calling-out bubble's top
    /// is its anchor less its own height (`bubbleHeight`, the shared art's). So this bounds every frame the familiar can show, from the
    /// metadata, with no art to read.
    public func highestDrawnRow(bubbleHeight: Int?) -> Int {
        var rows = [0]
        if let idle {
            rows.append(-idle.characterAt.y)
        }
        if let entrance {
            rows.append(entrance.origin.y)
            for part in entrance.parts {
                rows += part.steps.compactMap { $0 }.map { $0.dy + ($0.window?.y0 ?? 0) }
            }
        }
        if let bubbleHeight, let anchor = animation(for: .callingOut)?.bubble {
            rows.append(anchor.y - bubbleHeight)
        }
        return rows.min() ?? 0
    }
}

/// Where a worker's familiar stands: on its tab, beside the worker tag, on its way between the two, or nowhere.
public enum WorkerLogSpritePlace: Equatable, Sendable {
    case tab
    case focus
    case moving
    case hidden
}

/// Where each familiar stands as the selection changes, and the slide of the one that moves between its tab and the worker tag.
public struct WorkerLogSpriteMotion: Equatable, Sendable {
    /// One familiar's slide from its tab to the place beside the tag, when the Worker Log goes from the All tab to a worker's tab. It eases out
    /// over `MotionStep.fast`, quick because the feed switches to the worker's lines at once. Nothing slides the other way: a familiar back on All is simply on its tab.
    public struct Slide: Equatable, Sendable {
        public let workerID: String
        public let start: TimeInterval

        public static let step = MotionStep.fast

        public func isOver(at now: TimeInterval) -> Bool {
            now >= start + Self.step.seconds
        }

        /// How far along the slide is at `now`, eased: 0 at the start, 1 at the end and after.
        public func progress(at now: TimeInterval) -> Double {
            MotionEasing.eased((now - start) / Self.step.seconds)
        }

        /// The designed size a familiar draws at `now`, as an index into `sizeCount` sizes ordered largest first. It steps through every size
        /// in equal shares of the slide's progress, from the tab's size to the tag's, so no size pops in.
        public func artIndex(sizeCount: Int, at now: TimeInterval) -> Int {
            guard sizeCount > 1 else {
                return 0
            }
            let share = min(sizeCount - 1, Int(progress(at: now) * Double(sizeCount)))
            return sizeCount - 1 - share
        }

        /// Where a familiar is at `now` between `tab` (its tab's place) and `focus` (beside the tag), snapped to the device grid so its
        /// pixels stay crisp.
        public func position(tab: CGPoint, focus: CGPoint, at now: TimeInterval, displayScale: CGFloat) -> CGPoint {
            let progress = CGFloat(self.progress(at: now))
            return CGPoint(x: Self.snap(tab.x + (focus.x - tab.x) * progress, displayScale), y: Self.snap(tab.y + (focus.y - tab.y) * progress, displayScale))
        }

        /// The band's height at `now`: it grows from the All tab's (`allTab`) to the worker tab's (`focused`) with the slide's own progress, so
        /// the feed's bottom edge and the tag rise as the familiar does and nothing jumps when the slide ends. Snapped to the device grid.
        public func bandHeight(allTab: Double, focused: Double, at now: TimeInterval, displayScale: Double) -> Double {
            Double(Self.snap(CGFloat(allTab + (focused - allTab) * progress(at: now)), CGFloat(displayScale)))
        }

        private static func snap(_ value: CGFloat, _ displayScale: CGFloat) -> CGFloat {
            (value * displayScale).rounded() / displayScale
        }
    }

    /// The selected worker tab seen last, or nil for All.
    public private(set) var selectedID: String?
    public private(set) var slide: Slide?
    /// The attached master seen last.
    public private(set) var master: String?
    private var focused: String?
    private var workerIDs: [String] = []
    private var seen = false

    public init() {}

    /// Takes the attached master, the selected tab and the master's workers. The first one seen is the baseline, so opening the log slides
    /// nothing, and neither does a change of master (it restores that master's saved tab). Otherwise a slide plays only from the All tab to
    /// a worker: when nothing was focused and a worker's tag now shows, that worker's familiar slides from its tab to the tag, if it stood on
    /// one (a worker that has just joined, a master's first, never did). Every other change moves no familiar: a return to All puts it on its
    /// tab, a move from one worker's tab to another's puts the new one beside the tag, and a selection that falls back to All because its worker
    /// went away, or a tab that gives way to a lone worker, leaves things as they are. A change of focus ends a slide in flight. `animated` is
    /// false under Reduce Motion.
    public mutating func observe(master nextMaster: String?, selectedID next: String?, workerIDs: [String], animated: Bool, at now: TimeInterval) {
        let nextFocused = Self.focusedID(selectedID: next, workerIDs: workerIDs)
        let before = self.workerIDs
        defer {
            master = nextMaster
            selectedID = next
            focused = nextFocused
            self.workerIDs = workerIDs
            seen = true
        }
        guard seen, nextMaster == master else {
            slide = nil
            return
        }
        guard nextFocused != focused else {
            return
        }
        if animated, focused == nil, let nextFocused, before.contains(nextFocused) {
            slide = Slide(workerID: nextFocused, start: now)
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

    /// Where `workerID`'s familiar stands at `now`. With two or more workers the tabs show familiars on the All tab only; the tab's worker
    /// stands beside the tag, and the others are gone. A lone worker stands beside its tag, with no tabs. The answer is total: it follows from
    /// the state and the time alone, so on the All tab every familiar is on its tab whatever slide came before, and a slide only ever moves
    /// the focused worker's familiar, only while it is under way, and never decides the answer after it is over, however late a view asks.
    public func place(of workerID: String, workerIDs: [String], at now: TimeInterval) -> WorkerLogSpritePlace {
        guard let focused = Self.focusedID(selectedID: selectedID, workerIDs: workerIDs) else {
            return .tab
        }
        guard focused == workerID else {
            return .hidden
        }
        return activeSlide(at: now)?.workerID == workerID ? .moving : .focus
    }
}

/// What a tab's band, or the place beside the worker tag, draws for a worker's familiar.
public enum WorkerLogFamiliarDraw: Equatable, Sendable {
    case hidden
    case standing
    /// Playing its entrance, `elapsed` seconds in.
    case entering(elapsed: TimeInterval)
}

extension WorkerLogSpriteMotion {
    /// What `id`'s tab shows for its familiar at `now`. Tabs show familiars on the All tab only: on a worker's tab none does, a worker
    /// whose tab is fading out included, and a familiar on its way to the tag (or standing beside it) is not on its tab. On All the answer
    /// does not depend on `now` at all. A joined familiar waits for its tab to land (`phase`), then plays its entrance.
    public func tabFamiliar(
        of id: String, isLeaving: Bool, phase: WorkerLogTabsMotion.Phase?, workerIDs: [String], at now: TimeInterval
    ) -> WorkerLogFamiliarDraw {
        guard selectedID == nil else {
            return .hidden
        }
        if isLeaving {
            return .standing
        }
        guard place(of: id, workerIDs: workerIDs, at: now) == .tab else {
            return .hidden
        }
        return Self.draw(phase)
    }

    /// What the familiar beside the worker tag draws for `id` at `now`: nothing unless it stands there (on the All tab with two or more workers
    /// it is on its tab, and on another worker's tab it is gone, and while it slides the slide draws it). A lone worker's joins at once, so its
    /// entrance plays beside the tag from the moment its plate shows; a familiar whose tab is still landing (`phase` waiting) is not drawn yet.
    public func focusFamiliar(of id: String, phase: WorkerLogTabsMotion.Phase?, workerIDs: [String], at now: TimeInterval) -> WorkerLogFamiliarDraw {
        place(of: id, workerIDs: workerIDs, at: now) == .focus ? Self.draw(phase) : .hidden
    }

    private static func draw(_ phase: WorkerLogTabsMotion.Phase?) -> WorkerLogFamiliarDraw {
        switch phase {
        case .waiting: return .hidden
        case .entering(let elapsed): return .entering(elapsed: elapsed)
        case nil: return .standing
        }
    }

    /// Whether the master's count and portrait stand over the All tab: on the All tab, where the band's other corner is empty. On a worker's
    /// tab that corner holds the worker's familiar.
    public static func showsAllMarker(selectedID: String?) -> Bool {
        selectedID == nil
    }
}

/// How the Worker Log's tabs come and go. A worker that joins the attached master's row fades its tab in while the row opens room for it (the
/// tabs after it slide over), then its familiar's entrance plays on the landed tab, so the pedestal comes first. A worker that leaves fades its
/// tab and familiar out while the row closes the gap. Each runs over `MotionStep.standard`.
///
/// A worker that joins alone (the row it joins holds no one else) has no tab to land: its plate shows at once, so its entrance plays beside
/// the plate from the join. That entrance belongs to the join, not to a place: if a second worker joins mid-entrance, the first one's familiar
/// moves to its tab and plays out the rest of it there, and if the others leave, the survivor plays out the rest beside the plate. Nothing
/// replays what has played: only a join starts an entrance.
///
/// Nothing plays when the row is first seen, when the attached master changes (the baseline), when several workers appear in a row that had
/// none, or under Reduce Motion: the row is simply what it is. Pure: the App feeds each update's live workers and draws what this says.
public struct WorkerLogTabsMotion: Equatable, Sendable {
    /// Where a joined familiar's entrance stands: waiting for its tab to land (it is not drawn yet), or playing its entrance `elapsed` seconds in.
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

    /// The tab's fade and the row's slide: one step.
    public static let step = MotionStep.standard

    private struct Join: Equatable, Sendable {
        let start: TimeInterval
        /// Whether the tab fades in first, with the entrance starting at its landing. False for a worker that joined alone: no tab shows.
        let fadesTab: Bool
        /// How long the familiar's entrance plays (nil when its art has none: it pops in on the landed tab).
        let entranceSeconds: TimeInterval?

        /// When the entrance starts: at the tab's landing, or at the join.
        var entranceStart: TimeInterval {
            start + (fadesTab ? WorkerLogTabsMotion.step.seconds : 0)
        }

        var end: TimeInterval {
            entranceStart + (entranceSeconds ?? 0)
        }

        func isOver(at now: TimeInterval) -> Bool {
            now >= end
        }
    }

    private struct Leave: Equatable, Sendable {
        let start: TimeInterval
        /// How present the tab was when it left: a tab still fading in leaves from where it had got to.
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
        guard let master, animated, master == self.master, !(self.live.isEmpty && live.count > 1) else {
            self.master = master
            self.live = live
            joins = [:]
            leaves = [:]
            return
        }
        let before = self.live
        let current = Set(live)
        for id in live where !before.contains(id) {
            joins[id] = Join(start: now, fadesTab: live.count > 1, entranceSeconds: entranceSeconds[id])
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

    /// How much of its tab's place `id` takes at `now`, from 0 to 1: a joined tab opens its room (and fades in) as this rises, a leaving one
    /// closes it (and fades out) as this falls. 1 for a worker standing in the row, and for one that joined alone, which has no tab to fade.
    public func presence(of id: String, at now: TimeInterval) -> Double {
        if let join = joins[id], join.fadesTab {
            return MotionEasing.eased((now - join.start) / Self.step.seconds)
        }
        if let leave = leaves[id] {
            return leave.from * (1 - MotionEasing.eased((now - leave.start) / Self.step.seconds))
        }
        return 1
    }

    /// Where a joined familiar's entrance stands at `now`: waiting for its tab to land, or playing with the seconds in. Nil when it did not
    /// join, or its entrance is over (or it has none) and it stands on its pose.
    public func phase(of id: String, at now: TimeInterval) -> Phase? {
        guard let join = joins[id], !join.isOver(at: now) else {
            return nil
        }
        let elapsed = now - join.entranceStart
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

    /// Whether a tab or an entrance is still in motion at `now`.
    public func isActive(at now: TimeInterval) -> Bool {
        endTime.map { now < $0 } ?? false
    }

    /// When the last motion in flight ends, nil with none.
    public var endTime: TimeInterval? {
        let ends = joins.values.map(\.end) + leaves.values.map { $0.start + Self.step.seconds }
        return ends.max()
    }
}
