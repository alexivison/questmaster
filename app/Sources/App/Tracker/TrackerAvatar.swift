import AppKit
import ImageIO
import QuestmasterCore
import SwiftUI

enum TrackerAvatarMetrics {
    /// The fixed avatar slot spans the tracker column: the plates and the PR badge column, the same width as the session banner.
    static let slotWidth = TrackerListMetrics.columnWidth
    /// The tallest idle figures, in sprite pixels above their soles.
    @MainActor static let tallestFigureHeight = tallestFigure(.master)
    @MainActor static let tallestFamiliarHeight = tallestFigure(.familiar)
    @MainActor static let slotHeight = slotHeight(for: TrackerAvatarSizing())

    @MainActor private static func tallestFigure(_ kind: TrackerAvatarArtKind) -> Int {
        TrackerAvatarLibrary.sprites.values.filter { $0.kind == kind }.compactMap(\.idleFigureHeight).max() ?? 0
    }

    /// Keep one height across class and session switches at the current sizes.
    @MainActor static func slotHeight(for sizing: TrackerAvatarSizing) -> CGFloat {
        let height = max(CGFloat(tallestFigureHeight) * sizing.masterPixel, CGFloat(tallestFamiliarHeight) * sizing.workerPixel)
        return CGFloat(TrackerTagLayout.reservedHeight(tallestFigure: Int(height.rounded(.up)), step: Int(Space.row)))
    }

    @MainActor static func sizing(
        attached: TrackerSpriteSize,
        displayScale: CGFloat, height: CGFloat, shellCount: Int
    ) -> TrackerAvatarSizing {
        let shells = shellCount == 0 ? 0 : TrackerShellMetrics.height(for: shellCount) + Space.section + TrackerListMetrics.verticalPadding
        let plateRoom = TrackerPlateDesign.topLevelSize.height + TrackerListMetrics.firstSectionTopInset
        let used = TrackerListMetrics.headerHeight + plateRoom + TrackerListMetrics.avatarClearance
            + TrackerListMetrics.avatarBannerGap + SelectedSessionTagMetrics.height + shells
        // Keep larger sizes from taking any more room from the list than the original slot did in a short window.
        let maximumHeight = max(slotHeight, ((height - used) / Space.row).rounded(.down) * Space.row)
        return TrackerAvatarSizing(
            masterPixel: attached.pixelPoints(for: .master, displayScale: displayScale, maximum: maximumHeight / CGFloat(max(1, tallestFigureHeight))),
            workerPixel: attached.pixelPoints(for: .worker, displayScale: displayScale, maximum: maximumHeight / CGFloat(max(1, tallestFamiliarHeight))),
            displayScale: displayScale
        )
    }
}

struct TrackerAvatarSizing: Equatable {
    var masterPixel = TrackerAvatarDesign.pixelPoints
    var workerPixel = TrackerAvatarDesign.familiarPixelPoints
    var displayScale: CGFloat = 2
}

/// The defaults used by the standard 2x Tracker and the standalone avatar previews.
enum TrackerAvatarDesign {
    static let pixelPoints = TrackerSpriteSize.standard.pixelPoints(for: .master, displayScale: 2)
    static let familiarPixelPoints = TrackerSpriteSize.standard.pixelPoints(for: .worker, displayScale: 2)
    /// How long the lids stay down. A blink snaps shut and open, so no motion step applies.
    static let blinkClosedSeconds: TimeInterval = 0.15
    static let blinkIntervalSeconds: ClosedRange<TimeInterval> = 3...6
}

/// A track's frames as one discrete animation of a layer's contents.
enum TrackerAvatarFramesAnimation {
    /// Each frame shows from its step's start, over `duration`, once. The last key closes the cycle: a looping track's first frame,
    /// so it joins up, and otherwise the last frame, which holds. A discrete keyframe holds each value only up to the next key, so
    /// the closing frame gets a key of its own. A caller that cycles sets how long it repeats.
    static func make(images: [CGImage], track: TrackerAvatarTrack, duration: TimeInterval, looping: Bool) -> CAKeyframeAnimation? {
        guard images.count == track.steps.count, let first = images.first, let last = images.last else {
            return nil
        }
        let frames = CAKeyframeAnimation(keyPath: "contents")
        frames.values = images + [looping ? first : last]
        frames.keyTimes = (track.starts + [duration]).map { NSNumber(value: $0 / duration) }
        frames.calculationMode = .discrete
        frames.duration = duration
        return frames
    }
}

/// A named idle image and its corresponding painted blink stencil.
struct TrackerAvatarIdleFrameArt {
    let definition: TrackerAvatarBreathingFrame
    let image: CGImage
    let lids: CGImage?
}

/// A track of named idle PNGs as one discrete Core Animation loop.
private enum TrackerAvatarIdleFramesAnimation {
    static func make(images: [CGImage], durations: [TimeInterval]) -> CAKeyframeAnimation? {
        guard images.count == durations.count, let first = images.first,
              durations.allSatisfy({ $0.isFinite && $0 > 0 }) else {
            return nil
        }
        let period = durations.reduce(0, +)
        guard period.isFinite, period > 0 else {
            return nil
        }
        var starts: [TimeInterval] = []
        var start: TimeInterval = 0
        for step in durations {
            starts.append(start)
            start += step
        }
        let frames = CAKeyframeAnimation(keyPath: "contents")
        frames.values = images + [first]
        frames.keyTimes = (starts + [period]).map { NSNumber(value: $0 / period) }
        frames.calculationMode = .discrete
        frames.duration = period
        frames.repeatCount = .infinity
        return frames
    }
}

/// The app-wide decoded sprite cache. One byte-bounded, priority-aware LRU keeps the attached avatar and company ahead of speculative art.
enum TrackerAvatarCachePriority: Int, Hashable {
    case incidental = 0
    case speculativeCompany = 1
    case activeCompany = 2
    case directlySelectable = 3
    case attachedCompany = 4
    case attachedAvatar = 5
}

@MainActor
final class TrackerAvatarFrameCache {
    static let shared = TrackerAvatarFrameCache()
    static let maximumRetainedBytes = 128 * 1_048_576

    private struct Key: Hashable {
        let ownerID: UUID
        let name: String
    }

    private struct PoseKey: Hashable {
        let ownerID: UUID
        let pose: TrackerAvatarPose
    }

    private struct Entry {
        let image: CGImage
        let byteCount: Int
        let pose: TrackerAvatarPose?
        let affectsPreparedPose: Bool
        var priority: TrackerAvatarCachePriority
        var access: UInt64
    }

    private var entries: [Key: Entry] = [:]
    private var preparedPoses: Set<PoseKey> = []
    private var retainedBytes = 0
    private var accessClock: UInt64 = 0

    private init() {}

    var cachedFrameCount: Int {
        entries.count
    }

    var cachedByteCount: Int {
        retainedBytes
    }

    func image(ownerID: UUID, name: String) -> CGImage? {
        let key = Key(ownerID: ownerID, name: name)
        guard var entry = entries[key] else {
            return nil
        }
        entry.access = nextAccess()
        entries[key] = entry
        return entry.image
    }

    func frameCount(ownerID: UUID) -> Int {
        entries.keys.reduce(0) { $0 + ($1.ownerID == ownerID ? 1 : 0) }
    }

    func byteCount(ownerID: UUID) -> Int {
        entries.reduce(0) { $0 + ($1.key.ownerID == ownerID ? $1.value.byteCount : 0) }
    }

    func isPrepared(ownerID: UUID, pose: TrackerAvatarPose) -> Bool {
        preparedPoses.contains(PoseKey(ownerID: ownerID, pose: pose))
    }

    func setPriority(ownerID: UUID, priority: TrackerAvatarCachePriority) {
        setPriorities(ownerID: ownerID) { _ in priority }
    }

    func setPosePriorities(ownerID: UUID, priorities: [TrackerAvatarPose: TrackerAvatarCachePriority]) {
        setPriorities(ownerID: ownerID) { pose in pose.flatMap { priorities[$0] } ?? .incidental }
    }

    private func setPriorities(ownerID: UUID, resolve: (TrackerAvatarPose?) -> TrackerAvatarCachePriority) {
        for key in entries.keys.filter({ $0.ownerID == ownerID }) {
            guard var entry = entries[key] else { continue }
            let priority = resolve(entry.pose)
            if priority.rawValue > entry.priority.rawValue {
                entry.access = nextAccess()
            }
            entry.priority = priority
            entries[key] = entry
        }
        trimToLimit()
    }

    func insert(
        ownerID: UUID,
        name: String,
        image: CGImage,
        priority: TrackerAvatarCachePriority,
        pose: TrackerAvatarPose?,
        affectsPreparedPose: Bool = true
    ) {
        let key = Key(ownerID: ownerID, name: name)
        if var existing = entries[key] {
            existing.access = nextAccess()
            existing.priority = priority
            entries[key] = existing
            return
        }
        let byteCount = image.width * image.height * 4
        guard byteCount > 0, byteCount <= Self.maximumRetainedBytes else {
            return
        }
        entries[key] = Entry(image: image, byteCount: byteCount, pose: pose, affectsPreparedPose: affectsPreparedPose,
                             priority: priority, access: nextAccess())
        retainedBytes += byteCount
        trimToLimit()
    }

    func insertPrefetched(
        _ frames: [(name: String, image: CGImage)],
        ownerID: UUID,
        priority: TrackerAvatarCachePriority,
        pose: TrackerAvatarPose
    ) {
        for frame in frames {
            insert(ownerID: ownerID, name: frame.name, image: frame.image, priority: priority, pose: pose)
        }
        let poseKey = PoseKey(ownerID: ownerID, pose: pose)
        let allFramesRetained = frames.allSatisfy { entries[Key(ownerID: ownerID, name: $0.name)] != nil }
        if allFramesRetained {
            preparedPoses.insert(poseKey)
        } else {
            preparedPoses.remove(poseKey)
        }
    }

    private func trimToLimit() {
        while retainedBytes > Self.maximumRetainedBytes,
              let oldest = entries.min(by: { left, right in
                  if left.value.priority != right.value.priority {
                      return left.value.priority.rawValue < right.value.priority.rawValue
                  }
                  return left.value.access < right.value.access
              }) {
            entries.removeValue(forKey: oldest.key)
            retainedBytes -= oldest.value.byteCount
            if oldest.value.affectsPreparedPose, let pose = oldest.value.pose {
                preparedPoses.remove(PoseKey(ownerID: oldest.key.ownerID, pose: pose))
            }
        }
    }

