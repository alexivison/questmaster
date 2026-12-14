import SwiftUI

/// The plates' geometry in points, drawn at 1x from `Type=Type3.svg` (the master, 279 x 79) and `Type=Worker.svg`
/// (233 x 44; the worker's own numbers are `WorkerPlateDesign`'s). Nothing scales, and the paths are the SVGs' own, drawn
/// in their order, so every edge, ornament and strip lands where the SVG's raster has it. A plate's canvas is its SVG;
/// the master's moves onto whole points.
///
/// A plate's row is the disc's outer diameter tall (the master's 50, the worker's 40), and the gaps in the list run
/// disc edge to disc edge. The master's disc spans 0-50 on the 5pt grid. Each SVG keeps 2 points around its disc for the
/// crown pieces or the filters, so a canvas starts 2 points above its row; the master's art moves 2 left too, so its side
/// diamond and crown pieces reach past the row's left edge, which the canvases' bleed allows. Under the master, a row of
/// the workers' circles sits `Space.row` below the disc's row or the cast row, when open.
enum TrackerPlateDesign {
    /// The master SVG sits this far off whole points in x and y, a resize slip in the design file. The plate draws
    /// every one of its layers shifted back, with the shapes and sizes as drawn.
    static let svgSlip: CGFloat = 0.1739
    /// How far each SVG's disc sits inside its canvas, and so how far a canvas starts above its row; each plate's art
    /// moves this far left too, so its disc starts at the row's portrait column.
    static let svgDiscInset: CGFloat = 2
    /// How far past the master's row its hit shape reaches above and below: the crown pieces' 2.17.
    static let topLevelHitOutset: CGFloat = 3

    /// Where a plate's text starts: `gap` past its disc's round edge (`Space.row` on the plates). The side diamonds
    /// aren't counted (their borders aren't uniform), and the discs' edges sit on the 5pt grid, so the text does too.
    static func textX(afterDisc disc: Path, gap: CGFloat = Space.row) -> CGFloat {
        disc.boundingRect.maxX + gap
    }

    /// Canvas sizes, and the rows' sizes. The plate's right edge limits how many worker circles fit.
    /// The master's canvas stops under the crown pieces; the circles are drawn apart. Only the straight SVG runs shorten.
    static let plateWidth: CGFloat = 250
    static let topLevelSize = CGSize(width: plateWidth, height: ControlHeight.row)
    static let topLevelArtSize = CGSize(width: plateWidth + Space.row, height: 55)
    /// The raw paths retain their previous right edges; moving their caps preserves the discs and corner curves.
    static let masterBodyShortening: CGFloat = 260 - plateWidth

    /// Room around a canvas for the plate band, the art past its edges (the master's side diamond reaches 2 past
    /// x = 0) and the body's and disc's raised shadow (`Elevation.raised.bleed`, 7.5), so no layer clips them. Only the
    /// layers grow with it: each is offset back by it, so nothing on the plate moves.
    static let silhouetteMargin = Space.item
    /// The visible width of a plate band past the plate's edge.
    static let glowBandWidth: CGFloat = 2

    /// The master's portrait centre in row points, and its outer diameter: the SVG's disc path radius plus half its stroke
    /// (23.5 + 1.5). The centre sits on whole points and the diameter is even, so the portrait's frame starts on whole
    /// points too.
    static let topLevelPortraitCenter = CGPoint(x: 25, y: 25)
    static let topLevelDiscDiameter: CGFloat = 50
    /// The agent logo inside each portrait, 0.6 of its disc: 30 of the master's 50, 24 of the worker's 40, and 15 of a
    /// worker circle's 25. Each sits on whole points in its disc, so the worker's stays 24: a 25 would centre on a
    /// half point in the 40 disc and blur at 1x.
    static let logoShare: CGFloat = 0.6
    static let topLevelLogoSide = topLevelDiscDiameter * logoShare
    static let workerCircleLogoSide = workerCircleDiameter * logoShare

    /// The attached session's dot (`TrackerAttachedDot`): a filled circle `Space.row` across in the project colour, its centre
    /// `Space.item` left of the disc's left edge and level with the disc's centre, which is also the master's side diamonds'.
    /// A master's dot reaches 12.5 left of its row, into the gutter the list's leading padding leaves (`Space.section`), past
    /// the canvas the art is drawn in. The dot is no part of the plate's band or hit shape.
    static let attachedDotDiameter = Space.row
    static let attachedDotInset = Space.item

