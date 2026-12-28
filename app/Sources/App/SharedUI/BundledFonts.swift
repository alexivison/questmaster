import AppKit
import CoreText

/// The fonts the app ships (`Resources/Fonts`, each family beside its OFL licence, unmodified from Google Fonts'
/// repository), registered for this process alone on first use: nothing is installed on the Mac. A character a font has
/// no glyph for falls back through Core Text's own cascade.
enum BundledFonts {
    private static let registered: Void = {
        guard let folder = AppSymbolStyle.resourceBundle().resourceURL?.appendingPathComponent("Fonts", isDirectory: true),
              let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else {
            return
        }
        for case let file as URL in files where file.pathExtension == "ttf" {
            CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
        }
    }()

    /// The bundled face with this PostScript name, nil when it can't load.
    static func font(_ name: String, size: CGFloat) -> NSFont? {
        _ = registered
        return NSFont(name: name, size: size)
    }
}