    private func nextAccess() -> UInt64 {
        accessClock &+= 1
        return accessClock
    }
}

/// One session class's avatar: its `animation.json` and the art beside it in `Resources/Sprites/<class>/`. Art loads when it is first
/// drawn, or ahead of that when the tracker prefetches its poses (`prefetch`). Decoded frames live in the shared, byte-bounded LRU cache.
/// A class with no readable file has no sprites, and so no avatar.
@MainActor
final class TrackerAvatarSprites {
    let classID: String
    let animation: TrackerAvatarAnimation
    /// Whether these are a class's sprites or a familiar's, which sets how big a pixel draws in the attached slot.
    let kind: TrackerAvatarArtKind
    /// The idle figure's height in sprite pixels above its sole, read once when the class loads to size the shared slot.
    private(set) var idleFigureHeight: Int?
    private let folder: URL
    /// The folder of the shared calling-out bubble: `Sprites/shared`, for classes and familiars alike.
    private let bubbleFolder: URL
    /// The outline painted round each figure frame of this folder, or nil for none: a company's figure frames carry it, its effect layers and
    /// the worker slot's frames don't.
    private let outline: TrackerAvatarOutlineInk?
    private let cropCandidates: [String: TrackerCompanyCrop]
    private let outlineMasks: Data?
    private enum CropCheck {
        case checked(TrackerCompanyCrop?)
    }
    private var checkedCrops: [TrackerAvatarPose: CropCheck] = [:]
    private let defaultCachePriority: TrackerAvatarCachePriority
    private var posePriorities: [TrackerAvatarPose: TrackerAvatarCachePriority] = [:]
    private let cacheID = UUID()
    private var prefetchingPoses: Set<TrackerAvatarPose> = []
    private var demandedPoses: Set<TrackerAvatarPose> = []
    private var orderedDemand: [TrackerAvatarPose] = []
    private var attemptedPrefetchPoses: Set<TrackerAvatarPose> = []
    private var unprefetchablePoses: Set<TrackerAvatarPose> = []

    private struct PrefetchWork {
        let owner: TrackerAvatarSprites
        let poses: [TrackerAvatarPose]
        let priority: TrackerAvatarCachePriority
    }

    private static var prefetchQueue: [PrefetchWork] = []
    private static var activePrefetchWork = 0
    private static let maximumOutstandingPrefetchWork = 64
    private static let maximumConcurrentPrefetchWork = 1
    private static let maximumPosesPerPrefetchWork = 3
    private static let maximumPrefetchPoseBytes = 48 * 1_048_576

    /// The current background prefetch queue size, including the active work item. Used by deterministic avatar cache checks.
    static var outstandingPrefetchWork: Int {
        prefetchQueue.count + activePrefetchWork
    }

    #if DEBUG
    static var queuedPrefetchForTesting: [(TrackerAvatarSprites, [TrackerAvatarPose], TrackerAvatarCachePriority)] {
        prefetchQueue.map { ($0.owner, $0.poses, $0.priority) }
    }
    static var prefetchAdoptedForTesting: ((TrackerAvatarSprites, TrackerAvatarPose) -> Void)?
    #endif

    /// The art from its parsed file, with its idle figure measured from the art beside it.
    init(classID: String, animation: TrackerAvatarAnimation, folder: URL, bubbleFolder: URL? = nil, outline: TrackerAvatarOutlineInk? = nil,
         crops: [String: TrackerCompanyCrop] = [:], outlineMasks: Data? = nil,
         kind: TrackerAvatarArtKind = .master, cachePriority: TrackerAvatarCachePriority = .incidental) {
        self.classID = classID
        self.animation = animation
        self.kind = kind
        self.folder = folder
        self.bubbleFolder = bubbleFolder ?? folder.deletingLastPathComponent().appendingPathComponent("shared", isDirectory: true)
        self.outline = outline
        cropCandidates = crops
        self.outlineMasks = outlineMasks
        defaultCachePriority = cachePriority
        idleFigureHeight = measureIdleFigure()
    }

    /// The sprites in `folder`, or nil when it has no `animation.json`, or the file doesn't read. A familiar's file is read as one.
    convenience init?(classID: String, folder: URL, kind: TrackerAvatarArtKind = .master, bubbleFolder: URL? = nil,
                      outline: TrackerAvatarOutlineInk? = nil,
                      crops: [String: TrackerCompanyCrop] = [:],
                      outlineMasks: Data? = nil,
                      cachePriority: TrackerAvatarCachePriority = .incidental) {
        let file = folder.appendingPathComponent("animation.json")
        guard FileManager.default.fileExists(atPath: file.path) else {
            return nil
        }
        guard let data = try? Data(contentsOf: file) else {
            NSLog("Questmaster: %@ has no usable animation.json, so its art shows no avatar", file.path)
            return nil
        }
        let animation: TrackerAvatarAnimation
        do {
            animation = try TrackerAvatarAnimation(data: data, kind: kind, speed: TrackerAvatarAnimation.playbackSpeed)
        } catch {
            NSLog("Questmaster: %@ has no usable animation.json (%@), so its art shows no avatar", file.path, String(describing: error))
            return nil
        }
        self.init(
            classID: classID, animation: animation, folder: folder, bubbleFolder: bubbleFolder,
            outline: outline, crops: crops, outlineMasks: outlineMasks, kind: kind, cachePriority: cachePriority
        )
    }

    /// The points one sprite pixel draws at in the attached slot: a class's pixel, or a familiar's in its own slot.
    var pixelPoints: CGFloat {
        kind == .master ? TrackerAvatarDesign.pixelPoints : TrackerAvatarDesign.familiarPixelPoints
    }

    /// The idle figure's height: from idle's foot row to idle f1's top opaque row. Nil while idle's first frame has no art.
    private func measureIdleFigure() -> Int? {
        guard let body = idleFrame(1), let footRow = animation.animation(for: .idle)?.footRow,
              let topRow = Self.opaqueRows(of: body)?.lowerBound else {
            return nil
        }
        return TrackerTagLayout.figureHeight(topRow: topRow, footRow: footRow)
    }

    /// The first and last rows, counted from the top, that hold a pixel which isn't clear. Nil when the image is clear throughout.
    nonisolated static func opaqueRows(of image: CGImage) -> ClosedRange<Int>? {
        guard let pixels = premultipliedPixels(of: image) else {
            return nil
        }
        let width = image.width
        let height = image.height
        var first: Int?
        var last = 0
        pixels.withUnsafeBufferPointer { buffer in
            for row in 0..<height {
                let base = row * width * bytesPerPixel + alphaByte
                var column = 0
                while column < width, buffer[base + column * bytesPerPixel] == 0 { column += 1 }
                if column < width {
                    first = first ?? row
                    last = row
                }
            }
        }
        guard let first else {
            return nil
        }
        return first...last
    }

    /// The first and last columns, counted from the left, that hold a pixel which isn't clear. Nil when the image is clear throughout.
    nonisolated static func opaqueColumns(of image: CGImage) -> ClosedRange<Int>? {
        guard let pixels = premultipliedPixels(of: image) else {
            return nil
        }
        let width = image.width
        let height = image.height
        var first = Int.max
        var last = -1
        pixels.withUnsafeBufferPointer { buffer in
            for row in 0..<height {
                let base = row * width * bytesPerPixel + alphaByte
                var column = 0
                while column < width, buffer[base + column * bytesPerPixel] == 0 { column += 1 }
                guard column < width else { continue }
                var end = width - 1
                while buffer[base + end * bytesPerPixel] == 0 { end -= 1 }
                first = min(first, column)
                last = max(last, end)
            }
        }
        guard last >= 0 else {
            return nil
        }
        return first...last
    }

    /// The image's premultiplied RGBA pixels, row by row from the top; nil when they can't be drawn.
    nonisolated private static func premultipliedPixels(of image: CGImage) -> [UInt8]? {
        let width = image.width
        let height = image.height
        let bytesPerRow = width * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return false
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
    }

    /// Premultiplied RGBA pixels, four bytes each, with alpha last.
    nonisolated private static let bytesPerPixel = 4
    nonisolated private static let alphaByte = 3

    /// The sprites of every session class with a readable `animation.json` in the app bundle.
    static func bundled() -> [String: TrackerAvatarSprites] {
        guard let root = AppSymbolStyle.resourceBundle().resourceURL?.appendingPathComponent("Sprites", isDirectory: true) else {
            return [:]
        }
        var sprites: [String: TrackerAvatarSprites] = [:]
        for sessionClass in SessionClass.allCases {
            let classID = sessionClass.rawValue
            sprites[classID] = TrackerAvatarSprites(
                classID: classID, folder: root.appendingPathComponent(classID, isDirectory: true),
                cachePriority: .directlySelectable
            )
        }
        return sprites.compactMapValues { $0 }
    }

    /// The familiars' sprites, by class id, with a readable `animation.json` in `Resources/Familiars`. Their bubble is the shared one.
    static func bundledFamiliars() -> [String: TrackerAvatarSprites] {
        guard let resources = AppSymbolStyle.resourceBundle().resourceURL else {
            return [:]
        }
        let root = resources.appendingPathComponent("Familiars", isDirectory: true)
        let shared = resources.appendingPathComponent("Sprites/shared", isDirectory: true)
        var sprites: [String: TrackerAvatarSprites] = [:]
        for sessionClass in SessionClass.allCases {
            let classID = sessionClass.rawValue
            sprites[classID] = TrackerAvatarSprites(
                classID: classID, folder: root.appendingPathComponent(classID, isDirectory: true),
                kind: .familiar, bubbleFolder: shared, cachePriority: .directlySelectable
            )
        }
        return sprites.compactMapValues { $0 }
    }

