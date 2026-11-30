import Foundation

public enum TrackerSpriteRole: String, CaseIterable {
    case master
    case worker
    case company

    public var preferenceKey: String { "Questmaster.TrackerSpriteSize.\(rawValue)" }

    public func size(in defaults: UserDefaults) -> TrackerSpriteSize {
        defaults.string(forKey: preferenceKey).flatMap(TrackerSpriteSize.init(rawValue:)) ?? .standard
    }

    public func save(_ size: TrackerSpriteSize, in defaults: UserDefaults) {
        defaults.set(size.rawValue, forKey: preferenceKey)
    }
}

public enum TrackerSpriteSize: String, CaseIterable {
    case small
    case standard
    case large

    public func stepped(by delta: Int) -> Self {
        let sizes = Self.allCases
        let index = sizes.firstIndex(of: self) ?? 0
        return sizes[min(sizes.count - 1, max(0, index + delta))]
    }

    /// The existing 2x sizes are the middle steps. Round to whole backing pixels and use the largest
    /// such step that fits the available height when the tracker is short.
    public func pixelPoints(for role: TrackerSpriteRole, displayScale: CGFloat, maximum: CGFloat = .infinity) -> CGFloat {
        let devicePixels: CGFloat
        switch role {
        case .master, .worker:
            let standard: CGFloat = role == .master ? 1.5 : 1
            let preferred = standard + CGFloat((Self.allCases.firstIndex(of: self) ?? 1) - 1) * 0.5
            // Round Standard down on 1x displays so the default never uses more room than before.
            devicePixels = (preferred * displayScale).rounded(self == .standard ? .down : .toNearestOrAwayFromZero)
        case .company:
            // Small and Standard use different authored artwork at the same pixel size.
            devicePixels = self == .large ? 2 : 1
        }
        let availablePixels = (maximum * displayScale).rounded(.down)
        return max(1, min(devicePixels, availablePixels)) / displayScale
    }
}
