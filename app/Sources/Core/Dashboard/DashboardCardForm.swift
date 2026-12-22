import Foundation

/// The form a Battle Report group card takes (decided 2026-12-21, the user's design `Collapsed Dashboard List Item`, whose `List.png` shows every
/// card collapsed). **Expanded** is the card as it was: the master's row, then the workers' rows (each with its log lines) beside the group's right column. **Collapsed**
/// moves the right column up beside the master's message and turns each worker into a compact item (`DashboardCollapsedItems`), flowing row by row across the card.
///
/// The summary bar's switch sets the whole list; `DashboardCardForms` holds that form and the cards the user switched by themselves. The detail pane is not affected.
public enum DashboardCardForm: String, CaseIterable, Sendable {
    case expanded
    case collapsed

    public var isCollapsed: Bool { self == .collapsed }

    /// The other form: what a click on the switch changes the list to.
    public var toggled: DashboardCardForm { isCollapsed ? .expanded : .collapsed }

    /// How many lines of its message a master's row draws: the expanded card's (`DashboardModel.masterLineLimit`), or the collapsed card's six, which the design draws on every
    /// card (the workers' log lines are gone, so the master's message has the room; `List.png`).
    public var masterLineLimit: Int {
        isCollapsed ? Self.collapsedMasterLineLimit : DashboardModel.masterLineLimit
    }

    public static let collapsedMasterLineLimit = 6

    /// The switch's tooltip: what a click does, not what the list is now.
    public var switchTitle: String { isCollapsed ? "Expand cards" : "Collapse cards" }

    /// The tooltip of one card's own switch, the chevron in its master's header: what a click does to that card.
    public var cardSwitchTitle: String { isCollapsed ? "Expand card" : "Collapse card" }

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

/// The workers of a collapsed card (the design `Collapsed Dashboard List Item`, measured on its SVG): each a frame of `padding` round a portrait and, after `portraitToText`, a
/// text column of three lines: the title and the turn's time, the health bar and `model • effort`. The frames flow row by row across the card, `gap` apart across and none
/// apart down (the design's rows pitch 50: a 40 portrait and 5 of padding each side), and wrap. Every frame of a card is as wide as the widest, so they stand in
/// columns; how many fit a row is `columns(areaWidth:itemWidth:)`.
public enum DashboardCollapsedItems {
    /// The portrait's diameter (a worker's, as the expanded rows draw it), the frame's padding round it, and the gap from the portrait to the text column.
    public static let portrait = 40.0
    public static let padding = 5.0
    public static let portraitToText = 5.0
    /// Between two frames of a row.
    public static let gap = 10.0
    /// The text column's width is the widest `model • effort` line in the card, within these: the floor is the design's column (its model line, 144.8, rounded), so a short model keeps room
    /// for the title and the time; the ceiling cuts an unusually long one at its tail.
    public static let textFloor = 145.0
    public static let textCeiling = 200.0
    /// The dot between the model and the effort, and the gap each side of it (the design's, 2.8 and 5): a `model • effort` line is its parts and, between two, these.
    public static let dotSide = 2.8
    public static let dotGap = 5.0
    /// The title's gap to the turn's time after it.
    public static let titleToTime = 10.0

    /// The width of a `model • effort` line with the parts `partWidths` (each as the font measures it): the parts and the dot with its gaps between each two.
    public static func runtimeWidth(partWidths: [Double]) -> Double {
        partWidths.reduce(0, +) + Double(max(partWidths.count - 1, 0)) * (dotSide + 2 * dotGap)
    }

    /// The text column's width for a card whose widest runtime line is `widestRuntime` wide.
    public static func textWidth(widestRuntime: Double) -> Double {
        min(max(widestRuntime, textFloor), textCeiling)
    }

    /// A frame's width for a text column `textWidth` wide.
    public static func itemWidth(textWidth: Double) -> Double {
        2 * padding + portrait + portraitToText + textWidth
    }

    /// The room the frames flow across in a list `listWidth` wide: the card's width less the inset each side (`DashboardPageGeometry.workerInset`, as an expanded worker's frame has).
    public static func areaWidth(listWidth: Double) -> Double {
        listWidth - 2 * DashboardPageGeometry.workerInset
    }

    /// How many frames of `itemWidth` stand in a row `areaWidth` wide with `gap` between them; at least one, so a card narrower than a frame still draws it.
    public static func columns(areaWidth: Double, itemWidth: Double) -> Int {
        max(1, Int(((areaWidth + gap) / (itemWidth + gap)).rounded(.down)))
    }

    /// The frames' rows as indexes into the workers, filled row by row.
    public static func rows(count: Int, columns: Int) -> [[Int]] {
        DashboardArtifactGrid.rows(count: count, columns: columns)
    }
}