    /// The designed familiars' small sizes, by class id, largest first: each class's `company/<size>` folders, the same art on the 2x device
    /// grid at that size's scale, one backing pixel to an art pixel (`WorkerLogSprite.pixelPoints`). A class with no such folder has none.
    static func bundledCompanions() -> [String: [TrackerAvatarSprites]] {
        guard let resources = AppSymbolStyle.resourceBundle().resourceURL else {
            return [:]
        }
        let root = resources.appendingPathComponent("Familiars", isDirectory: true)
        let shared = resources.appendingPathComponent("Sprites/shared", isDirectory: true)
        let crops = TrackerCompanyCropManifest.load(from: root)
        let masks = try? Data(contentsOf: root.appendingPathComponent("company-outlines.bin"), options: .mappedIfSafe)
        var companies: [String: [TrackerAvatarSprites]] = [:]
        for sessionClass in SessionClass.allCases {
            let classID = sessionClass.rawValue
            let company = root.appendingPathComponent(classID, isDirectory: true).appendingPathComponent("company", isDirectory: true)
            let folders = (try? FileManager.default.contentsOfDirectory(at: company, includingPropertiesForKeys: nil)) ?? []
            // A company's frames carry the outline; the worker slot's full frames don't.
            let outline = TrackerAvatarOutlineInk(AppPalette.familiarOutline)
            companies[classID] = folders.compactMap { folder in
                TrackerAvatarSprites(
                    classID: classID, folder: folder, kind: .familiar, bubbleFolder: shared,
                    outline: outline, crops: crops["\(classID)/\(folder.lastPathComponent)"] ?? [:],
                    outlineMasks: masks,
                    cachePriority: .speculativeCompany
                )
            }
            .sorted { $0.animation.scalePercent > $1.animation.scalePercent }
        }
        return companies
    }

    /// The art frame `number` of a pose's `layer`: `<pose>-f<n>` for the character, `<pose>-behind-f<n>` and `<pose>-front-f<n>` for
    /// the effects. Nil while its art is missing.
    func frame(_ pose: TrackerAvatarPose, _ layer: TrackerAvatarLayer, _ number: Int) -> CGImage? {
        let infix = switch layer {
        case .character: "-"
        case .behind: "-behind-"
        case .front: "-front-"
        }
        return image(named: "\(pose.resourceName)\(infix)f\(number)")
    }

    /// Verify the pose's complete set before using its shared rectangle. A changed, added or missing frame uses the original canvas.
    func crop(for pose: TrackerAvatarPose) -> TrackerCompanyCrop? {
        if case let .checked(crop)? = checkedCrops[pose] { return crop }
        guard let candidate = cropCandidates[pose.resourceName] else { return nil }
        let files = Self.poseFiles(in: folder, pose: pose)
        let crop = candidate.valid(for: files) ? candidate : nil
        checkedCrops[pose] = .checked(crop)
        return crop
    }

    nonisolated private static func poseFiles(in folder: URL, pose: TrackerAvatarPose) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "png" && $0.lastPathComponent.hasPrefix("\(pose.resourceName)-") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// The idle fidget's art frame `number` (`01-idle-f<n>`); nil while its art hasn't landed.
    func idleFrame(_ number: Int) -> CGImage? {
        frame(.idle, .character, number)
    }

    /// A fidget's own effect art, frame `number` of its `behind` or `front` track: `01-idle-fidget-<name>-<layer>-f<n>`. Nil while its art
    /// is missing, and for the character layer, which a fidget draws from `01-idle-f<n>`.
    func fidgetEffectFrame(_ fidget: String, _ layer: TrackerAvatarLayer, _ number: Int) -> CGImage? {
        layer == .character ? nil : image(named: "01-idle-fidget-\(fidget)-\(layer.rawValue)-f\(number)")
    }

    /// A small size's entrance PNG in its folder, named as the file names it; nil while it is missing. Its figure parts carry the outline,
    /// and its effect layers stand bare, as the frames do.
    func entranceImage(_ file: String) -> CGImage? {
        let name = URL(fileURLWithPath: file).deletingPathExtension().lastPathComponent
        // An entrance may reuse a pose PNG, but its windows and offsets refer to the original canvas.
        let usesCrop = Self.pose(forFrameNamed: name).flatMap { crop(for: $0) } != nil
        return image(named: name, fullCanvas: usesCrop)
    }

    /// The authored breathing PNG, named independently of the fidget frame sequence.
    func idleBreathingFrame(_ file: String) -> CGImage? {
        image(named: URL(fileURLWithPath: file).deletingPathExtension().lastPathComponent)
    }

    /// Every authored breathing image and its matching eyelid stencil, in playback order from `resume_frame`. Nil when any PNG is
    /// missing, differs in size, or cannot contain its recorded lid pixels.
    var idleBreathingArt: [TrackerAvatarIdleFrameArt]? {
        guard let idle = animation.idle, let breathing = idle.breathing, let colour = idle.lidColour else {
            return nil
        }
        let frames = breathing.framesFromResume
        guard let first = frames.first, let firstImage = idleBreathingFrame(first.file) else {
            return nil
        }
        var art: [TrackerAvatarIdleFrameArt] = []
        for frame in frames {
            guard let image = idleBreathingFrame(frame.file), image.width == firstImage.width, image.height == firstImage.height,
                  frame.lidPixels.allSatisfy({ $0.x < image.width && $0.y < image.height }) else {
                return nil
            }
            let lids = frame.lidPixels.isEmpty ? nil : lidImage(
                named: frame.file, size: CGSize(width: image.width, height: image.height), pixels: frame.lidPixels, colour: colour
            )
            guard frame.lidPixels.isEmpty || lids != nil else {
                return nil
            }
            art.append(TrackerAvatarIdleFrameArt(
                definition: frame,
                image: image,
                lids: lids
            ))
        }
        return art.count == frames.count ? art : nil
    }

    /// The opaque columns of `01-idle-f1`, counted from its canvas's left edge: how wide the figure rests. Read from the file, so a class
    /// with an authored idle loop (no layered idle) has them too. Nil while the still has no art.
    lazy var restColumns: ClosedRange<Int>? = idleFrame(1).flatMap { Self.opaqueColumns(of: $0) }

    /// The first and last opaque rows of `01-idle-f1`, counted from the top: the resting figure's height. Read once, as the rest columns
    /// are, because a designed familiar's company drop and its name tag ask for them on every tracker refresh.
    lazy var restRows: ClosedRange<Int>? = idleFrame(1).flatMap { Self.opaqueRows(of: $0) }

    /// How far the figure reaches about its body column and above its sole, over the frames it stands in (`TrackerAvatarAnimation.figureFrames`:
    /// the idle's and each steady pose's loop, not the enters, finishes, one-shots, fidgets or effects), in art pixels:
    /// what the Battle Report's figure slot is sized from. Read once,
    /// from the files; the frames are decoded and dropped, so measuring every class does not fill the shared cache. Nil while the idle has no art.
    lazy var figureExtent: DashboardFigureExtent? = Self.measureFigureExtent(animation: animation, folder: folder)

    /// What `measureFigureExtent` reads, for a caller that measures off the main thread.
    var figureMeasurementSource: (animation: TrackerAvatarAnimation, folder: URL) {
        (animation, folder)
    }

    nonisolated static func measureFigureExtent(animation: TrackerAvatarAnimation, folder: URL) -> DashboardFigureExtent? {
        var extent: DashboardFigureExtent?
        for placed in animation.figureFrames {
            guard let image = decodeFrame(at: folder.appendingPathComponent("\(placed.name).png")),
                  let columns = opaqueColumns(of: image), let rows = opaqueRows(of: image) else {
                continue
            }
            let frame = DashboardFigureExtent(columns: columns, rows: rows, bodyColumn: placed.bodyColumn, footRow: placed.footRow)
            extent = extent.map { $0.union(frame) } ?? frame
        }
        return extent
    }

    /// The lowest opaque row of `01-idle-f1`: where a hover leaves the figure above its feet.
    var restLowestRow: Int? {
        restRows?.upperBound
    }

    /// The still idle image and its blink stencil when no breathing track is configured.
    var idleStillArt: TrackerAvatarIdleFrameArt? {
        guard let idle = animation.idle, let image = idleFrame(1) else {
            return nil
        }
        let stencil = idle.stillLidPixels
        guard stencil.allSatisfy({ $0.x < image.width && $0.y < image.height }) else {
            return nil
        }
        return TrackerAvatarIdleFrameArt(
            definition: TrackerAvatarBreathingFrame(file: "01-idle-f1.png", seconds: 0, eyeRow: nil, eyeColumns: nil, lidPixels: stencil),
            image: image,
            lids: stencil.isEmpty ? nil : idle.lidColour.flatMap { colour in
                lidImage(named: "01-idle-f1.png", size: CGSize(width: image.width, height: image.height), pixels: stencil, colour: colour)
            }
        )
    }

    private func lidImage(named file: String, size: CGSize, pixels: [TrackerAvatarPixel], colour: TrackerAvatarColour) -> CGImage? {
        let frameName = URL(fileURLWithPath: file).deletingPathExtension().lastPathComponent
        let name = "\(frameName)-lids"
        if let cached = TrackerAvatarFrameCache.shared.image(ownerID: cacheID, name: name) {
            return cached
        }
        guard let image = Self.lidImage(size: size, pixels: pixels, colour: colour) else {
            return nil
        }
        let pose = Self.pose(forFrameNamed: frameName)
        TrackerAvatarFrameCache.shared.insert(
            ownerID: cacheID, name: name, image: image, priority: priority(for: pose), pose: pose
        )
        return image
    }

