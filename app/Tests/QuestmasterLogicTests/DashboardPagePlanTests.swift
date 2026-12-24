import Foundation
import QuestmasterCore
import Testing

/// The page's plan with no terminal and the sidebar wanted, for the tests of what stands in its columns.
func terminallessPlan(_ pageWidth: Double, columnOpen: Bool = true, viewerOpen: Bool = false) -> DashboardPagePlan {
    DashboardPageGeometry.plan(pageWidth: pageWidth, sidebarWanted: true, terminalOpen: false, columnOpen: columnOpen, viewerOpen: viewerOpen)
}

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

    /// The widths the page had before one plan decided them, taken from the functions the plan replaced: widths either side of each threshold, the column
    /// closed and open, without and with an artifact in its viewer. One row of the table per page width.
    @Test static func withNoTerminalAndTheSidebarWantedTheColumnsKeepTheirPinnedWidths() {
        let rows: [(page: Double, columnOpen: Bool, viewerOpen: Bool, sidebar: Bool, column: Double, list: Double)] = [
            (1050, false, false, false, 640, 1010), (1050, false, true, false, 640, 1010), (1050, true, false, false, 640, 350), (1050, true, true, false, 640, 350),
            (1079, false, false, false, 640, 1039), (1079, false, true, false, 640, 1039), (1079, true, false, false, 640, 379), (1079, true, true, false, 640, 379),
            (1080, false, false, true, 640, 780), (1080, false, true, true, 640, 780), (1080, true, false, false, 640, 380), (1080, true, true, false, 640, 380),
            (1504, false, false, true, 640, 1204), (1504, false, true, true, 664, 1204), (1504, true, false, false, 640, 804), (1504, true, true, false, 664, 780),
            (1505, false, false, true, 640, 1205), (1505, false, true, true, 665, 1205), (1505, true, false, false, 640, 805), (1505, true, true, false, 665, 780),
            (1739, false, false, true, 640, 1439), (1739, false, true, true, 783, 1439), (1739, true, false, false, 640, 1039), (1739, true, true, false, 783, 896),
            (1740, false, false, true, 640, 1440), (1740, false, true, true, 640, 1440), (1740, true, false, true, 640, 780), (1740, true, true, true, 640, 780),
            (1764, false, false, true, 640, 1464), (1764, false, true, true, 664, 1464), (1764, true, false, true, 640, 804), (1764, true, true, true, 664, 780),
            (1765, false, false, true, 640, 1465), (1765, false, true, true, 665, 1465), (1765, true, false, true, 640, 805), (1765, true, true, true, 665, 780),
            (1962, false, false, true, 640, 1662), (1962, false, true, true, 862, 1662), (1962, true, false, true, 640, 1002), (1962, true, true, true, 862, 780),
            (2560, false, false, true, 640, 2260), (2560, false, true, true, 1152, 2260), (2560, true, false, true, 640, 1600), (2560, true, true, true, 1152, 1088),
        ]
        for row in rows {
            let plan = plan(row.page, columnOpen: row.columnOpen, viewerOpen: row.viewerOpen)
            let context = "\(row.page), column \(row.columnOpen), viewer \(row.viewerOpen)"
            expect(plan.sidebarShown == row.sidebar, "\(context): the sidebar")
            expect(plan.columnWidth == row.column, "\(context): the column's width, got \(plan.columnWidth)")
            expect(plan.listWidth == row.list, "\(context): the list's width, got \(plan.listWidth)")
            expect(plan.terminalWidth == nil, "\(context): no terminal")
            expect(plan.columnShown == row.columnOpen, "\(context): the column shows as it is open")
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
        for width in stride(from: 1500.0, through: 2350, by: 50) {
            let covered = DashboardPageGeometry.plan(pageWidth: width, sidebarWanted: true, terminalOpen: true, columnOpen: true, viewerOpen: true)
            let alone = DashboardPageGeometry.plan(pageWidth: width, sidebarWanted: true, terminalOpen: false, columnOpen: true, viewerOpen: true)
            expect(!covered.columnShown && covered.columnWidth == alone.columnWidth, "\(width): a column the terminal covers keeps its width")
            expect((covered.terminalWidth ?? 0) >= covered.columnWidth, "\(width): the terminal covers the whole column")
        }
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
