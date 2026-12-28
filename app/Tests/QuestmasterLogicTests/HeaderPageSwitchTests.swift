import Foundation
import QuestmasterCore
import Testing

/// The action bar's page switch (the pill's spans, the two forms' widths, the form a header has room for, where it stands) and the tally's forms.
struct HeaderPageSwitchTests {
    private static let measure = HeaderPageSwitch(terminalLabelWidth: 50, battleReportLabelWidth: 80, labelPadding: 15, iconSegmentWidth: 30)

    @Test static func theLabelledSegmentsAreTheirNamesAndPadding() {
        expect(measure.segment(.terminal, form: .labelled) == HeaderPageSwitch.Span(x: 0, width: 80), "Terminal is 50 + 15 + 15 from the left edge")
        expect(measure.segment(.battleReport, form: .labelled) == HeaderPageSwitch.Span(x: 80, width: 110), "Battle Report starts where Terminal ends")
        expect(measure.width(form: .labelled) == 190, "the labelled switch is both segments")
    }

    @Test static func theIconSegmentsAreEqualAndTheSwitchIsTwoOfThem() {
        expect(measure.segment(.terminal, form: .icon) == HeaderPageSwitch.Span(x: 0, width: 30), "an icon segment is the capsule's height")
        expect(measure.segment(.battleReport, form: .icon) == HeaderPageSwitch.Span(x: 30, width: 30), "the second follows the first")
        expect(measure.width(form: .icon) == 60, "the icon switch is two segments")
    }

    @Test static func thePillIsTheSelectedSegment() {
        for form in [HeaderPageSwitch.Form.labelled, .icon] {
            for page in HeaderPageSwitch.Page.allCases {
                expect(measure.pill(selected: page, form: form) == measure.segment(page, form: form), "the pill covers \(page) in \(form)")
            }
        }
        expect(measure.pill(selected: .terminal, form: .labelled).width != measure.pill(selected: .battleReport, form: .labelled).width,
               "labelled, the pill changes width as it slides")
    }

    @Test static func theNamesAreDrawnOnlyWhereTheSwitchStandsCentred() {
        // The wider side keeps 200, so the labelled switch (190) stands centred from a header 590 wide.
        expect(measure.form(headerWidth: 590, leading: 160, trailing: 200) == .labelled, "exactly enough room takes the labelled form")
        expect(measure.form(headerWidth: 589.5, leading: 160, trailing: 200) == .icon, "a half point short takes the icon form")
        expect(measure.form(headerWidth: 590, leading: 200, trailing: 160) == .labelled, "whichever side is the wider")
        expect(measure.form(headerWidth: 100, leading: 160, trailing: 200) == .icon, "less than the sides alone is still the icon form")
        // A wider font widens the names and moves the threshold with them.
        let wide = HeaderPageSwitch(terminalLabelWidth: 60, battleReportLabelWidth: 100, labelPadding: 15, iconSegmentWidth: 30)
        expect(wide.form(headerWidth: 590, leading: 160, trailing: 200) == .icon, "wider names need a wider header")
        expect(wide.form(headerWidth: 620, leading: 160, trailing: 200) == .labelled, "and take the labelled form from their own measure")
    }

    @Test static func theSwitchStandsInTheHeadersCentreWhateverTheSides() {
        expect(measure.x(headerWidth: 1000, leading: 160, trailing: 200, form: .labelled) == 405, "(1000 - 190) / 2")
        expect(measure.x(headerWidth: 1000, leading: 200, trailing: 160, form: .labelled) == 405, "the sides' widths don't move it")
        expect(measure.x(headerWidth: 1001, leading: 160, trailing: 200, form: .labelled) == 405, "on a whole point")
        expect(measure.x(headerWidth: 590, leading: 160, trailing: 200, form: .labelled) == 200, "still centred at the labelled form's threshold")
    }

    @Test static func aNarrowHeaderMovesTheSwitchClearOfTheButtons() {
        expect(measure.x(headerWidth: 460, leading: 160, trailing: 200, form: .icon) == 200, "centred while the wider side leaves it room")
        expect(measure.x(headerWidth: 430, leading: 160, trailing: 200, form: .icon) == 170, "then it gives way to the trailing buttons")
        expect(measure.x(headerWidth: 430, leading: 200, trailing: 160, form: .icon) == 200, "or to the leading ones")
        expect(measure.x(headerWidth: 340, leading: 160, trailing: 200, form: .icon) == 160, "and never stands over the leading ones")
    }

    private static func summary(_ counts: [(TrackerStatusKind, Int)]) -> DashboardSummary {
        DashboardSummary.make(statuses: counts.flatMap { Array(repeating: $0.0, count: $0.1) })
    }

    @Test static func theTallyHasTheFullestFormFirstAndNothingLast() {
        let forms = HeaderTally.forms(for: summary([(.working, 3), (.done, 2)]))
        expect(forms.first == HeaderTally.Form(style: .labelled, showsTotal: true, entries: summary([(.working, 3), (.done, 2)]).entries), "the first form is everything, labelled")
        expect(forms.last?.isEmpty == true, "the last form is empty")
    }

    @Test static func theTallyDropsLabelsThenTheTotalThenTheQuietStatuses() {
        let all = summary([(.working, 1), (.done, 1), (.blocked, 1), (.needsInput, 1), (.error, 1), (.idle, 1), (.stopped, 1)])
        let forms = HeaderTally.forms(for: all)
        expect(forms.map(\.style) == [.labelled] + Array(repeating: .dot, count: forms.count - 1), "only the first form has labels")
        expect(forms.map(\.showsTotal).prefix(3) == [true, true, false], "the total goes after the labels")
        expect(forms.dropFirst(3).allSatisfy { !$0.showsTotal }, "no later form has the total")
        let counts = forms.map(\.entries.count)
        expect(counts == [7, 7, 7, 6, 5, 4, 3, 2, 1, 0], "then one status fewer each form, got \(counts)")
        let lastWithEntries = forms.last { !$0.entries.isEmpty }
        expect(lastWithEntries?.entries.map(\.label) == ["Working"], "the quiet statuses go first: Working is the last kept, got \(String(describing: lastWithEntries?.entries.map(\.label)))")
        let six = forms.first { $0.entries.count == 6 && !$0.showsTotal }
        expect(six?.entries.map(\.label) == ["Working", "Done", "Blocked", "Needs input", "Error", "Idle"], "Stopped is dropped first")
    }

    @Test static func aTallyWithNoSessionsKeepsTheTotalAndNothing() {
        let forms = HeaderTally.forms(for: summary([]))
        expect(forms.count == 2, "an empty page has the total's form and the empty one, got \(forms.count)")
        expect(try forms.at(0).showsTotal && forms.at(0).entries.isEmpty, "the first is the bare total")
        expect(try forms.at(1).isEmpty, "the last is empty")
    }
}
