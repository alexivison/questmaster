import Foundation
import QuestmasterCore
import Testing

/// `DashboardPageGeometry.plan`: which of the Battle Report's columns show at a page width, and how wide each is.
struct DashboardPagePlanTests {
    private typealias G = DashboardPageGeometry

    /// The plan, checked to fill its page: the insets, the shown columns and the gaps between them add up to the page's width.
    private static func plan(
        _ pageWidth: Double, sidebarWanted: Bool = true, terminalOpen: Bool = false, columnOpen: Bool = true, viewerOpen: Bool = false,
        columnLayoutWidth: Double? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) -> DashboardPagePlan {
        let plan = G.plan(
            pageWidth: pageWidth, sidebarWanted: sidebarWanted, terminalOpen: terminalOpen, columnOpen: columnOpen, viewerOpen: viewerOpen,
            columnLayoutWidth: columnLayoutWidth
        )
        let sidebar = plan.sidebarShown ? G.sidebarWidth + G.columnGap : 0
        let terminal = plan.terminalWidth.map { $0 + G.columnGap } ?? 0
        // Beside a terminal the column's room is its own width; a width still in motion counts only without one.
        let room = (terminalOpen ? plan.columnWidth : columnLayoutWidth ?? plan.columnWidth) + G.columnGap
        let filled = 2 * G.inset + sidebar + plan.listWidth + terminal + (plan.columnShown ? room : 0)
        expect(filled == pageWidth, "\(pageWidth): the columns fill the page, got \(filled)", sourceLocation: sourceLocation)
        return plan
    }

    @Test static func withNoTerminalAndTheSidebarWantedThePlanIsTheOldFunctions() {
        for page in [1050.0, 1079, 1080, 1504, 1505, 1739, 1740, 1764, 1765, 1962, 2560] {
            for columnOpen in [false, true] {
                for viewerOpen in [false, true] {
                    let plan = plan(page, columnOpen: columnOpen, viewerOpen: viewerOpen)
                    let sidebar = DashboardSidebarVisibility.shows(pageWidth: page, columnShown: columnOpen)
                    let column = G.columnWidth(viewerOpen: viewerOpen, pageWidth: page)
                    let context = "\(page), column \(columnOpen), viewer \(viewerOpen)"
                    expect(plan.sidebarShown == sidebar, "\(context): the sidebar")
                    expect(plan.columnWidth == column, "\(context): the column's width, got \(plan.columnWidth)")
                    let list = G.listWidth(pageWidth: page, sidebarShown: sidebar, columnShown: columnOpen, columnWidth: column)
                    expect(plan.listWidth == list, "\(context): the list's width, got \(plan.listWidth)")
                    expect(plan.terminalWidth == nil, "\(context): no terminal")
                    expect(plan.columnShown == columnOpen, "\(context): the column shows as it is open")
                }
            }
        }
    }

    @Test static func aSidebarTheUserHidNeverShows() {
        for page in [1050.0, 1739, 1740, 1962, 2560, 4000] {
            for terminalOpen in [false, true] {
                for columnOpen in [false, true] {
                    for viewerOpen in [false, true] {
                        let plan = plan(page, sidebarWanted: false, terminalOpen: terminalOpen, columnOpen: columnOpen, viewerOpen: viewerOpen)
                        expect(!plan.sidebarShown, "\(page), terminal \(terminalOpen), column \(columnOpen), viewer \(viewerOpen): the sidebar stays hidden")
                    }
                }
            }
        }
        expect(plan(2560, sidebarWanted: false).listWidth == 1860, "and the list takes its room")
    }

    @Test static func theTerminalsColumns() {
        let rows: [(page: Double, wanted: Bool, shown: Bool, list: Double, terminal: Double, column: Bool, fits: Bool)] = [
            (2560, true, true, 780, 800, true, true),
            (2560, false, false, 780, 1060, true, true),
            (2400, true, true, 780, 640, true, true),
            (2399, true, true, 999, 1080, false, false),
            (2140, false, false, 780, 640, true, true),
            (1920, true, true, 780, 820, false, false),
            (1920, false, false, 996, 864, false, false),
            (1740, true, true, 780, 640, false, false),
            (1739, true, false, 896, 783, false, false),
            (1050, true, false, 350, 640, false, false),
        ]
        for row in rows {
            let plan = plan(row.page, sidebarWanted: row.wanted, terminalOpen: true)
            let context = "\(row.page), sidebar \(row.wanted ? "wanted" : "not wanted")"
            expect(plan.sidebarShown == row.shown, "\(context): the sidebar")
            expect(plan.listWidth == row.list, "\(context): the list, got \(plan.listWidth)")
            expect(plan.terminalWidth == row.terminal, "\(context): the terminal, got \(plan.terminalWidth ?? 0)")
            expect(plan.columnShown == row.column, "\(context): the column")
            expect(plan.columnFitsBesideTerminal == row.fits, "\(context): whether the column fits")
        }
    }

    @Test static func besideATerminalTheViewerDoesNotWidenTheColumn() {
        let plan = plan(2560, terminalOpen: true, viewerOpen: true)
        expect(plan.columnWidth == 640, "the column stays the pane's width, got \(plan.columnWidth)")
        expect(plan.terminalWidth == 800, "and the terminal its own, got \(plan.terminalWidth ?? 0)")
    }

    @Test static func aClosedColumnLeavesTheTerminalItsShare() {
        let plan = plan(2560, terminalOpen: true, columnOpen: false)
        expect(plan.terminalWidth == 1152, "the terminal takes at most 45% of the page, got \(plan.terminalWidth ?? 0)")
        expect(plan.listWidth == 1088, "the list takes the rest, got \(plan.listWidth)")
        expect(!plan.columnShown && plan.columnFitsBesideTerminal, "a closed column shows nowhere, though it would fit")
    }

    @Test static func aWidthInMotionIsTheColumnsRoomOnlyWithoutATerminal() {
        let resting = plan(2560, viewerOpen: true)
        expect(resting.columnWidth == 1152 && resting.listWidth == 1088, "the wide viewer column, got \(resting.columnWidth) and \(resting.listWidth)")
        expect(plan(2560, viewerOpen: true, columnLayoutWidth: 1152).listWidth == 1088, "the same with its own width as the room")
        expect(plan(2560, viewerOpen: true, columnLayoutWidth: 640).listWidth == 1600, "the list stands in the room given")
        let beside = plan(2560, terminalOpen: true, columnLayoutWidth: 1152)
        expect(beside.listWidth == 780 && beside.terminalWidth == 800, "beside a terminal the room in motion is ignored, got \(beside.listWidth)")
    }
}
