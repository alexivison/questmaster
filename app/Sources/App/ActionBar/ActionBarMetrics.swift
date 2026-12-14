import AppKit
import QuestmasterCore

/// Geometry for the action bar header, from the design's `Main Chat Header.svg`: a scooped panel over the terminal
/// column, its 30pt buttons `Space.item` from its top and bottom and `Space.section` in from its ends. The tracker
/// toggle sits alone at the leading end. The rest sit at the trailing end in two groups of three, a 1pt seam between
/// the buttons of a group and `Space.item` between the groups, with the caffeinate toggle `Space.section` past them.
/// The first trailing group is New Session, Quest Log, New Quest and Settings; the second is Artifacts, Worker Log and Watcher.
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

    /// The trailing buttons' width: the two groups, `groupGap` apart, and the caffeinate toggle `toggleGap` past them.
    static let trailingWidth: CGFloat = groupWidth(buttons: 4) + groupGap + groupWidth(buttons: 3) + toggleGap + buttonSize

    /// Everything in the header but the page switch, for the width the switch's two forms are chosen from: the two end insets, the tracker toggle and
    /// the gap after it, the trailing buttons, and the least gap kept between the switch and them.
    static let contentBesideSwitch: CGFloat = 2 * endInset + buttonSize + toggleGap + toggleGap + trailingWidth

    private static func groupWidth(buttons: Int) -> CGFloat {
        CGFloat(buttons) * buttonSize + CGFloat(buttons - 1) * buttonSeam
    }
}
