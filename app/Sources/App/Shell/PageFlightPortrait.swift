import AppKit
import QuestmasterCore
import SwiftUI

/// A master's portrait as the page flight draws it: the disc, drawn by the same code that draws it on the Battle Report's rows
/// (`TrackerPortraitDisc.drawDisc`, scaled as `TrackerPortraitOnly` scales it), so its picture carries the same wash and the same clip. One bitmap a
/// session per flight, drawn once at the backing scale; the flying layer shows the part of it inside the disc's stroke (`FlightPortrait.visibleShare`).
struct FlightPortrait {
    let image: CGImage
    /// The disc's outer diameter in points: the bitmap's side. Both ends of a flight draw the disc this wide (a tracker plate's and a row's alike).
    let diameter: CGFloat

    /// The share of the disc's width that shows inside the stroke at a place where the picture's circle is `picture` wide.
    func visibleShare(of picture: CGFloat) -> CGFloat {
        picture / diameter
    }

    @MainActor
    static func render(_ portrait: SessionPortrait, scale: CGFloat) -> FlightPortrait? {
        let artwork = TrackerPlateDesign.panelPortrait
        let disc = artwork.discEdge.boundingRect
        let side = DashboardLayout.masterPortraitDiameter
        let factor = side / disc.width
        let canvas = Canvas { context, _ in
            context.scaleBy(x: factor, y: factor)
            context.translateBy(x: -disc.minX, y: -disc.minY)
            TrackerPortraitDisc.drawDisc(&context, artwork: artwork, portrait: portrait)
        }
        .frame(width: side, height: side)
        let renderer = ImageRenderer(content: canvas)
        renderer.scale = scale
        return renderer.cgImage.map { FlightPortrait(image: $0, diameter: side) }
    }
}