    fileprivate static func lidImage(size: CGSize, pixels: [TrackerAvatarPixel], colour: TrackerAvatarColour) -> CGImage? {
        let width = Int(size.width)
        let height = Int(size.height)
        guard width > 0, height > 0 else {
            return nil
        }
        let rgb = colour.rgb
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for pixel in pixels {
            guard pixel.x < width, pixel.y < height else {
                return nil
            }
            let offset = (pixel.y * width + pixel.x) * 4
            bytes[offset] = UInt8((rgb >> 16) & 0xff)
            bytes[offset + 1] = UInt8((rgb >> 8) & 0xff)
            bytes[offset + 2] = UInt8(rgb & 0xff)
            bytes[offset + 3] = 0xff
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else {
            return nil
        }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    /// The shared calling-out bubble, `Resources/Sprites/shared/bubble.png`, beside the class folders. Nil while it has no art.
    var bubble: CGImage? {
        image(named: "bubble", in: bubbleFolder)
    }

    /// The fidgets whose every frame has its art, effect layers included, so the core may play them.
    var availableFidgets: [TrackerAvatarIdleFidget] {
        animation.fidgets.filter { fidget in
            fidget.frames.allSatisfy { idleFrame($0) != nil }
                && [TrackerAvatarLayer.behind, .front].allSatisfy { layer in
                    (fidget.effect(layer)?.steps ?? []).allSatisfy { fidgetEffectFrame(fidget.name, layer, $0.frame) != nil }
                }
        }
    }

    /// The PNG `name` in `directory` (this class's folder by default), decoded on a cache miss; nil when it is missing.
    private func image(named name: String, in directory: URL? = nil, fullCanvas: Bool = false) -> CGImage? {
        // NUL cannot occur in a filename. A full-canvas image and the cropped pose image of the same name must not share a cache entry.
        let cacheName = fullCanvas ? "\0full-canvas:\(name)" : name
        if let cached = TrackerAvatarFrameCache.shared.image(ownerID: cacheID, name: cacheName) {
            return cached
        }
        let url = (directory ?? folder).appendingPathComponent("\(name).png")
        #if DEBUG
        let started = ProcessInfo.processInfo.systemUptime
        #endif
        // A frame of this folder carries the outline; a shared bubble doesn't.
        let crop = directory == nil && !fullCanvas ? Self.pose(forFrameNamed: name).flatMap { self.crop(for: $0) } : nil
        let decoded = directory == nil ? Self.decodedFrame(at: url, outline: Self.outlinesFrame(named: url.lastPathComponent) ? outline : nil, crop: crop, masks: outlineMasks) : Self.decodeFrame(at: url)
        guard let image = decoded else {
            return nil
        }
        #if DEBUG
        TrackerAvatarDecodeProbe.record(seconds: ProcessInfo.processInfo.systemUptime - started)
        #endif
        let pose: TrackerAvatarPose? = directory == bubbleFolder ? .callingOut : Self.pose(forFrameNamed: name)
        TrackerAvatarFrameCache.shared.insert(
            ownerID: cacheID, name: cacheName, image: image, priority: priority(for: pose),
            pose: pose, affectsPreparedPose: !fullCanvas && directory == nil
        )
        return image
    }

    /// How many frames the cache holds, from a switch's decode or a prefetch. The self-tests and the switch timing wait on it.
    var cachedFrameCount: Int {
        TrackerAvatarFrameCache.shared.frameCount(ownerID: cacheID)
    }

    /// The decoded size of the cached frames, in bytes (width × height × 4 each).
    var cachedByteCount: Int {
        TrackerAvatarFrameCache.shared.byteCount(ownerID: cacheID)
    }

    func hasPreparedPose(_ pose: TrackerAvatarPose) -> Bool {
        TrackerAvatarFrameCache.shared.isPrepared(ownerID: cacheID, pose: pose)
    }

    private func priority(for pose: TrackerAvatarPose?) -> TrackerAvatarCachePriority {
        pose.flatMap { posePriorities[$0] } ?? .incidental
    }

    /// Decodes demanded poses on a bounded background queue. A pose is attempted once while it remains demanded; eviction does not cause
    /// unchanged snapshots to decode it again. A missing pose can be retried when demand returns or it becomes attached.
    func prefetch(
        _ poses: [TrackerAvatarPose], priority: TrackerAvatarCachePriority? = nil,
        overrides: [TrackerAvatarPose: TrackerAvatarCachePriority] = [:]
    ) {
        let demand = Set(poses.filter { animation.animation(for: $0) != nil })
        var seen: Set<TrackerAvatarPose> = []
        orderedDemand = poses.filter { demand.contains($0) && seen.insert($0).inserted }
        let basePriority = priority ?? defaultCachePriority
        let nextPriorities = Dictionary(uniqueKeysWithValues: demand.map { ($0, overrides[$0] ?? basePriority) })
        let promoted = demand.filter { pose in
            guard let next = nextPriorities[pose], next == .attachedAvatar || next == .attachedCompany else { return false }
            return next.rawValue > (posePriorities[pose] ?? .incidental).rawValue
        }
        if posePriorities != nextPriorities {
            posePriorities = nextPriorities
            TrackerAvatarFrameCache.shared.setPosePriorities(ownerID: cacheID, priorities: nextPriorities)
        }
        attemptedPrefetchPoses.formIntersection(demand)
        unprefetchablePoses.formIntersection(demand)
        // An evicted pose attempted for another session deserves a fresh chance when it becomes visible.
        attemptedPrefetchPoses.subtract(promoted)
        unprefetchablePoses.subtract(promoted)
        demandedPoses = demand
        // Rebuild this owner's queued work into single-priority groups. The active item finishes, but it cannot publish a stale pose.
        let firstQueued = Self.prefetchQueue.firstIndex { $0.owner === self }
        let queued = Self.prefetchQueue.filter { $0.owner === self }.flatMap(\.poses)
        prefetchingPoses.subtract(queued)
        attemptedPrefetchPoses.subtract(queued)
        Self.prefetchQueue.removeAll { $0.owner === self }
        Self.orderPrefetchQueue()
        for pose in demand where TrackerAvatarFrameCache.shared.isPrepared(ownerID: cacheID, pose: pose) {
            attemptedPrefetchPoses.insert(pose)
        }

        let fresh = orderedDemand.filter { pose in
            !attemptedPrefetchPoses.contains(pose)
                && !prefetchingPoses.contains(pose)
                && !unprefetchablePoses.contains(pose)
                && !TrackerAvatarFrameCache.shared.isPrepared(ownerID: cacheID, pose: pose)
        }
        var groups: [PrefetchWork] = []
        let tiers = Set(fresh.map { self.priority(for: $0) }).sorted { $0.rawValue > $1.rawValue }
        for tier in tiers {
            let tierPoses = fresh.filter { self.priority(for: $0) == tier }
            for start in stride(from: 0, to: tierPoses.count, by: Self.maximumPosesPerPrefetchWork) {
                let end = min(start + Self.maximumPosesPerPrefetchWork, tierPoses.count)
                groups.append(PrefetchWork(owner: self, poses: Array(tierPoses[start..<end]), priority: tier))
            }
        }
        var insertion = min(firstQueued ?? Self.prefetchQueue.count, Self.prefetchQueue.count)
        for work in groups {
            if Self.outstandingPrefetchWork >= Self.maximumOutstandingPrefetchWork {
                guard let index = Self.prefetchQueue.lastIndex(where: { $0.priority.rawValue < work.priority.rawValue }) else { break }
                let displaced = Self.prefetchQueue.remove(at: index)
                displaced.owner.prefetchingPoses.subtract(displaced.poses)
                displaced.owner.attemptedPrefetchPoses.subtract(displaced.poses)
                if index < insertion { insertion -= 1 }
            }
            prefetchingPoses.formUnion(work.poses)
            attemptedPrefetchPoses.formUnion(work.poses)
            Self.prefetchQueue.insert(work, at: insertion)
            insertion += 1
        }
        Self.orderPrefetchQueue()
        Self.startPrefetchWork()
    }

    private static func orderPrefetchQueue() {
        // Keep FIFO within each priority, including when a queued owner is promoted on an attach.
        prefetchQueue = prefetchQueue.enumerated().sorted { left, right in
            let a = left.element.priority.rawValue, b = right.element.priority.rawValue
            return a == b ? left.offset < right.offset : a > b
        }.map(\.element)
    }

    private static func startPrefetchWork() {
        while activePrefetchWork < maximumConcurrentPrefetchWork, !prefetchQueue.isEmpty {
            let work = prefetchQueue.removeFirst()
            activePrefetchWork += 1
            work.owner.decodePrefetch(work.poses)
        }
    }

    private func decodePrefetch(_ poses: [TrackerAvatarPose]) {
        guard let pose = poses.first else { finishPrefetch([], deferred: []); return }
        let deferred = Array(poses.dropFirst())
        let folder = folder
        let bubbleURL = bubbleFolder.appendingPathComponent("bubble.png")
        let wantsBubble = pose == .callingOut && TrackerAvatarFrameCache.shared.image(ownerID: cacheID, name: "bubble") == nil
        let maximumPoseBytes = Self.maximumPrefetchPoseBytes
        let owner = self
        let outline = self.outline
        let candidates = cropCandidates
        let masks = outlineMasks
        Task.detached(priority: .utility) {
            let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "png" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            let prefix = "\(pose.resourceName)-"
            let matching = files.filter { $0.lastPathComponent.hasPrefix(prefix) }
            let candidate = candidates[pose.resourceName]
            let crop = candidate.flatMap { $0.valid(for: matching) ? $0 : nil }
            await MainActor.run { owner.checkedCrops[pose] = .checked(crop) }
            let estimatedBytes = crop.map { $0.decodedBytesPerFrame * matching.count } ?? matching.reduce(into: 0) { total, url in
                total += Self.estimatedDecodedByteCount(at: url) ?? maximumPoseBytes + 1
            }
            if estimatedBytes <= maximumPoseBytes {
                let frames = matching.compactMap { url in
                    Self.decodedFrame(at: url, outline: Self.outlinesFrame(named: url.lastPathComponent) ? outline : nil, crop: crop, masks: masks)
                        .map { (url.deletingPathExtension().lastPathComponent, $0) }
                }
                await MainActor.run {
                    if frames.count == matching.count && !matching.isEmpty {
                        owner.adopt(frames, for: pose)
                    } else {
                        owner.skipPrefetch(pose)
                    }
                }
            } else {
                await MainActor.run { owner.skipPrefetch(pose) }
            }
            let bubble = wantsBubble ? Self.decodeFrame(at: bubbleURL) : nil
            await MainActor.run {
                if let bubble {
                    owner.adoptBubble(bubble)
                }
                owner.finishPrefetch([pose], deferred: deferred)
            }
        }
    }

    private func adopt(_ frames: [(name: String, image: CGImage)], for pose: TrackerAvatarPose) {
        guard demandedPoses.contains(pose) else { return }
        #if DEBUG
        TrackerAvatarDecodeProbe.recordPrefetched(frames)
        #endif
        TrackerAvatarFrameCache.shared.insertPrefetched(
            frames, ownerID: cacheID, priority: priority(for: pose), pose: pose
        )
        #if DEBUG
        Self.prefetchAdoptedForTesting?(self, pose)
        #endif
    }

    private func adoptBubble(_ image: CGImage) {
        TrackerAvatarFrameCache.shared.insert(
            ownerID: cacheID, name: "bubble", image: image, priority: priority(for: .callingOut),
            pose: .callingOut, affectsPreparedPose: false
        )
    }

    private func skipPrefetch(_ pose: TrackerAvatarPose) {
        if demandedPoses.contains(pose) {
            unprefetchablePoses.insert(pose)
        }
    }

    private func finishPrefetch(_ poses: [TrackerAvatarPose], deferred: [TrackerAvatarPose]) {
        prefetchingPoses.subtract(poses)
        for pose in poses {
            if demandedPoses.contains(pose) {
                attemptedPrefetchPoses.insert(pose)
            } else {
                attemptedPrefetchPoses.remove(pose)
                unprefetchablePoses.remove(pose)
            }
        }
        Self.activePrefetchWork = max(0, Self.activePrefetchWork - 1)
        guard !deferred.isEmpty else {
            Self.startPrefetchWork()
            return
        }
        // A group reserves one queue slot, but each pose yields before the next so newer higher-priority demand can run.
        prefetchingPoses.subtract(deferred)
        attemptedPrefetchPoses.subtract(deferred)
        prefetch(orderedDemand, priority: .incidental, overrides: posePriorities)
    }

    /// The PNG at `url`, decoded when it is read rather than at its first draw (`kCGImageSourceShouldCacheImmediately`). The pixels and
    /// their format are the same as a lazy read gives; only the time of the decode moves.
    nonisolated static func decodeFrame(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    /// A PNG's decoded RGBA size, estimated from its metadata before prefetch allocates the image.
    nonisolated private static func estimatedDecodedByteCount(at url: URL) -> Int? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else {
            return nil
        }
        let (pixels, pixelOverflow) = width.multipliedReportingOverflow(by: height)
        let (bytes, byteOverflow) = pixels.multipliedReportingOverflow(by: 4)
        return pixelOverflow || byteOverflow ? nil : bytes
    }

    private static func pose(forFrameNamed name: String) -> TrackerAvatarPose? {
        TrackerAvatarPose.allCases.first { name.hasPrefix("\($0.resourceName)-") }
    }

    /// Whether a frame carries the outline: the figure's own frames do, and an effect layer (`-front-` or `-behind-`) does not, so its sparks
    /// and specks stand bare.
    nonisolated static func outlinesFrame(named file: String) -> Bool {
        !file.contains("-front-") && !file.contains("-behind-")
    }

    /// The PNG at `url`, with the outline painted round its art when `outline` is given. The PNG as it is when the outline can't be painted.
    nonisolated static func decodedFrame(at url: URL, outline: TrackerAvatarOutlineInk?, crop: TrackerCompanyCrop? = nil, masks: Data? = nil) -> CGImage? {
        guard var image = decodeFrame(at: url) else {
            return nil
        }
        if let crop {
            guard image.width == crop.canvas[0], image.height == crop.canvas[1],
                  let cut = image.cropping(to: crop.bounds) else { return nil }
            if let outline, let ring = crop.ring(named: url.deletingPathExtension().lastPathComponent, in: masks),
               let prepared = outlined(cut, ink: outline, ring: ring) {
                return prepared
            }
            guard let context = CGContext(data: nil, width: cut.width, height: cut.height, bitsPerComponent: 8,
                                          bytesPerRow: cut.width * bytesPerPixel, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.draw(cut, in: CGRect(x: 0, y: 0, width: cut.width, height: cut.height))
            guard let compact = context.makeImage() else { return nil }
            image = compact
        }
        guard let outline else {
            return image
        }
        return outlined(image, ink: outline) ?? image
    }

    /// The image with a one-pixel outline in `ink` round its art: each transparent pixel that the ring from `TrackerCompanyOutline` reaches
    /// is painted opaque, and the art keeps its own pixels. The ring stays on the canvas, so the image keeps its size. Nil when its pixels
    /// can't be read.
    nonisolated static func outlined(_ image: CGImage, ink: TrackerAvatarOutlineInk) -> CGImage? {
        guard var pixels = premultipliedPixels(of: image) else {
            return nil
        }
        let width = image.width
        let height = image.height
        let count = width * height
        var opaque = [Bool](repeating: false, count: count)
        pixels.withUnsafeBufferPointer { source in
            opaque.withUnsafeMutableBufferPointer { mask in
                for index in 0..<count {
                    mask[index] = source[index * bytesPerPixel + alphaByte] > 0
                }
            }
        }
        let ring = TrackerCompanyOutline.ring(opaque: opaque, width: width, height: height)
        pixels.withUnsafeMutableBufferPointer { target in
            ring.withUnsafeBufferPointer { ring in
                for index in 0..<count where ring[index] {
                    let offset = index * bytesPerPixel
                    target[offset] = ink.red
                    target[offset + 1] = ink.green
                    target[offset + 2] = ink.blue
                    target[offset + 3] = 0xff
                }
            }
        }
        return Self.image(pixels: pixels, width: width, height: height)
    }

    /// Paint the same ring from the bundled bit mask, avoiding a neighbourhood scan during a cold company switch.
    nonisolated static func outlined(_ image: CGImage, ink: TrackerAvatarOutlineInk, ring: [UInt8]) -> CGImage? {
        let count = image.width * image.height
        guard ring.count == (count + 7) / 8, var pixels = premultipliedPixels(of: image) else { return nil }
        for (byteIndex, byte) in ring.enumerated() where byte != 0 {
            var remaining = byte
            while remaining != 0 {
                let index = byteIndex * 8 + remaining.trailingZeroBitCount
                guard index < count else { return nil }
                let offset = index * bytesPerPixel
                guard pixels[offset + alphaByte] == 0 else { return nil }
                pixels[offset] = ink.red
                pixels[offset + 1] = ink.green
                pixels[offset + 2] = ink.blue
                pixels[offset + 3] = 0xff
                remaining &= remaining - 1
            }
        }
        return self.image(pixels: pixels, width: image.width, height: image.height)
    }

    nonisolated private static func image(pixels: [UInt8], width: Int, height: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else {
            return nil
        }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * bytesPerPixel,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }
}

/// A familiar's company outline colour as bytes, so the frames can be painted on the background decode queue. Read from its token once,
/// on the main thread.
struct TrackerAvatarOutlineInk: Sendable {
    let red: UInt8
    let green: UInt8
    let blue: UInt8

    init(_ colour: NSColor) {
        // A colour that has no sRGB form paints black, the darkest tone.
        let srgb = colour.usingColorSpace(.sRGB)
        red = Self.byte(srgb?.redComponent ?? 0)
        green = Self.byte(srgb?.greenComponent ?? 0)
        blue = Self.byte(srgb?.blueComponent ?? 0)
    }

    private static func byte(_ component: CGFloat) -> UInt8 {
        UInt8((component * 255).rounded())
    }
}

#if DEBUG
/// Dev-only timing of cold PNG decodes (`TrackerAvatarSprites.image(named:)` misses). The switch timing reads it.
enum TrackerAvatarDecodeProbe {
    private(set) static var count = 0
    private(set) static var seconds: TimeInterval = 0
    private(set) static var prefetchedFrameCount = 0
    private(set) static var prefetchedByteCount = 0

    static func record(seconds decode: TimeInterval) {
        count += 1
        seconds += decode
    }

    static func recordPrefetched(_ frames: [(name: String, image: CGImage)]) {
        prefetchedFrameCount += frames.count
        prefetchedByteCount += frames.reduce(0) { $0 + $1.image.width * $1.image.height * 4 }
    }
}
#endif

/// The class avatar in the tracker column, in its slot. `beat` is the director's beat count: it rises whenever a pose's cue
/// starts, so a one-shot that repeats on the same pose plays again. `finish` is how far into the pose's finish the avatar is, while it
/// finishes, and `enter` how far into the pose's enter, while it enters. `fidget` is the idle fidget's art, while he fidgets.
struct TrackerAvatarSlot: View {
    let pose: TrackerAvatarPose?
    var sprites: TrackerAvatarSprites?
    var fidget: TrackerAvatarFidgetArt?
    var beat = 0
    var finish: TimeInterval?
    var enter: TimeInterval?
    /// How far into a familiar's entrance in the Worker Log it is, while it plays. The entrance draws in place of the pose.
    var entrance: TimeInterval?
    /// Points a sprite pixel draws at, or nil for the sprites' own (a class's pixel, or a familiar's in the attached slot).
    var scale: CGFloat?
    var slotHeight: CGFloat = TrackerAvatarMetrics.slotHeight

    var body: some View {
        TrackerAvatar(pose: pose, sprites: sprites, fidget: fidget, beat: beat, finish: finish, enter: enter, entrance: entrance, scale: scale)
            .frame(width: TrackerAvatarMetrics.slotWidth, height: slotHeight)
    }
}

/// The avatar's pose drawn in its slot. It takes no clicks.
struct TrackerAvatar: NSViewRepresentable {
    let pose: TrackerAvatarPose?
    var sprites: TrackerAvatarSprites?
    var fidget: TrackerAvatarFidgetArt?
    var beat = 0
    var finish: TimeInterval?
    var enter: TimeInterval?
    var entrance: TimeInterval?
    /// Points a sprite pixel draws at, or nil for the sprites' own.
    var scale: CGFloat?
    /// The avatar's page is hidden: no animation runs and no blink is scheduled until it shows again.
    var isPaused = false

    func makeNSView(context: Context) -> TrackerAvatarView {
        TrackerAvatarView()
    }

    func updateNSView(_ view: TrackerAvatarView, context: Context) {
        view.sprites = sprites
        view.scale = scale ?? sprites?.pixelPoints ?? TrackerAvatarDesign.pixelPoints
        view.isPaused = isPaused
        view.configure(pose: pose, fidget: fidget, beat: beat, finish: finish, enter: enter, entrance: entrance, reduceMotion: Motion.reducesMotion())
    }
}

/// The Core Animation keys the rigs add their motion under, so a rig's stop removes only its own motion.
enum TrackerAvatarMotionKey {
    static let frames = "avatar-frames"
    static let move = "avatar-move"
    static let lids = "avatar-lids"
}

/// The layer properties the avatar changes: a show, a pose's frame, a placement. Core Animation animates an implicit change to
/// each of them over 0.25 s, and a change to contents cross-dissolves from the old frame into the new one. The rigs' layers take
/// these at once instead. The rigs' own motion (frames, breath, moves) is explicit, so it still runs.
enum TrackerAvatarLayerActions {
    static let immediate: [String: CAAction] = [
        "contents": NSNull(),
        "position": NSNull(),
        "bounds": NSNull(),
        "hidden": NSNull(),
        "opacity": NSNull(),
    ]
}

/// One pose's drawing on the sprite's frame: idle art or a pose's frame set.
@MainActor
protocol TrackerAvatarPoseRig: AnyObject {
    var pose: TrackerAvatarPose { get }
    /// The whole sprite. Shows and hides as one.
    var root: CALayer { get }
    /// Lays the sprite out in `bounds`, with its body and feet placed.
    func place(in bounds: CGRect, scale: CGFloat)
    /// Starts the pose's own motion. Calls on a running rig change nothing.
    func startMotion()
    /// Stops the pose's motion.
    func stopMotion()
    /// Shows the eyelids over the eyes. Only an idle with eyes has lids; any other rig ignores it.
    func setLids(shown: Bool)
}

@MainActor
extension TrackerAvatarPoseRig {
    /// Frames the sprite (`pixels` on its canvas) with its body centre column (`bodyColumn`) on the centre column of `bounds`,
    /// and its feet (`footRow`) on the baseline at the bottom edge. Rows below the feet hang under the baseline.
    func placeRoot(pixels: CGSize, footRow: Int, bodyColumn: Int, in bounds: CGRect, scale: CGFloat) {
        let pixel = scale
        let hang = (pixels.height - 1 - CGFloat(footRow)) * pixel
        let size = CGSize(width: pixels.width * pixel, height: pixels.height * pixel)
        root.frame = CGRect(x: bounds.midX - CGFloat(bodyColumn) * pixel, y: bounds.minY - hang, width: size.width, height: size.height)
    }

    /// Shows the rig at once. A pose change snaps, so there is no fade.
    func show() {
        root.isHidden = false
    }

    /// Hides the rig and stops its motion.
    func hide() {
        stopMotion()
        root.isHidden = true
    }
}

/// Idle's still frame, optional PixelLab breathing loop and blink stencil. Core Animation advances both layers on the render server.
@MainActor
fileprivate final class TrackerAvatarIdleRig: TrackerAvatarPoseRig {
    let pose: TrackerAvatarPose
    let root = CALayer()
    let character = CALayer()
    let lids: CALayer?
    private let placement: TrackerAvatarPoseAnimation
    private let idle: TrackerAvatarIdleAnimation
    private let stillArt: TrackerAvatarIdleFrameArt
    private let breathingArt: [TrackerAvatarIdleFrameArt]?

    var canBlink: Bool {
        idle.blink && lids != nil
    }

    init?(pose: TrackerAvatarPose, placement: TrackerAvatarPoseAnimation, sprites: TrackerAvatarSprites) {
        guard let idle = sprites.animation.idle, let stillArt = sprites.idleStillArt else {
            return nil
        }
        let breathingArt = sprites.idleBreathingArt
        self.pose = pose
        self.placement = placement
        self.idle = idle
        self.stillArt = stillArt
        self.breathingArt = breathingArt
        let hasLids = stillArt.lids != nil || breathingArt?.contains(where: { $0.lids != nil }) == true
        lids = hasLids ? CALayer() : nil
        root.addSublayer(character)
        if let lids {
            root.addSublayer(lids)
            lids.name = TrackerAvatarMotionKey.lids
            lids.contents = stillArt.lids
            lids.opacity = 0
        }
        character.contents = stillArt.image
        for part in [root, character] + (lids.map { [$0] } ?? []) {
            part.actions = TrackerAvatarLayerActions.immediate
            part.magnificationFilter = .nearest
            part.minificationFilter = .nearest
        }
    }

    func place(in bounds: CGRect, scale: CGFloat) {
        placeRoot(
            pixels: CGSize(width: stillArt.image.width, height: stillArt.image.height),
            footRow: placement.footRow,
            bodyColumn: placement.bodyColumn,
            in: bounds,
            scale: scale
        )
        character.frame = root.bounds
        lids?.frame = root.bounds
    }

    func startMotion() {
        guard character.animation(forKey: TrackerAvatarMotionKey.frames) == nil, let breathingArt else {
            return
        }
        let images = breathingArt.map(\.image)
        let durations = breathingArt.map { $0.definition.seconds * Motion.slowdown }
        guard let frames = TrackerAvatarIdleFramesAnimation.make(images: images, durations: durations) else {
            return
        }
        character.contents = images.first
        lids?.contents = breathingArt.first?.lids ?? stillArt.lids
        character.add(frames, forKey: TrackerAvatarMotionKey.frames)
        if let lids {
            let stencilImages = breathingArt.compactMap { $0.lids ?? transparentLidImage(size: stillArt.image) }
            if let stencilFrames = TrackerAvatarIdleFramesAnimation.make(images: stencilImages, durations: durations) {
                lids.add(stencilFrames, forKey: TrackerAvatarMotionKey.frames)
            }
        }
    }

    func stopMotion() {
        character.removeAnimation(forKey: TrackerAvatarMotionKey.frames)
        lids?.removeAnimation(forKey: TrackerAvatarMotionKey.frames)
        character.contents = stillArt.image
        lids?.contents = stillArt.lids
        lids?.opacity = 0
    }

    func setLids(shown: Bool) {
        lids?.opacity = shown ? 1 : 0
    }

    private func transparentLidImage(size: CGImage) -> CGImage? {
        TrackerAvatarSprites.lidImage(size: CGSize(width: size.width, height: size.height), pixels: [], colour: idle.lidColour ?? TrackerAvatarColour(rgb: 0))
    }
}

/// An idle's effect layer (`idle.front` or `idle.behind`): a looping track of `01-idle-<layer>-f<n>` art over or under the figure, on its
/// own clock. It stays on screen through a fidget, since it is not part of the figure's frames, and rests on its first frame wherever
/// motion is off. Its canvas may be larger than the figure's, so it is placed by where the figure's canvas falls on it.
@MainActor
fileprivate final class TrackerAvatarIdleEffectRig: TrackerAvatarPoseRig {
    let pose = TrackerAvatarPose.idle
    let root = CALayer()
    private let track: TrackerAvatarTrack
    private let images: [CGImage]
    private let figureCanvas: CGSize
    private let placement: TrackerAvatarPoseAnimation
    private let figureAt: TrackerAvatarPixel

    /// Nil when the idle has no such effect, or a frame its track names has no art.
    init?(kind: TrackerAvatarLayer, placement: TrackerAvatarPoseAnimation, sprites: TrackerAvatarSprites) {
        guard let idle = sprites.animation.idle, let track = idle.effect(kind), let figure = sprites.idleFrame(1) else {
            return nil
        }
        let images = track.steps.compactMap { sprites.frame(.idle, kind, $0.frame) }
        guard images.count == track.steps.count, !images.isEmpty else {
            return nil
        }
        self.track = track
        self.images = images
        self.placement = placement
        figureAt = idle.characterAt
        figureCanvas = CGSize(width: figure.width, height: figure.height)
        root.actions = TrackerAvatarLayerActions.immediate
        root.magnificationFilter = .nearest
        root.minificationFilter = .nearest
        // The figure's rigs sit at 0: a behind effect draws under them, a front effect over.
        root.zPosition = kind == .behind ? -1 : 1
        root.contents = images[0]
    }

    func place(in bounds: CGRect, scale: CGFloat) {
        let canvas = CGSize(width: images[0].width, height: images[0].height)
        placeRoot(pixels: canvas, footRow: placement.footRow + figureAt.y, bodyColumn: placement.bodyColumn + figureAt.x, in: bounds, scale: scale)
    }

    func startMotion() {
        guard root.animation(forKey: TrackerAvatarMotionKey.frames) == nil,
              let frames = TrackerAvatarFramesAnimation.make(images: images, track: track, duration: track.seconds, looping: true)
        else {
            return
        }
        frames.repeatCount = .infinity
        root.add(frames, forKey: TrackerAvatarMotionKey.frames)
    }

    func stopMotion() {
        root.removeAnimation(forKey: TrackerAvatarMotionKey.frames)
        root.contents = images[0]
    }

    func setLids(shown: Bool) {}
}

/// A pose drawn as frames. Its loop cycles, or its one-shot plays once. Each layer plays its own track on its own clock: the
/// character, a `behind` effect that stays put, and a `front` effect that moves with the figure. The figure (the character and any
/// front effect) is one layer, which the pose's moves carry. A finish or an enter sets each layer to its frame at the
/// elapsed time the director gives. The render server runs the animations as discrete keyframes on the layers' contents and position.
@MainActor
final class TrackerAvatarFrameRig: TrackerAvatarPoseRig {
    let pose: TrackerAvatarPose
    /// The whole sprite, placed by its anchor. It holds the effect drawn behind and the figure.
    let root = CALayer()
    /// The character and any effect in front of him: the layer the pose's moves carry.
    let figure = CALayer()
    let behind = CALayer()
    let character = CALayer()
    let front = CALayer()
    /// The shared bubble, on a calling-out pose's anchor. It sits over the figure and its front effect, and shows with the pose.
    let bubble = CALayer()
    private let placement: TrackerAvatarPoseAnimation
    private let sprites: TrackerAvatarSprites
    /// The block the pose plays: its loop, or its one-shot.
    private let block: TrackerAvatarBlock
    /// Set once a one-shot has started in this showing, so it plays once.
    private var oneShotStarted = false
    /// The scale its last placement drew at, so a move steps in the same units.
    private var scale: CGFloat = TrackerAvatarDesign.pixelPoints

    /// Nil when the pose plays no frames, or a frame its blocks need has no art.
    init?(pose: TrackerAvatarPose, placement: TrackerAvatarPoseAnimation, sprites: TrackerAvatarSprites) {
        guard let block = placement.loop ?? placement.once, Self.hasArt(pose, placement, sprites) else {
            return nil
        }
        self.pose = pose
        self.placement = placement
        self.sprites = sprites
        self.block = block
        root.addSublayer(behind)
        root.addSublayer(figure)
        root.addSublayer(bubble)
        figure.addSublayer(character)
        figure.addSublayer(front)
        bubble.contents = pose == .callingOut ? sprites.bubble : nil
        for layer in [root, figure, bubble, behind, character, front] {
            layer.actions = TrackerAvatarLayerActions.immediate
            layer.magnificationFilter = .nearest
            layer.minificationFilter = .nearest
        }
        for kind in TrackerAvatarLayer.allCases {
            self.layer(kind).contents = restImage(kind)
        }
    }

    /// Whether every frame the pose's blocks name has its art.
    private static func hasArt(_ pose: TrackerAvatarPose, _ placement: TrackerAvatarPoseAnimation, _ sprites: TrackerAvatarSprites) -> Bool {
        [placement.loop, placement.enter, placement.once, placement.finish].compactMap { $0 }.allSatisfy { block in
            TrackerAvatarLayer.allCases.allSatisfy { layer in
                (block.track(for: layer)?.steps ?? []).allSatisfy { sprites.frame(pose, layer, $0.frame) != nil }
            }
        }
    }

    private func layer(_ kind: TrackerAvatarLayer) -> CALayer {
        switch kind {
        case .behind: behind
        case .character: character
        case .front: front
        }
    }

    /// The frame a layer rests on: the first frame of its track in the block. Nil for a layer the block doesn't play.
    private func restImage(_ kind: TrackerAvatarLayer) -> CGImage? {
        guard let frame = block.track(for: kind)?.steps.first?.frame else {
            return nil
        }
        return sprites.frame(pose, kind, frame)
    }

    func place(in bounds: CGRect, scale: CGFloat) {
        self.scale = scale
        let canvas = restImage(.character).map { CGSize(width: $0.width, height: $0.height) } ?? .zero
        let crop = sprites.crop(for: pose)
        placeRoot(pixels: canvas, footRow: placement.footRow - (crop?.rect[1] ?? 0),
                  bodyColumn: placement.bodyColumn - (crop?.rect[0] ?? 0), in: bounds, scale: scale)
        let local = CGRect(origin: .zero, size: root.bounds.size)
        for layer in [behind, figure, character, front] {
            layer.frame = local
        }
        placeBubble(canvas: canvas, scale: scale)
    }

    /// Puts the bubble's bottom centre on the pose's anchor, in the canvas's own rows and columns (row 0 at the top), so it keeps the
    /// figure's place and never moves with its frames. Nothing is placed without an anchor or art.
    private func placeBubble(canvas: CGSize, scale: CGFloat) {
        guard let anchor = placement.bubble, let image = sprites.bubble else {
            return
        }
        let pixel = scale
        let crop = sprites.crop(for: pose)
        let bottom = CGFloat(Int(canvas.height) - 1 - anchor.y + (crop?.rect[1] ?? 0)) * pixel
        bubble.transform = CATransform3DIdentity
        bubble.frame = CGRect(
            x: CGFloat(anchor.x - (crop?.rect[0] ?? 0) - image.width / 2) * pixel,
            y: bottom,
            width: CGFloat(image.width) * pixel,
            height: CGFloat(image.height) * pixel
        )
        // The anchor is the bubble's bottom centre, so flipping about the layer's centre keeps its box and only mirrors the art.
        if placement.bubbleTail == .right {
            bubble.transform = CATransform3DMakeScale(-1, 1, 1)
        }
    }

    func startMotion() {
        if pose.playKind == .oneShot {
            startOneShot()
        } else {
            startLoop()
        }
    }

    /// Stops the frames and the move, and shows the rest frames again, so a rig that stops (out of a window, under Reduce Motion, or
    /// hidden) rests on the pose.
    func stopMotion() {
        for kind in TrackerAvatarLayer.allCases {
            layer(kind).removeAnimation(forKey: TrackerAvatarMotionKey.frames)
            layer(kind).contents = restImage(kind)
        }
        figure.removeAnimation(forKey: TrackerAvatarMotionKey.move)
        oneShotStarted = false
    }

    /// Holds each layer on its finish frame at `elapsed` seconds into the finish. A finish plays in place. A pose without a finish
    /// shows nothing.
    func showFinish(elapsed: TimeInterval) {
        guard let finish = placement.finish else {
            return
        }
        showBlock(finish, elapsed: elapsed)
    }

    /// Holds each layer on its enter frame at `elapsed` seconds into the enter. Once the enter has run, `startMotion` starts the loop
    /// from its first frame. A pose without an enter shows nothing.
    func showEnter(elapsed: TimeInterval) {
        guard let enter = placement.enter else {
            return
        }
        showBlock(enter, elapsed: elapsed)
    }

    /// Sets each layer to its frame at `elapsed` seconds into `block`, which plays once and holds its last frame. A layer the block
    /// doesn't play is cleared, so no art from the loop lingers under it.
    private func showBlock(_ block: TrackerAvatarBlock, elapsed: TimeInterval) {
        for kind in TrackerAvatarLayer.allCases {
            layer(kind).removeAnimation(forKey: TrackerAvatarMotionKey.frames)
            layer(kind).contents = block.track(for: kind).flatMap { track in
                sprites.frame(pose, kind, track.frame(at: elapsed, looping: false))
            }
        }
    }

    /// A frame pose has no eyelids.
    func setLids(shown: Bool) {}

    private func startLoop() {
        guard character.animation(forKey: TrackerAvatarMotionKey.frames) == nil else {
            return
        }
        for kind in TrackerAvatarLayer.allCases {
            guard let track = block.track(for: kind) else {
                continue
            }
            addFrames(of: kind, track: track, duration: track.seconds, looping: true)
        }
    }

    private func startOneShot() {
        guard !oneShotStarted else {
            return
        }
        oneShotStarted = true
        for kind in TrackerAvatarLayer.allCases {
            guard let track = block.track(for: kind) else {
                continue
            }
            // The layer rests on the follow-through, and plays the order: each frame from its start, and the last one holds.
            layer(kind).contents = track.steps.last.flatMap { sprites.frame(pose, kind, $0.frame) }
            addFrames(of: kind, track: track, duration: block.seconds, looping: false)
        }
        addMove(TrackerAvatarMotion.steps(for: pose, in: placement), duration: block.seconds)
    }

    /// Plays a track's frames as discrete keyframes over `duration` (`TrackerAvatarFramesAnimation`): a loop cycles, and a one-shot
    /// plays once and holds its last frame.
    private func addFrames(of kind: TrackerAvatarLayer, track: TrackerAvatarTrack, duration: TimeInterval, looping: Bool) {
        let images = track.steps.compactMap { sprites.frame(pose, kind, $0.frame) }
        guard let frames = TrackerAvatarFramesAnimation.make(images: images, track: track, duration: duration, looping: looping) else {
            return
        }
        frames.repeatCount = looping ? .infinity : 1
        layer(kind).add(frames, forKey: TrackerAvatarMotionKey.frames)
    }

    /// Plays Core's steps on the figure's x position as discrete keyframes: each step holds until the next, and the last one holds
    /// to the end. The move is additive, so it carries the figure off its anchor and back, and the anchor itself is never changed.
    /// A move already playing stays as it is.
    private func addMove(_ steps: [TrackerAvatarMoveStep], duration: TimeInterval) {
        guard let last = steps.last, figure.animation(forKey: TrackerAvatarMotionKey.move) == nil else {
            return
        }
        let pixel = Double(scale)
        // Each step holds until the next, and the last one holds to the end: its key at the duration is the terminal key.
        let offsets = (steps + [last]).map { NSNumber(value: Double($0.x) * pixel) }
        let move = CAKeyframeAnimation(keyPath: "position.x")
        move.isAdditive = true
        move.calculationMode = .discrete
        move.values = offsets
        move.keyTimes = (steps.map { $0.seconds / duration } + [1]).map { NSNumber(value: $0) }
        move.duration = duration
        figure.add(move, forKey: TrackerAvatarMotionKey.move)
    }
}

/// One of the idle fidgets: a frame of the idle pose, shown in place on the idle anchor, with the fidget's own effect layers (`behind` under
/// the figure, `front` over it) on the same canvas. The core decides which frames and when, all on one clock; each change lands as a snap,
/// so the sprite moves in whole frames on the core's steps. A frame whose art is missing shows nothing.
@MainActor
fileprivate final class TrackerAvatarFidgetRig: TrackerAvatarPoseRig {
    let pose = TrackerAvatarPose.idle
    let root = CALayer()
    private let behind = CALayer()
    private let character = CALayer()
    private let front = CALayer()
    private let placement: TrackerAvatarPoseAnimation
    private let sprites: TrackerAvatarSprites
    private var bounds = CGRect.zero
    private var canvas = CGSize.zero
    private var scale: CGFloat = TrackerAvatarDesign.pixelPoints
    private var art: TrackerAvatarFidgetArt?

    init(placement: TrackerAvatarPoseAnimation, sprites: TrackerAvatarSprites) {
        self.placement = placement
        self.sprites = sprites
        for layer in [behind, character, front] {
            root.addSublayer(layer)
        }
        for layer in [root, behind, character, front] {
            layer.actions = TrackerAvatarLayerActions.immediate
            layer.magnificationFilter = .nearest
            layer.minificationFilter = .nearest
        }
    }

    /// Shows the fidget's frames on the idle anchor.
    func show(art: TrackerAvatarFidgetArt) {
        guard art != self.art else {
            return
        }
        self.art = art
        let image = sprites.idleFrame(art.frame)
        character.contents = image
        behind.contents = art.behind.flatMap { sprites.fidgetEffectFrame(art.fidget, .behind, $0) }
        front.contents = art.front.flatMap { sprites.fidgetEffectFrame(art.fidget, .front, $0) }
        canvas = image.map { CGSize(width: $0.width, height: $0.height) } ?? .zero
        place(in: bounds, scale: scale)
    }

    func place(in bounds: CGRect, scale: CGFloat) {
        self.bounds = bounds
        self.scale = scale
        placeRoot(pixels: canvas, footRow: placement.footRow, bodyColumn: placement.bodyColumn, in: bounds, scale: scale)
        let local = CGRect(origin: .zero, size: root.bounds.size)
        for layer in [behind, character, front] {
            layer.frame = local
        }
    }

    /// A fidget has no motion of its own: the core steps its frames.
    func startMotion() {}

    func stopMotion() {}

    func setLids(shown: Bool) {}
}

/// The avatar's view. A pose change snaps: the shown rig hides and the new one shows at once. PixelLab's idle frames loop and its blink
/// stencil tracks the same frame. A fidget or another pose suspends both; idle resumes at its configured resume frame. An authored idle
/// loop cycles instead and has no separate blink or fidgets. Motion runs only
/// while the view is in a window and not under Reduce Motion; a pose change still shows then. A pose's finish holds the loop still
/// while it is on screen.
final class TrackerAvatarView: NSView {
    /// A rig is a pose drawn from its own art, or the idle fidget's frame.
    private enum RigKey: Hashable {
        case pose(TrackerAvatarPose)
        case fidget
        /// A familiar's entrance in the Worker Log, drawn in place of its pose while it plays.
        case entrance
    }

    /// The class's sprites the rigs draw from. A different class drops the rigs, which are built again from the new sprites.
    var sprites: TrackerAvatarSprites? {
        didSet {
            guard sprites !== oldValue else {
                return
            }
            resetRigs()
        }
    }

    private var rigs: [RigKey: any TrackerAvatarPoseRig] = [:]
    /// The idle's effect layers, built with the first idle shown. They stay up through a fidget and hide with any other pose.
    private var effectRigs: [TrackerAvatarIdleEffectRig] = []
    private var effectRigsBuilt = false
    /// The rig on screen, and its key.
    private var shownKey: RigKey?
    private var shown: (any TrackerAvatarPoseRig)?
    private var beat = 0
    private var finish: TimeInterval?
    private var enter: TimeInterval?
    private var reduceMotion = false
    private var blinkTimer: Timer?
    /// Whether the view's page is hidden: the motion stops while it is, whatever the window holds, and starts again when it shows.
    var isPaused = false {
        didSet {
            if isPaused != oldValue {
                updateMotion()
            }
        }
    }
    /// The size the art draws at, in points an art pixel: a class's pixel, or a company familiar's. Changing it re-places the rigs.
    var scale: CGFloat = TrackerAvatarDesign.pixelPoints {
        didSet {
            if scale != oldValue {
                shown?.stopMotion()
                placeRigs()
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        // Pose layers are anchored at the slot's baseline and may draw above its fixed bounds.
        layer?.masksToBounds = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        placeRigs()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
        updateMotion()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        if newOrigin != frame.origin { needsLayout = true }
        super.setFrameOrigin(newOrigin)
    }

    /// The slot can have a fractional origin, for instance above the session banner. Snap the shared
    /// body and foot anchor in window backing coordinates so every layer begins on the same pixel grid.
    private var spriteBounds: CGRect {
        guard let window else { return bounds }
        let anchor = CGPoint(x: bounds.midX, y: bounds.minY)
        let anchorRect = CGRect(origin: convert(anchor, to: nil), size: .zero)
        let snapped = window.backingAlignedRect(anchorRect, options: .alignAllEdgesNearest)
        let aligned = convert(snapped.origin, from: nil)
        return bounds.offsetBy(dx: aligned.x - anchor.x, dy: aligned.y - anchor.y)
    }

    private func placeRigs() {
        let bounds = spriteBounds
        rigs.values.forEach { $0.place(in: bounds, scale: scale) }
        effectRigs.forEach { $0.place(in: bounds, scale: scale) }
    }

    /// Shows `pose`. While `fidget` has art and the pose is idle, the fidget's art shows in its place. When `beat`
    /// has risen on the same pose, starts that pose's one-shot again from its lead-in. A `finish` (how far into the pose's finish
    /// it is) holds the pose's loop still while it shows. An `enter` (how far into the pose's enter it is) plays in place of the loop
    /// until it has run, and then the loop starts from its first frame.
    /// While `entrance` names how far into a familiar's entrance it is, the entrance shows in place of `pose` (its art has no entrance: the pose
    /// shows as before). Nothing shows for a nil `pose` with no entrance.
    func configure(pose: TrackerAvatarPose?, fidget: TrackerAvatarFidgetArt? = nil, beat: Int, finish: TimeInterval?, enter: TimeInterval? = nil,
                   entrance: TimeInterval? = nil, reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
        let playsEntrance = entrance != nil && sprites?.animation.entrance != nil
        let key = playsEntrance ? RigKey.entrance : Self.key(pose: pose, fidget: fidget)
        if key != shownKey {
            show(key)
        } else if beat != self.beat {
            shown?.stopMotion()
        }
        if let fidget, let rig = shown as? TrackerAvatarFidgetRig {
            rig.show(art: fidget)
        }
        if let entrance, playsEntrance, let rig = shown as? TrackerAvatarEntranceRig {
            rig.show(elapsed: entrance)
        }
        self.beat = beat
        self.finish = finish
        self.enter = enter
        updateMotion()
    }

    private static func key(pose: TrackerAvatarPose?, fidget: TrackerAvatarFidgetArt?) -> RigKey? {
        guard let pose else {
            return nil
        }
        return pose == .idle && fidget != nil ? .fidget : .pose(pose)
    }

    /// Snaps to `key`'s rig: the shown rig hides and the new one shows at once, with no fade. A pose without art shows nothing.
    private func show(_ key: RigKey?) {
        let previousKey = shownKey
        shown?.hide()
        shown = nil
        if let previousKey, previousKey != key, let previous = rigs.removeValue(forKey: previousKey) {
            previous.root.removeFromSuperlayer()
        }
        shownKey = key
        shown = key.flatMap(rig(for:))
        shown?.show()
        showIdleEffects(key == .pose(.idle) || key == .fidget)
    }

    /// Shows the idle's effect layers while the idle (or one of its fidgets) is on screen, and hides them otherwise.
    private func showIdleEffects(_ shown: Bool) {
        if shown {
            if !effectRigsBuilt, let sprites, let placement = sprites.animation.animation(for: .idle) {
                effectRigsBuilt = true
                effectRigs = [TrackerAvatarLayer.behind, .front].compactMap {
                    TrackerAvatarIdleEffectRig(kind: $0, placement: placement, sprites: sprites)
                }
                for rig in effectRigs {
                    rig.place(in: spriteBounds, scale: scale)
                    rig.root.isHidden = true
                    layer?.addSublayer(rig.root)
                }
            }
            for rig in effectRigs {
                rig.root.isHidden = false
            }
        } else {
            for rig in effectRigs {
                rig.stopMotion()
                rig.root.isHidden = true
                rig.root.removeFromSuperlayer()
            }
            effectRigs = []
            effectRigsBuilt = false
        }
    }

    /// The rig that draws `key`, built on first use from the class's sprites. Nil while there are no sprites, or the pose has no art.
    private func rig(for key: RigKey) -> (any TrackerAvatarPoseRig)? {
        if let rig = rigs[key] {
            return rig
        }
        guard let sprites, let rig = makeRig(for: key, sprites: sprites) else {
            return nil
        }
        rig.place(in: spriteBounds, scale: scale)
        rig.root.isHidden = true
        layer?.addSublayer(rig.root)
        rigs[key] = rig
        return rig
    }

    private func makeRig(for key: RigKey, sprites: TrackerAvatarSprites) -> (any TrackerAvatarPoseRig)? {
        switch key {
        case .fidget:
            guard let placement = sprites.animation.animation(for: .idle) else {
                return nil
            }
            return TrackerAvatarFidgetRig(placement: placement, sprites: sprites)
        case .entrance:
            guard let entrance = sprites.animation.entrance else {
                return nil
            }
            return TrackerAvatarEntranceRig(entrance: entrance, sprites: sprites)
        case .pose(let pose):
            guard let placement = sprites.animation.animation(for: pose) else {
                return nil
            }
            if pose.playKind == .layers && placement.loop == nil {
                return TrackerAvatarIdleRig(pose: pose, placement: placement, sprites: sprites)
            }
            // Barbarian keeps its authored idle loop, with no layered-idle blink or fidgets.
            return TrackerAvatarFrameRig(pose: pose, placement: placement, sprites: sprites)
        }
    }

    /// Drops every rig, the shown one included, so the next configure builds them from the current sprites.
    private func resetRigs() {
        shown?.hide()
        rigs.values.forEach { $0.root.removeFromSuperlayer() }
        rigs = [:]
        effectRigs.forEach { $0.root.removeFromSuperlayer() }
        effectRigs = []
        effectRigsBuilt = false
        shownKey = nil
        shown = nil
        updateMotion()
    }

    /// The shown pose moves while the view is on screen and motion is allowed. A finish or an enter shows its frames in place of the
    /// loop, which starts once the enter has run; any other state stops the motion.
    private func updateMotion() {
        guard window != nil, !reduceMotion, !isPaused else {
            shown?.stopMotion()
            effectRigs.forEach { $0.stopMotion() }
            stopBlinking()
            return
        }
        effectRigs.filter { !$0.root.isHidden }.forEach { $0.startMotion() }
        if let finish {
            (shown as? TrackerAvatarFrameRig)?.showFinish(elapsed: finish)
        } else if let enter {
            (shown as? TrackerAvatarFrameRig)?.showEnter(elapsed: enter)
        } else {
            shown?.startMotion()
        }
        if blinkingRig == nil {
            stopBlinking()
        } else {
            startBlinking()
        }
    }

    /// The shown idle layers, when they have eyes to blink. A fidget's frame has no eyelids, so the blink waits for it to end. An idle
    /// with no eyes has none to blink, and an idle that loops has no layers at all.
    private var blinkingRig: TrackerAvatarIdleRig? {
        guard shownKey == .pose(.idle), let rig = shown as? TrackerAvatarIdleRig, rig.canBlink else {
            return nil
        }
        return rig
    }

    /// Whether a blink is scheduled. The self-tests use it: an idle with no eyes schedules none.
    var isBlinkScheduled: Bool {
        blinkTimer != nil
    }

    #if DEBUG
    /// The pose on screen, for the switch timing: a fidget shows as idle, and nil with no rig on screen.
    var probePose: TrackerAvatarPose? {
        switch shownKey {
        case .pose(let pose)?: pose
        case .fidget?: .idle
        case .entrance?: .idle
        case nil: nil
        }
    }
    #endif

    /// Shows the eyelids over the eyes of an idle that has them, for the render previews; a blink does the same for a moment.
    func showEyelids(_ shown: Bool) {
        guard shownKey == .pose(.idle), let rig = self.shown as? TrackerAvatarIdleRig else {
            return
        }
        rig.setLids(shown: shown)
    }

    private func startBlinking() {
        guard blinkTimer == nil else {
            return
        }
        scheduleBlink()
    }

    private func stopBlinking() {
        blinkTimer?.invalidate()
        blinkTimer = nil
        shown?.setLids(shown: false)
    }

    private func scheduleBlink() {
        let wait = TimeInterval.random(in: TrackerAvatarDesign.blinkIntervalSeconds)
        blinkTimer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
            self?.blink()
        }
    }

    private func blink() {
        blinkingRig?.setLids(shown: true)
        blinkTimer = Timer.scheduledTimer(withTimeInterval: TrackerAvatarDesign.blinkClosedSeconds, repeats: false) { [weak self] _ in
            // A run-loop timer fires on the main thread, which is the view's actor.
            MainActor.assumeIsolated {
                self?.blinkingRig?.setLids(shown: false)
                self?.scheduleBlink()
            }
        }
    }
}
