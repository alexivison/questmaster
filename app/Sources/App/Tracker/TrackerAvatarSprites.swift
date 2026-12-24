import AppKit
import ImageIO
import QuestmasterCore

/// One session class's avatar: its `animation.json` and the art beside it in `Resources/Sprites/<class>/`. Art loads only on the bounded
/// background prefetch queue (`prefetch`, and `pin` for the pose a view wants), never on the main thread: every accessor here reads the
/// shared, byte-bounded LRU cache and answers nil for a frame that has not landed. A pose is ready (`hasPreparedPose`) once all its frames
/// are cached, and `trackerAvatarArtReady` says when. A class with no readable file has no sprites, and so no avatar.
@MainActor
final class TrackerAvatarSprites {
    let classID: String
    let animation: TrackerAvatarAnimation
    /// Whether these are a class's sprites or a familiar's, which sets how big a pixel draws in the attached slot.
    let kind: TrackerAvatarArtKind
    /// The idle figure's height in sprite pixels above its sole, read once when the class loads to size the shared slot.
    private(set) var idleFigureHeight: Int?
    /// The opaque columns of `01-idle-f1`, counted from its canvas's left edge: how wide the figure rests. Read once when the class loads,
    /// from the file, so a class with an authored idle loop (no layered idle) has them too. Nil while the still has no art.
    private(set) var restColumns: ClosedRange<Int>?
    /// The first and last opaque rows of `01-idle-f1`, counted from the top: the resting figure's height. Read once with the columns,
    /// because a designed familiar's company drop and its name tag ask for them on every tracker refresh.
    private(set) var restRows: ClosedRange<Int>?
    /// The shared calling-out bubble's height in art pixels, read once for all sprites: the Worker Log sizes its band by it.
    private(set) var bubbleHeight: Int?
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
    /// A pose's crop, set by its prefetch before the pose is ready.
    private var checkedCrops: [TrackerAvatarPose: CropCheck] = [:]
    /// The pose each view that draws these sprites wants on screen, by view: demanded at the view's priority until the view lets go.
    private struct Pin {
        weak var owner: AnyObject?
        let pose: TrackerAvatarPose
    }
    private var pins: [ObjectIdentifier: Pin] = [:]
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
    nonisolated private static let maximumPrefetchPoseBytes = 48 * 1_048_576

    /// The current background prefetch queue size, including the active work item. Used by deterministic avatar cache checks.
    static var outstandingPrefetchWork: Int {
        prefetchQueue.count + activePrefetchWork
    }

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
        measureRestingFigure()
        bubbleHeight = Self.sharedBubbleHeight(in: self.bubbleFolder)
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

    /// Reads `01-idle-f1` once, as the class loads (the library is built at launch, not on a switch), and keeps what the layout asks of it:
    /// the resting columns and rows, and the idle figure's height from idle's foot row to the still's top opaque row. All stay nil while the
    /// still has no art. The frame is measured and dropped; the cache gets it with the idle pose's prefetch.
    private func measureRestingFigure() {
        let url = folder.appendingPathComponent("01-idle-f1.png")
        guard let body = Self.decodedFrame(at: url, outline: Self.outlinesFrame(named: url.lastPathComponent) ? outline : nil) else {
            return
        }
        restColumns = Self.opaqueColumns(of: body)
        restRows = Self.opaqueRows(of: body)
        if let footRow = animation.animation(for: .idle)?.footRow, let topRow = restRows?.lowerBound {
            idleFigureHeight = TrackerTagLayout.figureHeight(topRow: topRow, footRow: footRow)
        }
    }

    private static var sharedBubbleHeights: [String: Int?] = [:]

