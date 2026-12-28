import AppKit
import QuestmasterCore

/// Geometry for the action bar header, from the design's `Main Chat Header.svg`: a scooped panel over the terminal
/// column, its 30pt buttons `Space.item` from its top and bottom and `Space.section` in from its ends. The page switch
/// (Terminal | Battle Report) stands in the centre. At each end the buttons stand in two groups, a 1pt seam between the
/// buttons of a group and `Space.item` between the groups: the outer group shows and hides the sections on that side,
/// the inner one holds commands (`HeaderButtons.on` says which, per page). While the Battle Report shows, its session tally
/// takes the room between the switch and the trailing groups.
enum ActionBarMetrics {
    static let height = ControlHeight.row
    /// The scooped corners' radius: the dock panels' 25 would round off a 50pt bar's whole ends.
    static let scoopRadius: CGFloat = 13
    /// The square step at each end of that scoop: the panels' 5 scaled to 13, rounded to a whole point.
    static let scoopStep: CGFloat = 3
    static let buttonSize = ControlHeight.control
    static let buttonRadius = Token.Radius.hairline
    static let endInset = Space.section
    /// Buttons in a group nearly touch: one point apart.
    static let buttonSeam: CGFloat = 1
    static let groupGap = Space.item
    /// The least room between the page switch and the buttons either side of it.
    static let switchGap = Space.item
    /// The room between the page switch and the tally, and the least between the tally and the trailing buttons.
    static let tallyGap = Space.section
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

    /// The room a side's groups keep from their end of the header: the end inset, the groups, `groupGap` apart, and the least gap before the switch.
    static func sideRoom(_ groups: [[HeaderButton]]) -> CGFloat {
        endInset + groups.map { groupWidth(buttons: $0.count) }.reduce(0, +) + CGFloat(max(0, groups.count - 1)) * groupGap + switchGap
    }

    private static func groupWidth(buttons: Int) -> CGFloat {
        CGFloat(buttons) * buttonSize + CGFloat(buttons - 1) * buttonSeam
    }
}
