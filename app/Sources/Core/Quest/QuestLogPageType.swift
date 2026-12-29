import Foundation

/// The type on the Quest Log's page, which grows with the page: the description is `minBodySize` up to a page
/// `growthStart` wide and gains a point for each `widthPerPoint` more, up to `maxBodySize`. Whole points only, so the
/// glyphs stay crisp. The title and the dates keep their distance from it, and the lines and baselines follow its size.
public struct QuestLogPageType: Equatable {
    public static let minBodySize = 13.0
    public static let maxBodySize = 16.0
    static let growthStart = 500.0
    static let widthPerPoint = 200.0
    /// The size the design draws the page's text at: its baselines are given for this.
    static let designBodySize = 12.0
    static let lineHeightRatio = 1.4

    public let bodySize: Double
    public var titleSize: Double { bodySize + 2 }
    public var footerSize: Double { bodySize - 2 }
    public var bodyLineHeight: Double { (bodySize * Self.lineHeightRatio).rounded() }
    public var footerLineHeight: Double { (footerSize * Self.lineHeightRatio).rounded() }

    public init(pageWidth: Double) {
        let grown = Self.minBodySize + ((pageWidth - Self.growthStart) / Self.widthPerPoint).rounded(.down)
        bodySize = min(Self.maxBodySize, max(Self.minBodySize, grown))
    }

    /// A distance the design gives for its own text size, at this one.
    public func scaled(_ designLength: Double) -> Double {
        (designLength * bodySize / Self.designBodySize).rounded()
    }
}
