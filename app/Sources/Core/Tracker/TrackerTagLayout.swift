/// Geometry shared by the avatar slot and the standalone selected-session-tag preview.
public enum TrackerTagLayout {
    /// The idle figure's height in sprite pixels above its sole, from the foot row (the row of its lowest boot pixel) to its top
    /// opaque row. Row `r` spans `[foot - r, foot - r + 1)` pixels above the sole, so its top edge is `footRow - topRow + 1` up.
    public static func figureHeight(topRow: Int, footRow: Int) -> Int {
        footRow - topRow + 1
    }

    /// The height the avatar slot reserves: the tallest figure, rounded up to a whole `step`.
    public static func reservedHeight(tallestFigure: Int, step: Int) -> Int {
        (tallestFigure + step - 1) / step * step
    }
}
