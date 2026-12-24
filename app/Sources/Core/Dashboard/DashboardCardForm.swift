import Foundation

/// The form a Battle Report group card takes (decided 2026-12-21; the two forms are the user's v2 designs, 2026-12-23).
/// Both draw the master as its block with its message in a bubble beside it (`DashboardMasterBlock`), and the group's pull requests and artifacts in a column at the right
/// (`DashboardSideColumn`). Under the master, **expanded** draws each worker's row with its log lines; **collapsed** draws the workers as compact items, as many to
/// a row as fit (`DashboardCollapsedItems`).
///
/// The summary bar's switch sets the whole list; `DashboardCardForms` holds that form and the cards the user switched by themselves. The detail pane is not affected.
public enum DashboardCardForm: String, CaseIterable, Sendable {
    case expanded
    case collapsed

    public var isCollapsed: Bool { self == .collapsed }

    /// The other form: what a click on the switch changes the list to.
    public var toggled: DashboardCardForm { isCollapsed ? .expanded : .collapsed }

    /// The switch's tooltip: what a click does, not what the list is now.
    public var switchTitle: String { isCollapsed ? "Expand cards" : "Collapse cards" }

    /// The switch's icon, an `AppIcon` file name (the App draws it; Core only names it, as `DashboardCardContent.iconName` does). The drawing is the same in both forms; the button
    /// draws its filled version while the cards are collapsed.
    public static let iconName = "view-card-collapse"
}

/// The form of every card in the list: the list-wide one, and the cards switched to the other form by themselves (decided 2026-12-23), by master's session ID. A card keeps its
/// own choice until the list-wide switch is pressed, which sets every card. There are two forms and only that switch changes the list-wide one, so a card's own choice is
/// always the other form: a card switched back is a card with no choice. The choices last for the app's run; the list-wide form is kept across launches
/// (`DashboardCardFormPreference`).
public struct DashboardCardForms: Equatable, Sendable {
    public private(set) var listWide: DashboardCardForm
    private var switched: Set<String> = []

    public init(listWide: DashboardCardForm = .expanded) {
        self.listWide = listWide
    }

    /// The form the card of the master `masterID` takes: its own choice, else the list-wide form.
    public func form(of masterID: String) -> DashboardCardForm {
        switched.contains(masterID) ? listWide.toggled : listWide
    }

    /// The list-wide switch: every card takes the other list-wide form, and no card has a choice of its own any more.
    public mutating func toggleAll() {
        listWide = listWide.toggled
        switched = []
    }

    /// Switches one card.
    public mutating func toggle(_ masterID: String) {
        switched.formSymmetricDifference([masterID])
    }

    /// Drops the choices of masters that are gone.
    public mutating func keep(_ masterIDs: Set<String>) {
        switched.formIntersection(masterIDs)
    }
}

/// Which form the list's cards take, kept across launches. The choice is app-wide, like the Worker Log's Full transcript (`WorkerLogTranscriptPreference`). Expanded until the user
/// collapses the cards.
public enum DashboardCardFormPreference {
    public static let collapsedKey = "Questmaster.DashboardCardsCollapsed"

    public static func load(in defaults: UserDefaults = .standard) -> DashboardCardForm {
        defaults.bool(forKey: collapsedKey) ? .collapsed : .expanded
    }

    public static func save(_ form: DashboardCardForm, in defaults: UserDefaults = .standard) {
        defaults.set(form.isCollapsed, forKey: collapsedKey)
    }
}

/// A card's master, in either form (the v2 design, measured on its SVG): a block at the card's left, a portrait with the turn's time under it and, after `portraitToText`, a
/// text column of the title, the health bar, the model pill, and the project and age pills. Its message is a bubble `bubbleGap` to the block's right, as wide as its text up to the rest of the card, or under the block in a list too narrow to keep `bubbleMinWidth` beside it
/// (decided 2026-12-23).
public enum DashboardMasterBlock {
    public static let portrait = DashboardPageGeometry.masterPortrait
    public static let portraitToText = DashboardPageGeometry.portraitToText
    /// The text column, the health bar's width: 10 more than the design draws (the user, 2026-12-23).
    public static let textWidth = 200.0
    public static let blockWidth = portrait + portraitToText + textWidth
    public static let bubbleGap = 10.0
    /// About forty characters of the message at 12pt.
    public static let bubbleMinWidth = 300.0

