import Foundation

/// The session tally the header carries while the Battle Report shows (it left the page's summary bar): `N sessions` and, for each status with
/// sessions, `[State](count)`. The room between the page switch and the trailing buttons varies with the window, so the tally has a list of
/// forms, the fullest first, and the header takes the first that fits whole (`ViewThatFits`): a fact is drawn whole or left out, never cut.
///
/// The rule, in order:
/// 1. the total, and each status as `[State](count)` in its colour;
/// 2. the total, and each status as a coloured dot and its count (the labels go);
/// 3. each status as a dot and count, without the total;
/// 4. fewer statuses, dropped from the end of the fixed order (Stopped, then Idle, then Error, …), so the quiet ones go before Blocked and Needs input;
/// 5. nothing, when not even one status fits.
public struct HeaderTally: Equatable, Sendable {
    public enum Style: Equatable, Sendable {
        /// `[Working](3)`: the label in the state's colour, the count after it.
        case labelled
        /// A dot in the state's colour and the count.
        case dot
    }

    public struct Form: Equatable, Sendable {
        public let style: Style
        /// `N sessions` leads the form.
        public let showsTotal: Bool
        public let entries: [DashboardSummary.Entry]

        public init(style: Style, showsTotal: Bool, entries: [DashboardSummary.Entry]) {
            self.style = style
            self.showsTotal = showsTotal
            self.entries = entries
        }

        public var isEmpty: Bool { !showsTotal && entries.isEmpty }
    }

    /// The forms of `summary`, fullest first; the last is the empty one.
    public static func forms(for summary: DashboardSummary) -> [Form] {
        var forms = [Form(style: .labelled, showsTotal: true, entries: summary.entries)]
        guard !summary.entries.isEmpty else {
            return forms + [Form(style: .dot, showsTotal: false, entries: [])]
        }
        forms.append(Form(style: .dot, showsTotal: true, entries: summary.entries))
        for count in stride(from: summary.entries.count, through: 1, by: -1) {
            forms.append(Form(style: .dot, showsTotal: false, entries: Array(summary.entries.prefix(count))))
        }
        forms.append(Form(style: .dot, showsTotal: false, entries: []))
        return forms
    }
}
