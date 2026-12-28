import Foundation

/// The action bar's page switch (Terminal | Battle Report): which page each segment shows, how wide each form is, where the selection pill
/// stands, which form the header has room for and where the switch stands in it. The App measures the two labels in the font in use and hands the widths in; the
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

    /// The form a header `headerWidth` wide has room for. `leading` and `trailing` are the room each side keeps from its edge of the header: its
    /// inset, its buttons and the least gap before the switch. The names are drawn only where the labelled switch stands centred between them, else
    /// the icon form. A header too narrow for even that still gets the icon form: there is nothing smaller.
    public func form(headerWidth: Double, leading: Double, trailing: Double) -> Form {
        headerWidth >= 2 * max(leading, trailing) + width(form: .labelled) ? .labelled : .icon
    }

    /// Where the switch's leading edge stands: the header's centre, on a whole point. The sides differ in width, so in a narrow header the switch
    /// gives way to the wider one, and never stands over the leading side.
    public func x(headerWidth: Double, leading: Double, trailing: Double, form: Form) -> Double {
        let width = width(form: form)
        let centred = ((headerWidth - width) / 2).rounded(.down)
        return max(leading, min(centred, headerWidth - trailing - width))
    }
}