    /// The height of `bubble.png` in `folder`, read once per folder (every class and familiar shares one).
    private static func sharedBubbleHeight(in folder: URL) -> Int? {
        if let known = sharedBubbleHeights[folder.path] {
            return known
        }
        let height = decodeFrame(at: folder.appendingPathComponent("bubble.png"))?.height
        sharedBubbleHeights[folder.path] = height
        return height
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
    /// the effects. Nil while its art is missing or has not been prefetched.
    func frame(_ pose: TrackerAvatarPose, _ layer: TrackerAvatarLayer, _ number: Int) -> CGImage? {
        let infix = switch layer {
        case .character: "-"
        case .behind: "-behind-"
        case .front: "-front-"
        }
        return cachedImage(named: "\(pose.resourceName)\(infix)f\(number)")
    }

    /// The pose's shared crop rectangle, when its complete set of PNGs matched the manifest. The prefetch verifies the set off the main thread
    /// before it publishes the pose, so a ready pose has its answer; a changed, added or missing frame uses the original canvas (nil).
    func crop(for pose: TrackerAvatarPose) -> TrackerCompanyCrop? {
        if case let .checked(crop)? = checkedCrops[pose] { return crop }
        return nil
    }

    /// The idle fidget's art frame `number` (`01-idle-f<n>`); nil while its art hasn't landed.
    func idleFrame(_ number: Int) -> CGImage? {
        frame(.idle, .character, number)
    }

    /// A fidget's own effect art, frame `number` of its `behind` or `front` track: `01-idle-fidget-<name>-<layer>-f<n>`. Nil while its art
    /// is missing, and for the character layer, which a fidget draws from `01-idle-f<n>`.
    func fidgetEffectFrame(_ fidget: String, _ layer: TrackerAvatarLayer, _ number: Int) -> CGImage? {
        layer == .character ? nil : cachedImage(named: "01-idle-fidget-\(fidget)-\(layer.rawValue)-f\(number)")
    }

    /// A small size's entrance PNG in its folder, named as the file names it; nil while it has not been loaded (`loadEntrance`). The entrance's
    /// own files are held apart from the cache (see `loadEntrance`), and a pose frame it reuses, the still, comes from the cache. Its figure
    /// parts carry the outline, and its effect layers stand bare, as the frames do.
    func entranceImage(_ file: String) -> CGImage? {
        let name = URL(fileURLWithPath: file).deletingPathExtension().lastPathComponent
        #if DEBUG
        if entranceImages[name] == nil, Self.decodesOnDemandForTesting {
            loadEntranceNow()
        }
        #endif
        return entranceImages[name] ?? (Self.pose(forFrameNamed: name) == nil ? nil : cachedImage(named: name))
    }

    /// The entrance's own PNGs (`entrance-*`) by name, while they are held for an entrance to play. They are not in the LRU: an entrance's
    /// frames are as large as the idle pose's, and play once, so a rig takes them when it is built and the sprites let go (`releaseEntrance`).
    private var entranceImages: [String: CGImage] = [:]
    private var isLoadingEntrance = false

    private var entranceFileNames: [String] {
        (animation.entrance?.files ?? []).map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
            .filter { Self.pose(forFrameNamed: $0) == nil }.sorted()
    }

    /// Whether an entrance can be built now: its own files are loaded and the idle still it stands on is ready.
    var isEntranceReady: Bool {
        #if DEBUG
        if Self.decodesOnDemandForTesting {
            loadEntranceNow()
        }
        #endif
        return animation.entrance != nil && entranceFileNames.allSatisfy { entranceImages[$0] != nil } && isReadyToDraw(.idle)
    }

    /// Whether the entrance's files are on their way.
    var awaitsEntrance: Bool {
        animation.entrance != nil && !entranceFileNames.allSatisfy { entranceImages[$0] != nil }
    }

    /// Decodes the entrance's files on a background queue, once, and posts `trackerAvatarArtReady` when they have landed.
    func loadEntrance() {
        guard animation.entrance != nil, !isLoadingEntrance, awaitsEntrance else {
            return
        }
        isLoadingEntrance = true
        let urls = entranceFileNames.map { folder.appendingPathComponent("\($0).png") }
        let outline = outline
        let owner = self
        Task.detached(priority: .utility) {
            let frames = Self.decodeEntrance(urls, outline: outline)
            await MainActor.run { owner.adoptEntrance(frames) }
        }
    }

    nonisolated private static func decodeEntrance(_ urls: [URL], outline: TrackerAvatarOutlineInk?) -> [String: CGImage]? {
        var frames: [String: CGImage] = [:]
        for url in urls {
            guard let image = decodedFrame(at: url, outline: outlinesFrame(named: url.lastPathComponent) ? outline : nil) else {
                return nil
            }
            frames[url.deletingPathExtension().lastPathComponent] = image
        }
        return frames
    }

    private func adoptEntrance(_ frames: [String: CGImage]?) {
        isLoadingEntrance = false
        guard let frames else {
            return
        }
        entranceImages = frames
        NotificationCenter.default.post(name: .trackerAvatarArtReady, object: self)
    }

    /// Lets go of the entrance's files once a rig holds them.
    func releaseEntrance() {
        entranceImages = [:]
    }

    #if DEBUG
    private func loadEntranceNow() {
        guard animation.entrance != nil, awaitsEntrance else { return }
        adoptEntrance(Self.decodeEntrance(entranceFileNames.map { folder.appendingPathComponent("\($0).png") }, outline: outline))
    }
    #endif

    /// The authored breathing PNG, named independently of the fidget frame sequence.
    func idleBreathingFrame(_ file: String) -> CGImage? {
        cachedImage(named: URL(fileURLWithPath: file).deletingPathExtension().lastPathComponent)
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

    /// What `measureFigureExtent` reads: the Battle Report measures every figure off the main thread (`DashboardFigureLibrary.warm`), from
    /// the files, and decodes and drops the frames, so measuring every class does not fill the shared cache.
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

    static func lidImage(size: CGSize, pixels: [TrackerAvatarPixel], colour: TrackerAvatarColour) -> CGImage? {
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

    /// The shared calling-out bubble, `Resources/Sprites/shared/bubble.png`, beside the class folders. Nil until a prefetch has loaded it.
    var bubble: CGImage? {
        cachedImage(named: "bubble")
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

    /// The decoded PNG `name`, from the cache; nil while it has not been prefetched or has been evicted. Never reads a file.
    private func cachedImage(named name: String) -> CGImage? {
        if let cached = TrackerAvatarFrameCache.shared.image(ownerID: cacheID, name: name) {
            return cached
        }
        #if DEBUG
        if Self.decodesOnDemandForTesting {
            // The frame comes back even when a full cache evicts it at once, so a case need not depend on what an earlier one left cached.
            return decodeForTesting(frameNamed: name)
        }
        #endif
        return nil
    }

    func hasPreparedPose(_ pose: TrackerAvatarPose) -> Bool {
        TrackerAvatarFrameCache.shared.isPrepared(ownerID: cacheID, pose: pose)
    }

    /// Whether a rig can be built for `pose` now: all its frames are in the cache.
    func isReadyToDraw(_ pose: TrackerAvatarPose) -> Bool {
        #if DEBUG
        if Self.decodesOnDemandForTesting {
            prepareForTesting(poses: [pose])
        }
        #endif
        return hasPreparedPose(pose)
    }

    /// Whether `pose` has art that is still on its way: the animation names it, it is not in the cache, and no prefetch has given it up.
    func awaitsArt(for pose: TrackerAvatarPose) -> Bool {
        animation.animation(for: pose) != nil && !hasPreparedPose(pose) && !unprefetchablePoses.contains(pose)
    }

    private func priority(for pose: TrackerAvatarPose?) -> TrackerAvatarCachePriority {
        pose.flatMap { posePriorities[$0] } ?? .incidental
    }

    /// Decodes demanded poses on a bounded background queue. A pose is attempted once while it remains demanded; eviction does not cause
    /// unchanged snapshots to decode it again. A missing pose can be retried when demand returns or it becomes attached.
    func prefetch(
        _ requested: [TrackerAvatarPose], priority: TrackerAvatarCachePriority? = nil,
        overrides: [TrackerAvatarPose: TrackerAvatarCachePriority] = [:]
    ) {
        lastRequest = (requested, priority, overrides)
        applyDemand(requested, priority: priority, overrides: overrides)
    }

    /// What the last `prefetch` asked for, without the views' pins, so a view that lets go demotes its pose again.
    private var lastRequest: (poses: [TrackerAvatarPose], priority: TrackerAvatarCachePriority?, overrides: [TrackerAvatarPose: TrackerAvatarCachePriority]) = ([], nil, [:])

    private func applyDemand(
        _ requested: [TrackerAvatarPose], priority: TrackerAvatarCachePriority?,
        overrides requestedOverrides: [TrackerAvatarPose: TrackerAvatarCachePriority]
    ) {
        // The poses views have pinned are demanded whatever the caller asks for, at least at the views' priority.
        var poses = requested
        var overrides = requestedOverrides
        // A view that is gone holds nothing.
        pins = pins.filter { $0.value.owner != nil }
        for pose in pins.values.map(\.pose) {
            if !poses.contains(pose) {
                poses.append(pose)
            }
            if (overrides[pose] ?? priority ?? defaultCachePriority).rawValue < pinPriority.rawValue {
                overrides[pose] = pinPriority
            }
        }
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

    /// What a pose's decode brings back: the crop its set verified, and its frames, nil when the pose is skipped (too large, or a frame
    /// does not decode); the shared bubble, when it was asked for.
    private struct PoseDecode {
        let crop: TrackerCompanyCrop?
        let frames: [(name: String, image: CGImage)]?
        let bubble: CGImage?
    }

    /// Everything one pose's decode needs, copied off the main actor.
    private struct PoseDecodeJob: Sendable {
        let pose: TrackerAvatarPose
        let folder: URL
        let bubbleURL: URL?
        let outline: TrackerAvatarOutlineInk?
        let candidate: TrackerCompanyCrop?
        let masks: Data?
        /// The most a pose may decode to; decoding on demand (the render previews) lifts it so a full-canvas reference pose can be read.
        let byteLimit: Int
    }

    private func decodeJob(for pose: TrackerAvatarPose, wantsBubble: Bool) -> PoseDecodeJob {
        PoseDecodeJob(
            pose: pose, folder: folder,
            bubbleURL: wantsBubble ? bubbleFolder.appendingPathComponent("bubble.png") : nil,
            outline: outline, candidate: cropCandidates[pose.resourceName], masks: outlineMasks, byteLimit: byteLimit
        )
    }

    private var byteLimit: Int {
        #if DEBUG
        if Self.decodesOnDemandForTesting { return .max }
        #endif
        return Self.maximumPrefetchPoseBytes
    }

    /// Whether this pose's decode should also load the shared bubble: only a calling-out pose draws it. Its height is known from launch
    /// (`bubbleHeight`), so the Worker Log's band does not wait for the image.
    private func wantsBubble(for pose: TrackerAvatarPose) -> Bool {
        pose == .callingOut && TrackerAvatarFrameCache.shared.image(ownerID: cacheID, name: "bubble") == nil
    }

    /// Reads a pose's files: the only place a sprite PNG is opened after launch. Runs on a background queue.
    nonisolated private static func decodePose(_ job: PoseDecodeJob) -> PoseDecode {
        let files = ((try? FileManager.default.contentsOfDirectory(at: job.folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "png" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let prefix = "\(job.pose.resourceName)-"
        let matching = files.filter { $0.lastPathComponent.hasPrefix(prefix) }
        let crop = job.candidate.flatMap { $0.valid(for: matching) ? $0 : nil }
        let estimatedBytes = crop.map { $0.decodedBytesPerFrame * matching.count } ?? matching.reduce(into: 0) { total, url in
            total += estimatedDecodedByteCount(at: url) ?? job.byteLimit &+ 1
        }
        var frames: [(name: String, image: CGImage)]?
        if estimatedBytes <= job.byteLimit {
            let decoded = matching.compactMap { url in
                decodedFrame(at: url, outline: outlinesFrame(named: url.lastPathComponent) ? job.outline : nil, crop: crop, masks: job.masks)
                    .map { (url.deletingPathExtension().lastPathComponent, $0) }
            }
            if decoded.count == matching.count && !matching.isEmpty {
                frames = decoded
            }
        }
        return PoseDecode(crop: crop, frames: frames, bubble: job.bubbleURL.flatMap { decodeFrame(at: $0) })
    }

    private func decodePrefetch(_ poses: [TrackerAvatarPose]) {
        guard let pose = poses.first else { finishPrefetch([], deferred: []); return }
        let deferred = Array(poses.dropFirst())
        let job = decodeJob(for: pose, wantsBubble: wantsBubble(for: pose))
        let owner = self
        Task.detached(priority: .utility) {
            let decoded = Self.decodePose(job)
            await MainActor.run {
                owner.apply(decoded, for: pose)
                owner.finishPrefetch([pose], deferred: deferred)
            }
        }
    }

    /// Takes a pose's decode into the cache. The bubble goes in first, so a calling-out pose is never ready without it.
    private func apply(_ decoded: PoseDecode, for pose: TrackerAvatarPose) {
        checkedCrops[pose] = .checked(decoded.crop)
        if let bubble = decoded.bubble {
            adoptBubble(bubble)
        }
        if let frames = decoded.frames {
            adopt(frames, for: pose)
        } else {
            skipPrefetch(pose)
        }
    }

    #if DEBUG
    /// Whether a frame the cache lacks is decoded where it is asked for, on the calling thread, through the same decode the prefetch runs. The
    /// render previews turn it on so they need not wait on the queue.
    static var decodesOnDemandForTesting = false

    private func decodeForTesting(frameNamed name: String) -> CGImage? {
        let pose: TrackerAvatarPose = name == "bubble" ? .callingOut : Self.pose(forFrameNamed: name) ?? .idle
        guard animation.animation(for: pose) != nil else { return nil }
        guard !hasPreparedPose(pose) else { return TrackerAvatarFrameCache.shared.image(ownerID: cacheID, name: name) }
        demandedPoses.insert(pose)
        let decoded = Self.decodePose(decodeJob(for: pose, wantsBubble: wantsBubble(for: pose)))
        apply(decoded, for: pose)
        return TrackerAvatarFrameCache.shared.image(ownerID: cacheID, name: name)
            ?? (name == "bubble" ? decoded.bubble : decoded.frames?.first { $0.name == name }?.image)
    }

    /// Decodes `poses` (every pose the animation names when nil) on the calling thread and publishes them as a prefetch would.
    func prepareForTesting(poses: [TrackerAvatarPose]? = nil) {
        for pose in poses ?? TrackerAvatarPose.allCases where animation.animation(for: pose) != nil {
            guard !hasPreparedPose(pose) else { continue }
            demandedPoses.insert(pose)
            apply(Self.decodePose(decodeJob(for: pose, wantsBubble: wantsBubble(for: pose))), for: pose)
        }
    }
    #endif

    private func adopt(_ frames: [(name: String, image: CGImage)], for pose: TrackerAvatarPose) {
        guard demandedPoses.contains(pose) else { return }
        TrackerAvatarFrameCache.shared.insertPrefetched(
            frames, ownerID: cacheID, priority: priority(for: pose), pose: pose
        )
        NotificationCenter.default.post(name: .trackerAvatarArtReady, object: self)
    }

    /// The priority a pose a view wants on screen is held at: the attached avatar's, or the attached company's for a Worker Log familiar.
    private var pinPriority: TrackerAvatarCachePriority {
        defaultCachePriority == .speculativeCompany ? .attachedCompany : .attachedAvatar
    }

    /// Says which pose `owner`, a view drawing these sprites, wants (nil: none, as it leaves the screen). The pose is demanded as long as
    /// the view holds it, on top of whatever the tracker's prefetch asks for, so a pose the director moves to is decoded without waiting
    /// for the next tracker update.
    func pin(_ pose: TrackerAvatarPose?, by owner: AnyObject) {
        let id = ObjectIdentifier(owner)
        guard pins[id]?.pose != pose else {
            return
        }
        pins[id] = pose.map { Pin(owner: owner, pose: $0) }
        applyDemand(lastRequest.poses, priority: lastRequest.priority, overrides: lastRequest.overrides)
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
        applyDemand(orderedDemand, priority: .incidental, overrides: posePriorities)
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
        // `while` loops, as in `TrackerCompanyOutline.ring`: a `for` over a range is a generic call per pixel in a build with no optimisation.
        pixels.withUnsafeBufferPointer { source in
            opaque.withUnsafeMutableBufferPointer { mask in
                var index = 0
                while index < count {
                    mask[index] = source[index * bytesPerPixel + alphaByte] > 0
                    index += 1
                }
            }
        }
        let ring = TrackerCompanyOutline.ring(opaque: opaque, width: width, height: height)
        pixels.withUnsafeMutableBufferPointer { target in
            ring.withUnsafeBufferPointer { ring in
                var index = 0
                while index < count {
                    if ring[index] {
                        let offset = index * bytesPerPixel
                        target[offset] = ink.red
                        target[offset + 1] = ink.green
                        target[offset + 2] = ink.blue
                        target[offset + 3] = 0xff
                    }
                    index += 1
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
