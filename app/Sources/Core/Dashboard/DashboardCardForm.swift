import Foundation

/// The form a Battle Report group card takes (decided 2026-12-21; the two forms are the user's v2 designs, 2026-12-23).
/// Both draw the master as its block with its message in a bubble beside it (`DashboardMasterBlock`), and the group's pull requests and artifacts in a column at the right
/// (`DashboardSideColumn`). Under the master, **expanded** draws each worker's row with its log lines; **collapsed** draws the workers as compact items in up to three
/// columns (`DashboardCollapsedItems`).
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

/// A card's master, in either form (the v2 design, measured on its SVG): a block at the card's left, a portrait and, after `portraitToText`, a text column of the title (with
/// the turn's time at its end), the health bar and `model • effort`, with the project and age pills under both, starting at the portrait's left. Its message is a bubble
/// `bubbleGap` to the block's right, as wide as its text up to the rest of the card, or under the block in a list too narrow to keep `bubbleMinWidth` beside it
/// (decided 2026-12-23).
public enum DashboardMasterBlock {
    public static let portrait = DashboardPageGeometry.masterPortrait
    public static let portraitToText = DashboardPageGeometry.portraitToText
    /// The text column, the health bar's width: the design's 190 and 50 more (the user, 2026-12-23).
    public static let textWidth = 240.0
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
/// text column of three lines: the title (cut where the turn's time begins) and the time at the column's end, the health bar and `model • effort`. Every frame is as wide as
/// the design draws it, whatever its title or model: a long one is cut. The frames stand
/// `inset` in from the card's left edge in up to three columns, with no room between two (the design pitches them a frame apart, 210 across and 50 down).
public enum DashboardCollapsedItems {
    /// The portrait's diameter, the frame's padding round it, and the gap from the portrait to the text column.
    public static let portrait = 40.0
    public static let padding = 5.0
    public static let portraitToText = 5.0
    public static let maxColumns = 3
    /// From the card's edge to the first frame, so the workers' portraits stand centred under the master's.
    public static let inset = DashboardPageGeometry.rowPadding
    /// The text column: the design's health bar.
    public static let textWidth = 155.0
    public static let itemWidth = 2 * padding + portrait + portraitToText + textWidth
    /// Each side of the dot between the model and the effort (the design's).
    public static let dotGap = 5.0
    /// The least room between a cut title and the turn's time.
    public static let titleToTime = 10.0

    /// How many frames stand in a row of a list `listWidth` wide: at most `maxColumns`, and at least one, so a list narrower than a frame still draws
    /// it. With the right column beside them (`besideColumn`) as many as leave it `DashboardSideColumn.floor`; with none they have the card less the inset each side. One
    /// answer for the whole list, so every card's frames stand in the same columns.
    public static func columns(listWidth: Double, besideColumn: Bool) -> Int {
        let column = besideColumn
            ? DashboardPageGeometry.groupColumnGap + DashboardSideColumn.floor + DashboardPageGeometry.rowPadding
            : inset
        return min(maxColumns, max(1, Int(((listWidth - inset - column) / itemWidth).rounded(.down))))
    }

    /// The frames' rows as indexes into the workers, filled row by row.
    public static func rows(count: Int, columns: Int) -> [[Int]] {
        let width = max(1, columns)
        return stride(from: 0, to: max(0, count), by: width).map { start in Array(start..<min(start + width, count)) }
    }
}

/// The group's right column, one place for both forms of every card (the v2 design: its left edge is 650 on the 1022 page and on the 1200 card): it starts
/// `DashboardPageGeometry.groupColumnGap` after the room of the collapsed workers' columns and runs to the card's padding at the right. The expanded workers' rows stop
/// there too. A list narrower than the design's draws fewer item columns, so the column keeps `floor` (`DashboardCollapsedItems.columns`).
public enum DashboardSideColumn {
    /// The least the column keeps beside the workers.
    public static let floor = 300.0

    /// The column's left edge from the card's.
    public static func x(listWidth: Double) -> Double {
        let columns = DashboardCollapsedItems.columns(listWidth: listWidth, besideColumn: true)
        return DashboardCollapsedItems.inset + Double(columns) * DashboardCollapsedItems.itemWidth + DashboardPageGeometry.groupColumnGap
    }

    public static func width(listWidth: Double) -> Double {
        listWidth - x(listWidth: listWidth) - DashboardPageGeometry.rowPadding
    }
}