    /// A portrait's agent badge: a circle in the disc's fill with a 1pt `lineSoftSubtle` border, as big as a worker's circle
    /// (25) and holding the agent's logo at the same 0.6 (15). Its edge sits `badgeOverhang` (5) outside the disc on the
    /// left and the same below it, on the master's disc and the worker's alike, so its frame starts on whole points.
    static let badgeDiameter = workerCircleDiameter
    static let badgeOverhang = Space.row
    static let badgeLogoSide = badgeDiameter * logoShare
    /// How much of its own colour a class portrait or familiar keeps; the rest is washed toward the panel's colour, so the
    /// art sits in the theme and the plate's text leads. The disc behind the figure is `discFill`.
    static let portraitStrength = 0.8
    /// A portrait disc's fill, a step darker than the plates so the figure stands out; the agent badge and the
    /// selected-session panel's disc take it too.
    static let discFill = AppPalette.window

    /// The workers' circles are 25 points across with 5 between.
    static let workerCircleDiameter: CGFloat = 25
    static let workerCircleGap = Space.row
    static let workerCircleStroke: CGFloat = 1.5
    /// A worker circle's status ring and glow: centred on the circle, the stroke's path 0.75 inside its edge.
    static let workerCircleStatus = TrackerPortraitStatusGeometry(
        center: CGPoint(x: workerCircleDiameter / 2, y: workerCircleDiameter / 2),
        pathRadius: (workerCircleDiameter - workerCircleStroke) / 2,
        stroke: workerCircleStroke
    )
    /// The "+N" circle's count, 11 points, its baseline in the circle's own points.
    static let workerCircleCountBaseline: CGFloat = 16.4

    /// Each text line's baseline in canvas points, as the SVG sets it: the master's project name in its tab, the title
    /// and time on the title strip (the time half a point higher), and the snippet on the band below. Each centres its
    /// cap height in its strip, so most sit on half points, which snap half a pixel up at 1x.
    static let topLevelProjectBaseline: CGFloat = 13.5
    static let topLevelTitleBaseline: CGFloat = 31.5
    static let topLevelTimeBaseline: CGFloat = 31
    static let topLevelSnippetBaseline: CGFloat = 47.5

    static let topLevel = topLevel(plateWidth: plateWidth)

    /// The master plate with its right edge `plateWidth` from the row's left edge: only the straight runs lengthen or shorten (the
    /// Dashboard's pane stretches it across its width).
    /// The Dashboard pane's plate (`docked`) has a taller, bordered tab; the tracker's is the SVG's.
    static func topLevel(plateWidth: CGFloat, docked: Bool = false) -> TrackerPlateArtwork {
        var artwork = TrackerPlateArtwork(
        size: CGSize(width: plateWidth + Space.row, height: topLevelArtSize.height),
        shorteningBy: 260 - plateWidth,
        tab: docked ? TrackerPlateShapes.masterTabTall : TrackerPlateShapes.masterTab,
        body: TrackerPlateShapes.masterBody,
        titleStrip: TrackerPlateShapes.masterTitleStrip,
        bar: TrackerPlateShapes.masterBar,
        snippetStrip: nil,
        disc: TrackerPlateDisc(center: CGPoint(x: 27.1738, y: 27.1739), radius: 23.5, stroke: 3),
        ornaments: TrackerPlateShapes.masterOrnaments,
        offset: CGSize(width: -svgSlip - svgDiscInset, height: -svgSlip)
        )
        if docked {
            artwork.tabInterior = TrackerPlateShapes.parse(
                TrackerPlateShapes.masterTabTallInterior, shorteningBy: 260 - plateWidth, dx: -svgSlip - svgDiscInset, dy: -svgSlip
            )
        }
        return artwork
    }

    /// The project name's and id's baseline in that plate's taller tab (14 inside its border): their 8.5 of ink centred in it.
    static let dockedProjectBaseline: CGFloat = 12.5
}

extension TrackerPlateDesign {
    /// The old selected-session panel's portrait (`Selected Session.svg`): its disc and its ring, with the diamonds at the four compass
    /// points. The Battle Report draws a master's round portrait in it. The disc's outer edge is 70 across and its centre (38, 38): the
    /// ornaments sit as the Battle Report's designs draw them round a 70 disc, so a 70 portrait draws them at scale 1. The disc's stroke is the 3
    /// the plates' discs have; the status ring sits `panelStatusInset` inside where it does on them. Only the disc
    /// and the ornaments are used: the panel's strips are the shapes the artwork needs a path for.
    static let panelPortrait = TrackerPlateArtwork(
        size: CGSize(width: 76, height: 76),
        shorteningBy: 0,
        tab: TrackerPlateShapes.panelTab,
        body: TrackerPlateShapes.panelBody,
        titleStrip: TrackerPlateShapes.panelTitleStrip,
        bar: TrackerPlateShapes.panelBar,
        snippetStrip: nil,
        disc: TrackerPlateDisc(center: CGPoint(x: 38, y: 38), radius: 33.5, stroke: 3),
        ornaments: TrackerPlateShapes.panelOrnaments,
        offset: .zero,
        statusInset: panelStatusInset,
        statusRingWidth: panelRingWidth
    )

