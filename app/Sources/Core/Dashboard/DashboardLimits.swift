import Foundation

/// The colours of a line of the Limits section.
public struct DashboardLimitLook: Equatable, Sendable {
    public let pips: StateColor
    public let emptyPips: StateColor
    public let percent: StateColor
    public let reset: StateColor

    public static let normal = DashboardLimitLook(pips: .controlBorder, emptyPips: .item, percent: .textBody, reset: .textMeta)
    /// A window near or at its limit: the pips and the percent warn, and the reset is lifted to body text.
    public static let warn = DashboardLimitLook(pips: .warn, emptyPips: .item, percent: .warn, reset: .textBody)
    /// A window that was never reported.
    public static let unknown = DashboardLimitLook(pips: .controlBorder, emptyPips: .item, percent: .textMeta, reset: .textMeta)
}

/// The Battle Report sidebar's Limits section: a row for each account that has reported a window, holding its 5-hour and its weekly line.
/// Everything here depends on the time, so the view asks again as its clock ticks.
public enum DashboardLimits {
    /// A reading older than this is marked as an estimate.
    public static let staleAge: TimeInterval = 15 * 60
    /// From this percent a window is drawn in the warning colour.
    public static let warnPercent = 80
    public static let pipCount = 10

    public struct Line: Equatable, Identifiable {
        public var id: String { label }
        public var label: String
        public var filledPips: Int
        public var percent: String
        /// When the window starts over: the time within a day, else the weekday. Empty when that is not known: never reported, or started
        /// over with no reading since.
        public var reset: String
        public var look: DashboardLimitLook

        public init(label: String, filledPips: Int, percent: String, reset: String, look: DashboardLimitLook) {
            self.label = label
            self.filledPips = filledPips
            self.percent = percent
            self.reset = reset
            self.look = look
        }
    }

    public struct Row: Equatable, Identifiable {
        public var id: String { account }
        public var account: String
        public var lines: [Line]
        /// Both windows show a figure from before their reset and both are old.
        public var isDimmed: Bool
        /// Whether a click reads the account's usage again (`DashboardUsageRefresh`).
        public var canRefresh: Bool
        public var tooltip: String
    }

    /// The rows to show. An account keeps its row once it has reported a window; one that never has gets none.
    public static func rows(for accounts: [AccountUsage], now: Date, calendar: Calendar = .current) -> [Row] {
        accounts.compactMap { row(for: $0, now: now, calendar: calendar) }
    }

    private static func row(for usage: AccountUsage, now: Date, calendar: Calendar) -> Row? {
        let windows = [("5h", "5-hour", usage.fiveHour), ("wk", "Weekly", usage.weekly)]
        guard windows.contains(where: { $0.2 != nil }) else {
            return nil
        }
        // A window that started over shows 0%, which its age says nothing about.
        let stale = windows.map { _, _, window in
            window.map { $0.resetsAt > now && now.timeIntervalSince($0.observedAt) > staleAge } ?? false
        }
        let lines = zip(windows, stale).map { window, isStale in
            line(label: window.0, window: window.2, isStale: isStale, now: now, calendar: calendar)
        }
        let tooltip = windows.map { _, name, window in describe(name: name, window: window, now: now, calendar: calendar) }
        let canRefresh = usage.account == DashboardUsageRefresh.account
        return Row(
            account: usage.account, lines: lines, isDimmed: stale.allSatisfy { $0 }, canRefresh: canRefresh,
            tooltip: (tooltip + (canRefresh ? ["Click to refresh"] : [])).joined(separator: "\n")
        )
    }

    private static func line(label: String, window: AccountUsage.Window?, isStale: Bool, now: Date, calendar: Calendar) -> Line {
        guard let window else {
            return Line(label: label, filledPips: 0, percent: "–", reset: "", look: .unknown)
        }
        guard window.resetsAt > now else {
            return Line(label: label, filledPips: 0, percent: "0%", reset: "", look: .normal)
        }
        let percent = min(max(window.usedPercent, 0), 100)
        let soon = window.resetsAt.timeIntervalSince(now) <= 24 * 60 * 60
        return Line(
            label: label,
            filledPips: (percent * pipCount + 99) / 100,
            percent: "\(isStale ? "~" : "")\(percent)%",
            reset: soon ? clock(window.resetsAt, calendar: calendar) : weekday(window.resetsAt, calendar: calendar),
            look: percent >= warnPercent ? .warn : .normal
        )
    }

    /// A window's line of the tooltip: the exact percent, the full reset date and how old the reading is.
    private static func describe(name: String, window: AccountUsage.Window?, now: Date, calendar: Calendar) -> String {
        guard let window else {
            return "\(name): no reading"
        }
        let date = calendar.dateComponents([.day, .month], from: window.resetsAt)
        let reset = "\(weekday(window.resetsAt, calendar: calendar)) \(date.day ?? 0) \(months[(date.month ?? 1) - 1]) \(clock(window.resetsAt, calendar: calendar))"
        guard window.resetsAt > now else {
            return "\(name): reset \(reset), no reading since"
        }
        let age = now.timeIntervalSince(window.observedAt) < 60 ? "just now" : "\(DashboardQuestAge.label(since: window.observedAt, now: now)) ago"
        return "\(name): \(window.usedPercent)% used, resets \(reset), read \(age)"
    }

    private static let weekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    private static func weekday(_ date: Date, calendar: Calendar) -> String {
        weekdays[calendar.component(.weekday, from: date) - 1]
    }

    private static func clock(_ date: Date, calendar: Calendar) -> String {
        let time = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", time.hour ?? 0, time.minute ?? 0)
    }
}