    /// Whether the bubble stands beside the block in a list `listWidth` wide: the card less its padding on both sides, the block and the gap leave it its floor.
    public static func bubbleBesideBlock(listWidth: Double) -> Bool {
        listWidth - 2 * DashboardPageGeometry.rowPadding - blockWidth - bubbleGap >= bubbleMinWidth
    }
}

/// The workers of a collapsed card (the v2 design, measured on its SVG): each a frame of `padding` round a portrait and, after `portraitToText`, a
/// text column of three lines: the title (cut where the turn's time begins) and the time at the column's end, the health bar and `model • effort`. The frames of a card share the
/// room its columns have (`frameWidth`; decided 2026-12-24, the user: fixed at the design's 210 they left a gap before the pull requests), whatever they say: a long title or model is cut. The frames stand
/// `inset` in from the card's left edge, spaced as the expanded workers are: `gap` apart across, rows on each other (decided 2026-12-23, the user: they sat too close, "match the non collapsed workers"; the design pitched them a frame apart, 210 across and 50 down).
public enum DashboardCollapsedItems {
    /// The portrait's diameter, the frame's padding round it, and the gap from the portrait to the text column.
    public static let portrait = 40.0
    public static let padding = 5.0
    public static let portraitToText = 5.0
    /// From the card's edge to the first frame, so the workers' portraits stand where the expanded ones do, under the master's title: the frame's padding is
    /// smaller than an expanded row's, so it starts that much further in.
    public static let inset = DashboardPageGeometry.workerIndent + DashboardPageGeometry.rowPadding - padding
    /// What a frame holds besides its text column.
    public static let fixedWidth = 2 * padding + portrait + portraitToText
    /// The narrowest a frame gets before the frames drop a column: its text column keeps 140, so three
    /// stand beside the right column on the default page (a list of 1002).
    public static let minFrameWidth = fixedWidth + 140
    /// Between two frames side by side, and between two rows of them: the expanded workers' (`DashboardExpandedWorkers`), so both forms space workers alike.
    public static let gap = DashboardPageGeometry.groupColumnGap
    public static let rowGap = 0.0
    /// Each side of the dot between the model and the effort (the design's).
    public static let dotGap = 5.0
    /// The least room between a cut title and the turn's time.
    public static let titleToTime = 10.0

    /// How many frames stand in a row of a list `listWidth` wide: as many as fit, and at least one, so a list narrower than a frame still draws it; the rest
    /// wrap to the next row (decided 2026-12-23, the user). With the right column beside them (`besideColumn`) they have the room left of it, less the gap
    /// before it; with none they have the card less the inset at its right, so more stand in a row. Cards alike in that stand their frames in the same columns.
    public static func columns(listWidth: Double, besideColumn: Bool) -> Int {
        max(1, Int(((room(listWidth: listWidth, besideColumn: besideColumn) + gap) / (minFrameWidth + gap)).rounded(.down)))
    }

    /// Each frame's width, whole points, the columns sharing the room, never under `minFrameWidth`. It does not follow the card's worker count, so a card with fewer workers than columns
    /// keeps the others' columns.
    public static func frameWidth(listWidth: Double, besideColumn: Bool) -> Double {
        let columns = Double(columns(listWidth: listWidth, besideColumn: besideColumn))
        return max(minFrameWidth, ((room(listWidth: listWidth, besideColumn: besideColumn) - gap * (columns - 1)) / columns).rounded(.down))
    }