    /// How far this portrait's status ring sits inside where the plates' discs put it. The panel's ornaments are drawn over the ring and
    /// include a rim in the frame's line colour from about 31 out (the disc's path is at 33.5, its stroke 3 wide), so a ring at the plates'
    /// 30.25 to 33.5 showed only its inner three quarters of a point: a hairline. Moved in by 1, the ring's 2 points all show, from 29 to 31,
    /// against the rim. The tracker's plates have no such rim over their rings and keep `statusInset` 0.
    static let panelStatusInset: CGFloat = 1
    /// How much of this portrait's status ring shows: 3 where the plates show 2. The Battle Report's list draws it at 50 of its 70
    /// (scale 5/7), so 2 points show there as 1.4, thinner than a worker's ring (2 at its 40, scale 1); 3 shows 2.1 at 50 and 3 at the
    /// pane's 70. It grows inward from the rim, so it stays clear of the ornaments: the ring runs 28 to 31 of the 35.
    static let panelRingWidth: CGFloat = 3
}

/// The health pips on a plate's narration row (`TrackerHealthPips`): ten equal pips with small gaps from the disc's right
/// edge to the row's right edge, and before them a reserve pip behind the disc that stays lit at 0. The session banner
/// draws the same ten pips across its project bar.
enum TrackerHealthPipsMetrics {
    static let gap = Token.Size.hairline
}

/// A portrait disc in its SVG's coordinates: the stroke's path radius and width. Its fill reaches the stroke's outer edge.
struct TrackerPlateDisc {
    let center: CGPoint
    let radius: CGFloat
    let stroke: CGFloat
}

/// The SVGs' filters, which CoreSVG does not draw: each is an edge `depth` points deep (the filter's erode or dilate
/// radius), blurred by `blur` (its standard deviation), in `color`.
struct TrackerPlateShadow {
    let depth: CGFloat
    let blur: CGFloat
    let color: Color

    init(depth: CGFloat, blur: CGFloat, opacity: CGFloat) {
        self.init(depth: depth, blur: blur, color: AppPalette.shadow.swiftUI.opacity(opacity))
    }

    init(depth: CGFloat, blur: CGFloat, color: Color) {
        self.depth = depth
        self.blur = blur
        self.color = color
    }

    /// The strips' and the bar's inner shadows.
    static let strip = TrackerPlateShadow(depth: 0.5, blur: 0.25, opacity: 0.15)
    /// The disc's inner shadow. The body's and the disc's drop shadows are `Elevation.raised`.
    static let discInner = TrackerPlateShadow(depth: 4, blur: 0.25, opacity: 0.15)
    /// The title's and the snippet's drop shadow: a point down, blurred by half a point.
    static let textDrop: CGFloat = 1
    static let textBlur: CGFloat = 0.5
    static let textOpacity: CGFloat = 0.25
}

extension GraphicsContext {
    /// An SVG inner shadow: the shape's edge, `depth` points deep, blurred.
    func fillInnerShadow(_ shape: Path, _ shadow: TrackerPlateShadow) {
        drawLayer { clipped in
            clipped.clip(to: shape)
            clipped.drawLayer { blurred in
                blurred.addFilter(.blur(radius: shadow.blur))
                blurred.stroke(shape, with: .color(shadow.color), lineWidth: 2 * shadow.depth)
            }
        }
    }

    /// A `Recess` token's inner shadow, drawn as the SVG filters' are.
    func fillInnerShadow(_ shape: Path, _ recess: Recess) {
        fillInnerShadow(shape, TrackerPlateShadow(depth: recess.depth, blur: recess.sigma, color: recess.color.swiftUI))
    }

    /// An SVG drop shadow with no offset: the shape's edge, `depth` points out, blurred. Drawn under the shape, which
    /// covers its inner half.
    func fillOuterShadow(_ shape: Path, _ shadow: TrackerPlateShadow) {
        drawLayer { blurred in
            if shadow.blur > 0 {
                blurred.addFilter(.blur(radius: shadow.blur))
            }
            blurred.stroke(shape, with: .color(shadow.color), lineWidth: 2 * shadow.depth)
        }
    }
}

