import Foundation

/// The form a Battle Report group card takes (decided 2026-12-21; the collapsed form is the user's v2 design `Type=Session List Item (v2 - Collapsed)`, 2026-12-23).
/// **Expanded** is the master's row, then the workers' rows (each with its log lines) beside the group's right column. **Collapsed** draws the master as a larger worker
/// item (`DashboardCollapsedMaster`) with its message in a bubble beside it, then the workers as compact items in up to three columns (`DashboardCollapsedItems`) with the
/// right column beside them.
///
/// The summary bar's switch sets the whole list; `DashboardCardForms` holds that form and the cards the user switched by themselves. The detail pane is not affected.
public enum DashboardCardForm: String, CaseIterable, Sendable {
    case expanded
    case collapsed

    public var isCollapsed: Bool { self == .collapsed }

    /// The other form: what a click on the switch changes the list to.
    public var toggled: DashboardCardForm { isCollapsed ? .expanded : .collapsed }

    /// How many lines of its message a master's row draws: the expanded card's (`DashboardModel.masterLineLimit`), or the collapsed card's five, which the v2 design draws
    /// in its bubble on every card of its page.
    public var masterLineLimit: Int {
        isCollapsed ? Self.collapsedMasterLineLimit : DashboardModel.masterLineLimit
    }

    public static let collapsedMasterLineLimit = 5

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

/// The master of a collapsed card (the v2 design, measured on its SVG): a block at the card's left, a portrait and, after `portraitToText`, a text column of the title (with
/// the turn's time at its end), the health bar and `model • effort`, with the project and age pills under both. Its message is a bubble `bubbleGap` to the block's right,
/// across the rest of the card, or under the block in a list too narrow to keep `bubbleMinWidth` beside it (decided 2026-12-23).
public enum DashboardCollapsedMaster {
    public static let portrait = DashboardPageGeometry.masterPortrait
    public static let portraitToText = DashboardPageGeometry.portraitToText
    /// The text column: the design's health bar.
    public static let textWidth = 190.0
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
/// `inset` in from the card's left edge in up to three columns, with no room between two (the design pitches them a frame apart, 210 across and 50 down). The
/// group's right column stands after the columns' room, whatever the worker count, so its left edge is one for every card of the list.
public enum DashboardCollapsedItems {
    /// The portrait's diameter (a worker's, as the expanded rows draw it), the frame's padding round it, and the gap from the portrait to the text column.
    public static let portrait = DashboardPageGeometry.workerPortrait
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
    /// The least the right column keeps beside the workers: a list too narrow for it and three columns draws fewer.
    public static let sideColumnFloor = 300.0

    /// How many frames stand in a row of a list `listWidth` wide: at most `maxColumns`, and at least one, so a list narrower than a frame still draws
    /// it. With the right column beside them (`besideColumn`) as many as leave it `sideColumnFloor`; with none they have the card less the inset each side. One
    /// answer for the whole list, so every card's frames stand in the same columns.
    public static func columns(listWidth: Double, besideColumn: Bool) -> Int {
        let column = besideColumn ? DashboardPageGeometry.groupColumnGap + sideColumnFloor + DashboardPageGeometry.rowPadding : inset
        return min(maxColumns, max(1, Int(((listWidth - inset - column) / itemWidth).rounded(.down))))
    }

    /// The frames' rows as indexes into the workers, filled row by row.
    public static func rows(count: Int, columns: Int) -> [[Int]] {
        DashboardArtifactGrid.rows(count: count, columns: columns)
    }

    /// The right column's left edge from the card's: after `columns` frames and `DashboardPageGeometry.groupColumnGap`.
    public static func sideColumnX(columns: Int) -> Double {
        inset + Double(columns) * itemWidth + DashboardPageGeometry.groupColumnGap
    }

    /// The right column's width: from its left edge to the card's padding at the right.
    public static func sideColumnWidth(listWidth: Double, columns: Int) -> Double {
        listWidth - sideColumnX(columns: columns) - DashboardPageGeometry.rowPadding
    }
}
