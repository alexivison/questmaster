import AppKit
import QuestmasterCore

/// Geometry for the action bar header, from the design's `Main Chat Header.svg`: a scooped panel over the terminal
/// column, its 30pt buttons `Space.item` from its top and bottom and `Space.section` in from its ends. The tracker
/// toggle sits alone at the leading end. The rest sit at the trailing end in two groups, a 1pt seam between
/// the buttons of a group and `Space.item` between the groups, with the caffeinate toggle `Space.section` past them.
/// The first trailing group is New Session, Quest Log, New Quest and Settings; the second is Artifacts, Worker Log and Watcher. While the Battle Report
/// shows, the header carries only what works on it (`HeaderButtons.on`): no tracker toggle, and the second group is Artifacts and the right column's toggle.
/// The page switch (Terminal | Battle Report) sits after the tracker toggle, `toggleGap` past it; while the Battle Report shows, its session
/// tally takes the room between the switch and the trailing groups.
enum ActionBarMetrics {
    static let height = ControlHeight.row
    /// The scooped corners' radius: the dock panels' 25 would round off a 50pt bar's whole ends.
    static let scoopRadius: CGFloat = 13
    /// The square step at each end of that scoop: the panels' 5 scaled to 13, rounded to a whole point.
    static let scoopStep: CGFloat = 3
    static let buttonSize = ControlHeight.control
    static let buttonRadius = Token.Radius.hairline
    /// The header's top and bottom to its buttons: they sit centred.
    static let buttonInset = (height - buttonSize) / 2
    static let endInset = Space.section
    /// Buttons in a group nearly touch: one point apart.
    static let buttonSeam: CGFloat = 1
    static let groupGap = Space.item
    static let toggleGap = Space.section
    /// The working spinner traces the button's 1pt border.
    static let spinnerStroke: CGFloat = 1

    /// Every button's glyph is a square of this side, centred in its button. At 25 the keylined set's ink is the SF symbols'
    /// to 3.2pt mean over the eight buttons (20 was 4.6; 24 is equal on the mean and was left off the 5s).
    static let iconSide: CGFloat = 25

    /// The page switch is a capsule as high as a button. A name sits `switchLabelPadding` in from its segment's edge; an icon segment is as wide as it is
    /// high, so the capsule's ends are round.
    static let switchHeight = buttonSize
    static let switchLabelPadding: CGFloat = 15
    static let switchIconSegment = buttonSize
    /// The tally's dot, the room between a dot and its count, and between two entries.
    static let tallyDotDiameter: CGFloat = 8
    static let tallyDotGap = Space.row
    static let tallyEntryGap = Space.item

    /// The trailing buttons' width on `page`: its groups, `groupGap` apart, and the buttons after them, each `toggleGap` past the one before.
    static func trailingWidth(on page: HeaderPageSwitch.Page) -> CGFloat {
        let layout = HeaderButtons.on(page)
        let groups = layout.groups.map { groupWidth(buttons: $0.count) }.reduce(0, +) + CGFloat(max(0, layout.groups.count - 1)) * groupGap
        return groups + CGFloat(layout.trailing.count) * (toggleGap + buttonSize)
    }

    /// Everything in the header but the page switch on `page`, for the width the switch's two forms are chosen from: the two end insets, the leading
    /// buttons (the tracker toggle, on the terminal page only) and the gap after them, the trailing buttons, and the least gap kept between the
    /// switch and them.
    static func contentBesideSwitch(on page: HeaderPageSwitch.Page) -> CGFloat {
        let layout = HeaderButtons.on(page)
        let leading = layout.leading.isEmpty ? 0 : CGFloat(layout.leading.count) * buttonSize + toggleGap
        return 2 * endInset + leading + toggleGap + trailingWidth(on: page)
    }

    private static func groupWidth(buttons: Int) -> CGFloat {
        CGFloat(buttons) * buttonSize + CGFloat(buttons - 1) * buttonSeam
    }
}