    private static func room(listWidth: Double, besideColumn: Bool) -> Double {
        DashboardSideColumn.workersRoom(listWidth: listWidth, besideColumn: besideColumn, indent: inset)
    }

    /// The frames' rows as indexes into the workers, filled row by row.
    public static func rows(count: Int, columns: Int) -> [[Int]] {
        let width = max(1, columns)
        return stride(from: 0, to: max(0, count), by: width).map { start in Array(start..<min(start + width, count)) }
    }
}

/// An expanded card's workers' rows: side by side in as many columns as fit a row of `minRowWidth`, `gap` apart, filled row by row like the collapsed items
/// (decided 2026-12-23, the user: "two workers next to each other with the same principle"), and in no more columns than the card has workers. Their room is the card's less `DashboardPageGeometry.workerIndent`
/// at the left and, beside the right column, the gap before it; with none, `workerInset` at the right.
public enum DashboardExpandedWorkers {
    /// The narrowest a row gets before the rows drop a column (325 until the workers moved in under the master's title, 2026-12-24: two still stand beside
    /// the column on the default page, a list of 1002).
    public static let minRowWidth = 305.0
    /// The most rows side by side, however wide the card: beside the right column (decided 2026-12-23, the user), and on a card without it (decided 2026-12-24, the user).
    public static let maxColumnsBesideColumn = 2
    public static let maxColumnsAlone = 3
    /// Between two rows side by side.
    public static let gap = DashboardPageGeometry.groupColumnGap

    public static func room(listWidth: Double, besideColumn: Bool) -> Double {
        DashboardSideColumn.workersRoom(listWidth: listWidth, besideColumn: besideColumn, indent: DashboardPageGeometry.workerIndent)
    }

    /// How many rows stand side by side: as many as fit, at least one, up to the most for the card, and never more than the card's
    /// `count` workers, so a lone worker takes the whole room and two share it.
    public static func columns(listWidth: Double, besideColumn: Bool, count: Int) -> Int {
        let fitting = Int(((room(listWidth: listWidth, besideColumn: besideColumn) + gap) / (minRowWidth + gap)).rounded(.down))
        return min(besideColumn ? maxColumnsBesideColumn : maxColumnsAlone, max(1, fitting), max(1, count))
    }

    /// Each row's width, whole points, the columns sharing the room.
    public static func rowWidth(listWidth: Double, besideColumn: Bool, count: Int) -> Double {
        let columns = Double(columns(listWidth: listWidth, besideColumn: besideColumn, count: count))
        return ((room(listWidth: listWidth, besideColumn: besideColumn) - gap * (columns - 1)) / columns).rounded(.down)
    }
}

/// The group's right column, one place for both forms of every card: `share` of the card inside its padding, whole points, never under `floor`, ending at the
/// card's padding at the right (decided 2026-12-23, the user: the pull requests take 30%, the workers the rest). The workers' frames wrap within the room left of
/// it (`DashboardCollapsedItems.columns`), and the expanded workers' rows stop `DashboardPageGeometry.groupColumnGap` before it.
public enum DashboardSideColumn {
    /// The column's part of the card inside its padding.
    public static let share = 0.3
    /// The least the column keeps beside the workers.
    public static let floor = 300.0

    public static func width(listWidth: Double) -> Double {
        max(floor, (share * (listWidth - 2 * DashboardPageGeometry.rowPadding)).rounded(.down))
    }

    /// The column's left edge from the card's.
    public static func x(listWidth: Double) -> Double {
        listWidth - DashboardPageGeometry.rowPadding - width(listWidth: listWidth)
    }

    /// The room a card's workers have from `indent` in: to `groupColumnGap` before the column, or with no column to `workerInset` before the card's edge.
    static func workersRoom(listWidth: Double, besideColumn: Bool, indent: Double) -> Double {
        let end = besideColumn ? x(listWidth: listWidth) - DashboardPageGeometry.groupColumnGap : listWidth - DashboardPageGeometry.workerInset
        return end - indent
    }
}
