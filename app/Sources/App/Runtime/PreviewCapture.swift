#if DEBUG
import AppKit

/// Dev-only: the capture the recorders share. The plain offscreen snapshot cannot see what Core Animation runs itself.
@MainActor
enum PreviewCapture {
    /// `layer` as Core Animation is showing it right now, its presentation layers rendered into an sRGB bitmap of `size`
    /// points at `scale`. The bitmap's y runs up; `flipped` runs it down, as a hosting view's content does. `prepare`
    /// then places the layer in it.
    static func image(
        of layer: CALayer, size: CGSize, scale: CGFloat = 1, flipped: Bool = false, prepare: (CGContext) -> Void = { _ in }
    ) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.scaleBy(x: scale, y: scale)
        if flipped {
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
        }
        prepare(context)
        (layer.presentation() ?? layer).render(in: context)
        return context.makeImage()
    }
}
#endif
