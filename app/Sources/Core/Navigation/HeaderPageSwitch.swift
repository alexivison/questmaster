import Foundation

/// The action bar's page switch (Terminal | Battle Report): which page each segment shows, how wide each form is, where the selection pill
/// stands and which form the header has room for. The App measures the two labels in the font in use and hands the widths in; the
/// threshold between the two forms is then the content's own, not a guess.
public struct HeaderPageSwitch: Equatable, Sendable {
    public enum Page: Equatable, Sendable, CaseIterable {
        case terminal
        case battleReport
    }

    /// Labelled: the two names in a capsule. Icon: one glyph a segment, for a header too narrow for the names.
    public enum Form: Equatable, Sendable {
        case labelled
        case icon
    }

    /// A segment's or the pill's span along the switch: its leading edge and its width.
    public struct Span: Equatable, Sendable {
        public let x: Double
        public let width: Double

        public init(x: Double, width: Double) {
            self.x = x
            self.width = width
        }
    }

    /// The names' text widths in the page font.
    public let terminalLabelWidth: Double
    public let battleReportLabelWidth: Double
    /// The room either side of a name inside its segment.
    public let labelPadding: Double
    /// An icon segment's width (the capsule's height: a round pill).
    public let iconSegmentWidth: Double

    public init(terminalLabelWidth: Double, battleReportLabelWidth: Double, labelPadding: Double, iconSegmentWidth: Double) {
        self.terminalLabelWidth = terminalLabelWidth
        self.battleReportLabelWidth = battleReportLabelWidth
        self.labelPadding = labelPadding
        self.iconSegmentWidth = iconSegmentWidth
    }

    /// The segment of `page` in `form`. A labelled segment is its name and the padding either side, so the two differ in width and the pill
    /// changes width as it slides; an icon segment is the same for both.
    public func segment(_ page: Page, form: Form) -> Span {
        let first = segmentWidth(.terminal, form: form)
        switch page {
        case .terminal: return Span(x: 0, width: first)
        case .battleReport: return Span(x: first, width: segmentWidth(.battleReport, form: form))
        }
    }

    /// The whole switch's width.
    public func width(form: Form) -> Double {
        segmentWidth(.terminal, form: form) + segmentWidth(.battleReport, form: form)
    }

    /// The selection pill: the selected page's segment.
    public func pill(selected page: Page, form: Form) -> Span {
        segment(page, form: form)
    }

    private func segmentWidth(_ page: Page, form: Form) -> Double {
        switch form {
        case .icon: iconSegmentWidth
        case .labelled: (page == .terminal ? terminalLabelWidth : battleReportLabelWidth) + 2 * labelPadding
        }
    }

    /// The form a header `headerWidth` wide has room for. `otherContent` is everything in the header that is not the switch (its end insets, the
    /// buttons, the gaps, the least room left between the switch and the trailing group): the labelled form is taken when the switch fits beside it,
    /// else the icon form. A header narrower than even the icon form's total still gets the icon form: there is nothing smaller.
    public func form(headerWidth: Double, otherContent: Double) -> Form {
        headerWidth >= otherContent + width(form: .labelled) ? .labelled : .icon
    }
}