/// One plate's paths, in canvas points: the master's project tab, the body, the title strip, and the band under it (the
/// master's project bar or the worker's snippet strip), then the disc and the ornaments.
struct TrackerPlateArtwork {
    let size: CGSize
    /// The plate's right edge from the row's left edge: the canvas keeps `Space.row` of art past it.
    var plateWidth: CGFloat { size.width - Space.row }
    let tab: Path?
    let body: Path
    let titleStrip: Path
    let bar: Path?
    let snippetStrip: Path?
    /// The Dashboard pane's tab inside its border, painted over the tab in the border colour; nil leaves the tab as it is, borderless.
    var tabInterior: Path?
    /// The disc's stroke path, and its outer edge, which its fill and shadows follow.
    let disc: Path
    let discEdge: Path
    let discStroke: CGFloat
    /// The part of the disc its stroke covers.
    let discRing: Path
    /// The circle the portrait's picture shows in: the disc's outer circle less its stroke, which covers the picture's rim (a status ring, when
    /// there is one, covers more of it).
    var pictureFrame: CGRect { discEdge.boundingRect.insetBy(dx: discStroke, dy: discStroke) }
    let ornaments: [(role: TrackerPlateShapes.Role, path: Path)]
    /// Where the disc's status ring and glow sit. The ring is drawn under the disc's stroke and the ornaments, and the geometry's ring runs
    /// from `ringWidth` inside the stroke's inner edge out to the stroke's path (`init`'s `statusInset` moves it in).
    let statusGeometry: TrackerPortraitStatusGeometry
    /// The attached-session dot, in canvas points. It reaches left of the canvas, so it is drawn in its own layer rather than
    /// the silhouette layers, which clip at the margin.
    let attachedDot: Path
    /// The band a selection, a hover or a recolour hint fills, in the silhouette layer's coordinates (canvas plus the
    /// silhouette margin).
    let glow: CGPath

    /// Every coordinate is the SVG's, moved by `offset`.
    init(
        size: CGSize,
        shorteningBy: CGFloat,
        tab: String?,
        body: String,
        titleStrip: String,
        bar: String?,
        snippetStrip: String?,
        disc: TrackerPlateDisc,
        ornaments: [TrackerPlateShapes.Piece],
        offset: CGSize,
        statusInset: CGFloat = 0,
        statusRingWidth: CGFloat = TrackerPortraitStatusGeometry.defaultRingWidth
    ) {
        func parse(_ d: String) -> Path {
            TrackerPlateShapes.parse(d, shorteningBy: shorteningBy, dx: offset.width, dy: offset.height)
        }
        self.size = size
        self.tab = tab.map(parse)
        self.body = parse(body)
        self.titleStrip = parse(titleStrip)
        self.bar = bar.map(parse)
        self.snippetStrip = snippetStrip.map(parse)
        let center = CGPoint(x: disc.center.x + offset.width, y: disc.center.y + offset.height)
        self.disc = Path(ellipseIn: CGRect(x: center.x - disc.radius, y: center.y - disc.radius, width: disc.radius * 2, height: disc.radius * 2))
        let edge = disc.radius + disc.stroke / 2
        self.discEdge = Path(ellipseIn: CGRect(x: center.x - edge, y: center.y - edge, width: edge * 2, height: edge * 2))
        let dotRadius = TrackerPlateDesign.attachedDotDiameter / 2
        let dotCenterX = center.x - edge - TrackerPlateDesign.attachedDotInset
        self.attachedDot = Path(ellipseIn: CGRect(
            x: dotCenterX - dotRadius, y: center.y - dotRadius,
            width: TrackerPlateDesign.attachedDotDiameter, height: TrackerPlateDesign.attachedDotDiameter
        ))
        self.discStroke = disc.stroke
        self.discRing = Path(self.disc.cgPath.copy(strokingWithWidth: disc.stroke, lineCap: .butt, lineJoin: .miter, miterLimit: 10))
        self.statusGeometry = TrackerPortraitStatusGeometry(center: center, pathRadius: disc.radius - statusInset, stroke: disc.stroke, ringWidth: statusRingWidth)
        self.ornaments = ornaments.map { (role: $0.role, path: parse($0.d)) }

        let reaches: [(Path, CGFloat)] = [self.tab, self.body].compactMap { $0.map { ($0, 0) } } + [(self.discEdge, 0)]
            + self.ornaments.map { ($0.path, 0) }
        let margin = TrackerPlateDesign.silhouetteMargin
        let band = TrackerPlateDesign.glowBandWidth
        let combined = CGMutablePath()
        for (part, reach) in reaches {
            let stroked = part.cgPath.copy(strokingWithWidth: 2 * (reach + band), lineCap: .round, lineJoin: .round, miterLimit: 10)
            combined.addPath(stroked, transform: CGAffineTransform(translationX: margin, y: margin))
        }
        self.glow = combined
    }
}

extension TrackerPlateArtwork: Equatable {
    /// By the parsed paths: every other path is made from these.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.size == rhs.size && lhs.tabInterior == rhs.tabInterior && lhs.tab == rhs.tab && lhs.body == rhs.body && lhs.titleStrip == rhs.titleStrip
            && lhs.bar == rhs.bar && lhs.snippetStrip == rhs.snippetStrip && lhs.disc == rhs.disc
            && lhs.discStroke == rhs.discStroke
            && lhs.ornaments.elementsEqual(rhs.ornaments) { $0.role == $1.role && $0.path == $1.path }
    }
}
