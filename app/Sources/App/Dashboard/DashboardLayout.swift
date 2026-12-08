import AppKit
import SwiftUI

/// The Dashboard's geometry, every number in one place. The page is a list of groups (a master's row, its workers' rows under
/// it) beside a fixed Quest panel. A row is three columns: the plate and the model pill under it, the state line over the
/// text, and the pull requests the session watches.
enum DashboardLayout {
    /// The page's margin to the window's edges, and the gap between the list and the Quest panel.
    static let inset = Space.section
    static let columnGap = Space.section

    /// The plate column: the master plate's canvas width, with the room its agent badge takes left of the disc. A worker's plate
    /// stands `workerIndent` in and ends where the master's does.
    static let plateWidth = TrackerMasterPlate.canvasSize.width
    static let plateLead = Space.item
    static let workerIndent: CGFloat = 50
    static var plateColumnWidth: CGFloat { plateLead + plateWidth }
    static var workerPlateWidth: CGFloat { plateWidth - workerIndent }

    /// The pull request column's width, and the Quest panel's.
    static let pullRequestColumnWidth: CGFloat = 300
    static let questPanelWidth: CGFloat = 330

    /// A row's padding, the gap between a row's columns, and the gap between its parts in a column.
    static let rowPadding = Space.item
    static let columnSpacing = Space.item
    static let partSpacing = Space.row
    static let groupSpacing = Space.item
    static let groupRadius = Token.Radius.card
    static let rowRadius = Token.Radius.control

    /// The model pill under a plate: a capsule with an outline and no fill, a circle at its leading end (as tall as the capsule)
    /// holding the brain glyph, then the text. `pillPadding` is the text's trailing margin, `pillGap` the circle's to the text.
    static let pillHeight: CGFloat = 20
    static let pillPadding = Space.item
    static let pillGap = Space.row
    /// The brain in its circle, 12.5 of 20 as the design draws it (10 read as a plus in a circle). Off the 5s on purpose: the design's size.
    static let pillGlyphDiameter: CGFloat = 12.5

    /// The filter bar above the list: the Action chip and the funnel, ending where the pull request column does.
    static let filterBarHeight = ControlHeight.compact
    static let filterBarSpacing = Space.item
    static let filterBarGap = Space.item

    /// The state line: the clock, the age, then the state label and the turn's time.
    static let clockSide: CGFloat = 15
    static let stateLineHeight = ControlHeight.compact

    /// The Quest panel's inner margin and the gap between its tabs, its filter and its list.
    static let questInset = PanelMetrics.contentInset
    static let questSpacing = Space.item

    /// The clock glyph's face is a ring; its hands run from the centre up and to the right, as fractions of the face.
    static func clockHands(in side: CGFloat) -> Path {
        var path = Path()
        let centre = CGPoint(x: side / 2, y: side / 2)
        path.move(to: CGPoint(x: centre.x, y: side * 0.25))
        path.addLine(to: centre)
        path.addLine(to: CGPoint(x: side * 0.7, y: side * 0.6))
        return path
    }
}
