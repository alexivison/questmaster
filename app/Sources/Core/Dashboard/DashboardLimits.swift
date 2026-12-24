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
    /// A window with nothing current to say.
    public static let unknown = DashboardLimitLook(pips: .controlBorder, emptyPips: .item, percent: .textMeta, reset: .textMeta)
}

/// The Battle Report sidebar's Limits section: a row for each account with a current window, holding its 5-hour and its weekly line.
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
        /// When the window starts over: the time within a day, else the weekday. Empty without a current reading.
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
        /// Both windows show a figure and both are old.
        public var isDimmed: Bool
        public var tooltip: String
    }

    /// The rows to show. An account whose windows have both started over, or were never reported, has none.
    public static func rows(for accounts: [AccountUsage], now: Date, calendar: Calendar = .current) -> [Row] {
        accounts.compactMap { row(for: $0, now: now, calendar: calendar) }
    }

    private static func row(for usage: AccountUsage, now: Date, calendar: Calendar) -> Row? {
        let windows = [("5h", "5-hour", usage.fiveHour), ("wk", "Weekly", usage.weekly)]
        let current = windows.map { _, _, window in window.flatMap { $0.resetsAt > now ? $0 : nil } }
        guard current.contains(where: { $0 != nil }) else {
            return nil
        }
        let stale = current.map { window in window.map { now.timeIntervalSince($0.observedAt) > staleAge } ?? false }
        let lines = zip(windows, zip(current, stale)).map { window, state in
            line(label: window.0, window: state.0, isStale: state.1, now: now, calendar: calendar)
        }
        let tooltip = windows.map { _, name, window in describe(name: name, window: window, now: now, calendar: calendar) }
        return Row(account: usage.account, lines: lines, isDimmed: stale.allSatisfy { $0 }, tooltip: tooltip.joined(separator: "\n"))
    }

    private static func line(label: String, window: AccountUsage.Window?, isStale: Bool, now: Date, calendar: Calendar) -> Line {
        guard let window else {
            return Line(label: label, filledPips: 0, percent: "–", reset: "", look: .unknown)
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
