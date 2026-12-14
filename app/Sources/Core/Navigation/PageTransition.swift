import Foundation

/// How a page switch plays.
public enum PageSwitchStyle: Equatable, Sendable {
    /// The pages swap at once: Reduce Motion.
    case instant
    /// The old page fades out and the new one in, and nothing flies: the first time the Battle Report opens after launch (the rows have no feeds
    /// yet, so their frames would move under the flight), or a switch with no session to fly.
    case fade
    /// The masters' portraits fly from their plates into their rows, or back, and the list rises or sinks.
    case flight
}

/// What the shell does with a request to show a page.
public enum PageSwitchRequest: Equatable, Sendable {
    /// The page is the one shown, or the one a running switch is heading for.
    case ignored
    case start(PageSwitchStyle)
    /// A switch is running to the other page: land it, then start this one from where that left things.
    case landThenStart(PageSwitchStyle)
}

/// The page switch's state machine: idle, preparing (the target page laid out under the old one, the flight being planned), flying (the layers
/// run) and landed (the flight is over and the page is in its final state, a step before idle). The shell asks it what to do and tells it what
/// happened; it owns the decisions (which style, what a request means mid-flight, what interrupts) so they are tested, and the shell owns the
/// views.
public struct PageTransition: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        case preparing(ShellPage)
        case flying(ShellPage)
        case landed(ShellPage)
    }

    public private(set) var phase: Phase = .idle
    /// The Battle Report has opened at least once since launch.
    public private(set) var hasOpenedPage = false

    public init() {}

    /// The page a running switch is heading for.
    public var target: ShellPage? {
        switch phase {
        case .idle: nil
        case .preparing(let page), .flying(let page), .landed(let page): page
        }
    }

    public var isRunning: Bool {
        switch phase {
        case .preparing, .flying: true
        case .idle, .landed: false
        }
    }

    /// A request to show `page` while `shown` is the page the shell is on (the target of a running switch, else the page on screen).
    public mutating func request(_ page: ShellPage, shown: ShellPage, reduceMotion: Bool) -> PageSwitchRequest {
        guard page != shown else { return .ignored }
        let style = Self.style(to: page, reduceMotion: reduceMotion, hasOpenedPage: hasOpenedPage)
        return isRunning ? .landThenStart(style) : .start(style)
    }

    private static func style(to page: ShellPage, reduceMotion: Bool, hasOpenedPage: Bool) -> PageSwitchStyle {
        if reduceMotion { return .instant }
        if page == .dashboard && !hasOpenedPage { return .fade }
        return .flight
    }

    /// The switch to `page` has begun laying out its target.
    public mutating func began(to page: ShellPage) {
        phase = .preparing(page)
        if page == .dashboard { hasOpenedPage = true }
    }

    /// The legs are planned: a flight with none to fly plays as a fade.
    public func style(afterPlanning legs: Int, was style: PageSwitchStyle) -> PageSwitchStyle {
        style == .flight && legs == 0 ? .fade : style
    }

    /// The layers (or the fades) are running.
    public mutating func tookOff() {
        guard case .preparing(let page) = phase else { return }
        phase = .flying(page)
    }

    /// The flight ran its course, or was cut short: the page is in its final state.
    public mutating func landed() {
        guard let page = target else { return }
        phase = .landed(page)
    }

    /// The shell has put everything away.
    public mutating func settled() {
        phase = .idle
    }

    /// Whether a running switch has something to land when the user interrupts it: Esc, a second toggle, a resize or a switch of session. Each lands the
    /// switch in its final state at once; the second toggle then starts the switch back from there (`request`). An idle machine has nothing to cut.
    public var hasSomethingToCutShort: Bool { isRunning }
}
