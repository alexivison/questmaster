import Foundation
import QuestmasterCore
import Testing

struct DashboardLimitsTests {
    /// Monday 5 January 2026, 12:00 UTC.
    private static let now = Date(timeIntervalSince1970: 1_767_614_400)
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }()
    private static let hour: TimeInterval = 60 * 60

    private static func window(_ percent: Int, resetsIn hours: Double, seenAgo minutes: Double = 1) -> AccountUsage.Window {
        AccountUsage.Window(
            usedPercent: percent, resetsAt: now.addingTimeInterval(hours * hour), observedAt: now.addingTimeInterval(-minutes * 60)
        )
    }

    private static func rows(_ fiveHour: AccountUsage.Window?, _ weekly: AccountUsage.Window?) -> [DashboardLimits.Row] {
        DashboardLimits.rows(for: [AccountUsage(account: "claude", fiveHour: fiveHour, weekly: weekly)], now: now, calendar: calendar)
    }

    @Test static func aCurrentReadingShowsBothWindows() throws {
        let row = try rows(window(44, resetsIn: 6), window(16, resetsIn: 50)).at(0)
        expect(row.account == "claude" && !row.isDimmed, "got \(row)")
        expect(
            row.lines == [
                .init(label: "5h", filledPips: 5, percent: "44%", reset: "18:00", look: .normal),
                .init(label: "wk", filledPips: 2, percent: "16%", reset: "Wed", look: .normal),
            ], "a reset within a day is a time, a later one the weekday: \(row.lines)"
        )
        let soon = try rows(window(1, resetsIn: 24), window(0, resetsIn: 24.5)).at(0)
        expect(soon.lines.map(\.reset) == ["12:00", "Tue"], "a day ahead is still a time: \(soon.lines)")
        expect(soon.lines.map(\.filledPips) == [1, 0], "any use lights a pip: \(soon.lines)")
    }

    @Test static func aWindowWarnsFromEightyPercent() throws {
        let row = try rows(window(80, resetsIn: 6), window(79, resetsIn: 50)).at(0)
        expect(row.lines.map(\.look) == [.warn, .normal], "got \(row.lines)")
        let full = try rows(window(100, resetsIn: 6), window(91, resetsIn: 50)).at(0)
        expect(full.lines.map(\.look) == [.warn, .warn] && full.lines.map(\.filledPips) == [10, 10], "got \(full.lines)")
    }

    @Test static func anOldReadingIsMarkedAndDimsOnceBothLinesAre() throws {
        let fresh = try rows(window(44, resetsIn: 6, seenAgo: 15), window(16, resetsIn: 50, seenAgo: 15)).at(0)
        expect(fresh.lines.map(\.percent) == ["44%", "16%"] && !fresh.isDimmed, "15 minutes is not yet old: \(fresh)")
        let old = try rows(window(44, resetsIn: 6, seenAgo: 16), window(16, resetsIn: 50, seenAgo: 16)).at(0)
        expect(old.lines.map(\.percent) == ["~44%", "~16%"] && old.isDimmed, "got \(old)")
        let half = try rows(window(44, resetsIn: 6), window(16, resetsIn: 50, seenAgo: 16)).at(0)
        expect(half.lines.map(\.percent) == ["44%", "~16%"] && !half.isDimmed, "one fresh line keeps the row bright: \(half)")
    }

    @Test static func aWindowThatStartedOverShowsZero() throws {
        let row = try rows(window(91, resetsIn: 0, seenAgo: 90), window(33, resetsIn: 50, seenAgo: 90)).at(0)
        expect(row.lines.first == .init(label: "5h", filledPips: 0, percent: "0%", reset: "", look: .normal), "got \(row.lines)")
        expect(row.lines.last?.percent == "~33%" && !row.isDimmed, "got \(row)")
        let unreported = try rows(nil, window(33, resetsIn: 50)).at(0)
        expect(unreported.lines.map(\.percent) == ["–", "33%"], "got \(unreported.lines)")
    }

    @Test static func theRowStaysOnceBothWindowsStartedOver() throws {
        let row = try rows(window(91, resetsIn: -1, seenAgo: 90), window(33, resetsIn: -200, seenAgo: 20_000)).at(0)
        expect(row.lines.map(\.percent) == ["0%", "0%"] && row.lines.map(\.filledPips) == [0, 0], "got \(row.lines)")
        expect(!row.isDimmed && row.lines.map(\.look) == [.normal, .normal], "a zero is not marked old: \(row)")
        let half = try rows(window(91, resetsIn: -1), nil).at(0)
        expect(half.lines.map(\.percent) == ["0%", "–"], "one over, one never reported: \(half.lines)")
    }

    @Test static func nothingReportedShowsNoRow() {
        expect(rows(nil, nil).isEmpty, "nothing reported")
        expect(DashboardLimits.rows(for: [], now: now, calendar: calendar).isEmpty, "no account")
    }

    @Test static func theTooltipNamesPercentsResetDatesAndAge() throws {
        let current = try rows(window(44, resetsIn: 6, seenAgo: 0.5), window(16, resetsIn: 50, seenAgo: 125)).at(0)
        expect(
            current.tooltip == "5-hour: 44% used, resets Mon 5 Jan 18:00, read just now\nWeekly: 16% used, resets Wed 7 Jan 14:00, read 2h ago\nClick to refresh",
            "got \(current.tooltip)"
        )
        let over = try rows(window(44, resetsIn: -1), window(16, resetsIn: 50)).at(0)
        expect(over.tooltip.hasPrefix("5-hour: reset Mon 5 Jan 11:00, no reading since\n"), "got \(over.tooltip)")
        let unreported = try rows(nil, window(16, resetsIn: 50)).at(0)
        expect(unreported.tooltip.hasPrefix("5-hour: no reading\n"), "got \(unreported.tooltip)")
    }

    @Test static func onlyClaudesRowRefreshes() throws {
        let reading = window(44, resetsIn: 6)
        let rows = DashboardLimits.rows(
            for: [AccountUsage(account: "claude", fiveHour: reading), AccountUsage(account: "other", fiveHour: reading)],
            now: now, calendar: calendar
        )
        try expect(rows.at(0).canRefresh && rows.at(0).tooltip.hasSuffix("\nClick to refresh"), "got \(rows)")
        try expect(!rows.at(1).canRefresh && !rows.at(1).tooltip.contains("refresh"), "got \(rows)")
    }

    private struct Refusal: LocalizedError {
        var errorDescription: String? { "claude reports no plan usage; is it signed in?" }
    }

    @Test static func oneRefreshRunsAtATime() throws {
        let claude = try rows(window(44, resetsIn: 6), nil).at(0)
        let other = try DashboardLimits.rows(for: [AccountUsage(account: "other", fiveHour: window(1, resetsIn: 6))], now: now).at(0)
        let refresh = DashboardUsageRefresh()
        var sent: [ServeMutationRequest] = []
        refresh.start(claude)
        expect(!refresh.isRunning, "nothing to send it with")

        refresh.onRequest = { sent.append($0) }
        refresh.start(other)
        expect(sent.isEmpty && !refresh.isRunning, "only Claude's row asks")
        refresh.start(claude)
        refresh.start(claude)
        expect(sent == [ServeMutationRequests.usageRefresh()] && refresh.isRunning, "a second click does nothing: \(sent)")

        expect(refresh.finish(.success(())) == nil && !refresh.isRunning, "a stored reading says nothing")
        refresh.start(claude)
        expect(sent.count == 2, "and the next click asks again")
        expect(
            refresh.finish(.failure(Refusal())) == "Could not refresh usage: claude reports no plan usage; is it signed in?" && !refresh.isRunning,
            "a failed read says why"
        )
    }
}
