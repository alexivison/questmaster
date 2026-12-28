import Foundation

/// The size of a sheet that follows its window (Settings and the Quest Log): the window's size times `windowRatio`
/// (Notion's settings modal takes 71% of its window's width and 88% of its height), at least `minimum` (a smaller window
/// scales the sheet down through the modal host's fit) and never more than the room. No room is the minimum.
public enum WindowSheetSize {
    public static let minimum = CGSize(width: 1000, height: 760)
    public static let windowRatio = CGSize(width: 0.71, height: 0.88)

    /// `room` is the window less the modal `margin` on each side, so the window is the room plus that margin.
    public static func fitting(room: CGSize?, margin: CGFloat) -> CGSize {
        guard let room else {
            return minimum
        }
        let wanted = CGSize(
            width: (room.width + 2 * margin) * windowRatio.width,
            height: (room.height + 2 * margin) * windowRatio.height
        )
        return CGSize(
            width: max(minimum.width, min(room.width, wanted.width).rounded(.down)),
            height: max(minimum.height, min(room.height, wanted.height).rounded(.down))
        )
    }
}
