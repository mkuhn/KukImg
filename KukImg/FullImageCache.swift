import AppKit
import ImageIO
import Photos
import UniformTypeIdentifiers

/// The area, in pixels, a photo has to fill on screen. Photos are decoded to
/// fit it, not to their native resolution: that keeps stepping through
/// 50-megapixel files quick, and a portrait photo on a landscape screen small.
/// Both sides are rounded up to a 512 px step so the detail pane and a slightly
/// resized window share decodes. Native decode happens only when zoom actually
/// needs the extra pixels.
nonisolated struct DecodeBox: Hashable, Sendable {
    static let step = 512
    static let minimum = 1024
    static let maximum = 8192

    let width: Int
    let height: Int

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    /// Nil until the viewport has been laid out.
    init?(viewport: CGSize, scale: CGFloat) {
        guard viewport.width > 0, viewport.height > 0, scale > 0 else { return nil }
        func side(_ points: CGFloat) -> Int {
            let rounded = Int((points * scale / CGFloat(Self.step)).rounded(.up)) * Self.step
            return min(Self.maximum, max(Self.minimum, rounded))
        }
        self.init(width: side(viewport.width), height: side(viewport.height))
    }

    /// Longest side of an image of the given size once fitted into the box;
    /// never more than it has.
    func fittedLongestSide(width w: CGFloat, height h: CGFloat) -> CGFloat {
        guard w > 0, h > 0 else { return CGFloat(max(width, height)) }
        let factor = min(CGFloat(width) / w, CGFloat(height) / h, 1)
        return (max(w, h) * factor).rounded(.up)
    }

    /// Whether an image of this size has all the pixels the box can show.
    func isFilled(by size: CGSize) -> Bool {
        size.width >= CGFloat(width) - 1 || size.height >= CGFloat(height) - 1
    }

    func contains(_ other: DecodeBox) -> Bool {
        width >= other.width && height >= other.height
    }
}

/// A decoded photo and what it is good for.
nonisolated struct DisplayImage: Sendable {
    let image: NSImage
    /// The decode has every pixel of the photo.
    let isNative: Bool
    /// The box it was decoded for; nil for a native decode.
    let box: DecodeBox?

    func resolves(_ wanted: DecodeBox) -> Bool {
        isNative || box?.contains(wanted) == true || wanted.isFilled(by: image.pixelDimensions)
    }
}

/// Decoded photos, least recently used evicted first. The pixels are purgeable
/// (`PurgeableBitmap`), so the limits only bound what is kept while nobody else
/// needs the memory.
nonisolated final class BitmapStore: @unchecked Sendable {
    private enum Pixels {
        case purgeable(PurgeableBitmap)
        /// Fallback for layouts `PurgeableBitmap` can't hold.
        case plain(NSImage)

        var isIntact: Bool {
            switch self {
            case .purgeable(let bitmap): bitmap.isIntact
            case .plain: true
            }
        }

        func makeImage() -> NSImage? {
            switch self {
            case .purgeable(let bitmap): bitmap.makeImage()
            case .plain(let image): image
            }
        }
    }

    private struct Entry {
        let pixels: Pixels
        let size: CGSize
        let cost: Int
        let isNative: Bool
        let box: DecodeBox?
        var lastUse: Int

        func resolves(_ wanted: DecodeBox) -> Bool {
            isNative || box?.contains(wanted) == true || wanted.isFilled(by: size)
        }
    }

    private let costLimit: Int
    private let countLimit: Int
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var totalCost = 0
    private var clock = 0
    private var purgeSeen: ContinuousClock.Instant?

    init(costLimit: Int, countLimit: Int) {
        self.costLimit = costLimit
        self.countLimit = countLimit
    }

    /// When an entry was last found discarded by the kernel, i.e. the system
    /// needed the memory for something else.
    var lastPurge: ContinuousClock.Instant? { lock.withLock { purgeSeen } }

    /// The entry's image if it is good enough for `box` (nil: any size will do).
    func image(_ key: String, for box: DecodeBox?) -> DisplayImage? {
        lock.withLock {
            guard let entry = entries[key], box.map(entry.resolves) ?? true else { return nil }
            guard let image = entry.pixels.makeImage() else {
                dropPurged(key)
                return nil
            }
            touch(key)
            return DisplayImage(image: image, isNative: entry.isNative, box: entry.box)
        }
    }

    /// Size in bytes of an entry good enough for `box`, marking it as used.
    /// Doesn't make an image, so it is cheap to ask for many entries.
    func cost(_ key: String, for box: DecodeBox) -> Int? {
        lock.withLock {
            guard let entry = entries[key], entry.resolves(box) else { return nil }
            guard entry.pixels.isIntact else {
                dropPurged(key)
                return nil
            }
            touch(key)
            return entry.cost
        }
    }

    func insert(_ source: CGImage, key: String, isNative: Bool, box: DecodeBox?) -> DisplayImage? {
        // The copy happens outside the lock: the main thread takes it for lookups.
        let size = CGSize(width: source.width, height: source.height)
        let pixels: Pixels
        let image: NSImage
        if let bitmap = PurgeableBitmap(copying: source), let made = bitmap.makeImage() {
            pixels = .purgeable(bitmap)
            image = made
        } else {
            image = NSImage(cgImage: source, size: size)
            pixels = .plain(image)
        }
        let cost = source.bytesPerRow * source.height
        lock.withLock {
            // A smaller decode that finished late must not replace a bigger one.
            if let old = entries[key], old.cost > cost, old.pixels.isIntact { return }
            remove(key)
            clock += 1
            entries[key] = Entry(
                pixels: pixels, size: size, cost: cost, isNative: isNative, box: box, lastUse: clock
            )
            totalCost += cost
            while entries.count > 1, totalCost > costLimit || entries.count > countLimit,
                  let oldest = entries.min(by: { $0.value.lastUse < $1.value.lastUse }) {
                remove(oldest.key)
            }
        }
        return DisplayImage(image: image, isNative: isNative, box: box)
    }

    func removeAll() {
        lock.withLock {
            entries.removeAll()
            totalCost = 0
        }
    }

    /// Discards all pixels not in use, as the kernel would under pressure.
    func purgeForTesting() {
        lock.withLock {
            for entry in entries.values {
                if case .purgeable(let bitmap) = entry.pixels { bitmap.discardForTesting() }
            }
        }
    }

    // MARK: Called with the lock held

    private func touch(_ key: String) {
        clock += 1
        entries[key]?.lastUse = clock
    }

    private func remove(_ key: String) {
        if let old = entries.removeValue(forKey: key) { totalCost -= old.cost }
    }

    private func dropPurged(_ key: String) {
        remove(key)
        purgeSeen = .now
    }
}

/// Cache of decoded photos, so stepping to a recent or prefetched one is
/// instant. A photo has one display-size entry, the biggest decoded so far.
actor FullImageCache {
    static let shared = FullImageCache()

    /// Lookups skip the actor: the viewer needs them synchronously to swap
    /// photos without a blank frame.
    private nonisolated let display: BitmapStore
    /// Native decodes for deep zoom, kept apart because one takes the room of
    /// many display-size photos.
    private nonisolated let natives = BitmapStore(costLimit: .max, countLimit: 2)

    /// Decodes started but not finished, so the viewer and the prefetch asking
    /// for the same photo share one decode instead of racing.
    private var inFlight: [String: Task<DisplayImage?, Never>] = [:]

    init(costLimit: Int = Int(ProcessInfo.processInfo.physicalMemory / 2), countLimit: Int = 2000) {
        display = BitmapStore(costLimit: costLimit, countLimit: countLimit)
    }

    private static func key(_ item: ImageItem) -> String {
        switch item.origin {
        case .file:          "f|\(item.url.path)|\(item.modifiedAt.timeIntervalSince1970)"
        case .asset:         "a|\(item.url.path)"
        }
    }

    /// A decode already in memory that is sharp enough for `box` (nil asks for
    /// native only).
    nonisolated func cached(for item: ImageItem, box: DecodeBox?) -> DisplayImage? {
        let key = Self.key(item)
        if let box, let hit = display.image(key, for: box) { return hit }
        return natives.image(key, for: nil)
    }

    /// The sharpest decode of the item in memory at any size — a good
    /// stand-in while a bigger one is decoded (e.g. entering fullscreen).
    nonisolated func largestCached(for item: ImageItem) -> NSImage? {
        let key = Self.key(item)
        return (natives.image(key, for: nil) ?? display.image(key, for: nil))?.image
    }

    /// Bytes of the display-size decode if it is in memory and sharp enough.
    nonisolated func cachedCost(for item: ImageItem, box: DecodeBox) -> Int? {
        display.cost(Self.key(item), for: box)
    }

    /// When the system was last seen to have taken photos out of the cache.
    nonisolated var lastPurge: ContinuousClock.Instant? { display.lastPurge }

    nonisolated func removeAll() {
        display.removeAll()
        natives.removeAll()
    }

    nonisolated func purgeForTesting() { display.purgeForTesting() }

    /// Decodes the photo to fit `box`; nil decodes natively. Without
    /// `allowsNetwork` a Photos item that isn't on this Mac gives nil.
    func image(for item: ImageItem, box: DecodeBox?, allowsNetwork: Bool = true) async -> DisplayImage? {
        if let hit = cached(for: item, box: box) { return hit }
        let key = Self.key(item)
        let request = "\(key)|\(box.map { "\($0.width)x\($0.height)" } ?? "native")\(allowsNetwork ? "" : "|local")"
        if let running = inFlight[request] { return await running.value }

        // Deliberately not tied to the caller's cancellation: other waiters
        // may join, and a finished decode is cached for the next arrow-key hit.
        let store = box == nil ? natives : display
        let task = Task.detached(priority: .userInitiated) { () -> DisplayImage? in
            guard let decoded = await Self.load(item, box: box, allowsNetwork: allowsNetwork) else { return nil }
            return store.insert(decoded.image, key: key, isNative: decoded.isNative, box: box)
        }
        inFlight[request] = task
        let image = await task.value
        inFlight[request] = nil
        return image
    }

    private nonisolated static func load(
        _ item: ImageItem, box: DecodeBox?, allowsNetwork: Bool
    ) async -> ImageDecoder.Decoded? {
        switch item.origin {
        case .file:
            return ImageDecoder.decode(url: item.url, box: box)
        case .asset(let id):
            // PhotoKit renders a display-size image from its own derivatives
            // (often without touching iCloud); only deep zoom needs the export.
            if let box, let decoded = await loadFromPhotos(id, box: box, allowsNetwork: allowsNetwork) {
                return decoded
            }
            guard allowsNetwork || FileManager.default.fileExists(atPath: item.url.path) else { return nil }
            guard let url = await PhotosMaterializer.shared.fileURL(for: id, cachedAt: item.url) else {
                return nil
            }
            return ImageDecoder.decode(url: url, box: box)
        }
    }

    private nonisolated static func loadFromPhotos(
        _ id: String, box: DecodeBox, allowsNetwork: Bool
    ) async -> ImageDecoder.Decoded? {
        guard let asset = PhotosAssetRegistry.shared.asset(for: id) else { return nil }
        let longest = box.fittedLongestSide(width: CGFloat(asset.pixelWidth), height: CGFloat(asset.pixelHeight))
        guard let image = await PhotosImages.image(
                  for: id, pixelSize: longest, quality: .display, allowsNetwork: allowsNetwork
              ),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        // A small local stand-in must not pass for the sharp photo later on.
        if !allowsNetwork, CGFloat(max(cg.width, cg.height)) < longest * 0.9 { return nil }
        let native = max(asset.pixelWidth, asset.pixelHeight)
        return ImageDecoder.Decoded(image: cg, isNative: native > 0 && max(cg.width, cg.height) >= native - 1)
    }
}

nonisolated enum ImageDecoder {
    struct Decoded {
        let image: CGImage
        /// Has every pixel of the photo.
        let isNative: Bool
    }

    /// Full-image decode, fitted into `box` or at native size without one. Uses
    /// CGImageSourceCreateThumbnailAtIndex even for the native size because,
    /// unlike CGImageSourceCreateImageAtIndex, it applies the EXIF orientation,
    /// so portrait photos aren't shown rotated.
    ///
    /// Camera RAW files carry a large embedded JPEG preview; when it is close
    /// to the requested size it is used instead of demosaicing the raw data,
    /// which is what makes stepping through RAW folders fast.
    static func decode(url: URL, box: DecodeBox? = nil) -> Decoded? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        var w = props?[kCGImagePropertyPixelWidth] as? CGFloat ?? 0
        var h = props?[kCGImagePropertyPixelHeight] as? CGFloat ?? 0
        // Orientations 5–8 are turned by 90°; the box applies to the upright photo.
        if let orientation = props?[kCGImagePropertyOrientation] as? Int, orientation >= 5 { swap(&w, &h) }
        let native = max(w, h)
        guard let box else {
            return thumbnail(src, maxPixelSize: max(native, 1), fromImage: true).map { Decoded(image: $0, isNative: true) }
        }

        let target = box.fittedLongestSide(width: w, height: h)
        func decoded(_ cg: CGImage) -> Decoded {
            Decoded(image: cg, isNative: native > 0 && CGFloat(max(cg.width, cg.height)) >= native - 1)
        }
        if isRaw(src), let embedded = thumbnail(src, maxPixelSize: target, fromImage: false),
           CGFloat(max(embedded.width, embedded.height)) >= target * 0.8 {
            return decoded(embedded)
        }
        return thumbnail(src, maxPixelSize: target, fromImage: true).map(decoded)
    }

    /// Small thumbnail for the grid when QuickLook can't make one. RAW files
    /// use their embedded preview; other formats decode the image (a JPEG's
    /// embedded EXIF thumbnail is far too small for a grid cell).
    static func thumbnail(url: URL, maxPixelSize: CGFloat) -> NSImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        guard let cg = thumbnail(src, maxPixelSize: maxPixelSize, fromImage: !isRaw(src))
            ?? thumbnail(src, maxPixelSize: maxPixelSize, fromImage: true)
        else { return nil }
        return NSImage(cgImage: cg, size: .zero)
    }

    private static func thumbnail(_ src: CGImageSource, maxPixelSize: CGFloat, fromImage: Bool) -> CGImage? {
        if Task.isCancelled { return nil }
        let opts: [CFString: Any] = [
            fromImage ? kCGImageSourceCreateThumbnailFromImageAlways
                      : kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(maxPixelSize, 1)
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    static func isRaw(_ src: CGImageSource) -> Bool {
        guard let type = CGImageSourceGetType(src) as String?, let uti = UTType(type) else { return false }
        return uti.conforms(to: .rawImage)
    }

    /// True only for genuinely animated formats. Multi-image containers such
    /// as multi-page TIFF, ICO or RAW files with previews are not animations.
    static func isAnimated(url: URL) -> Bool {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(src) > 1,
              let type = CGImageSourceGetType(src) as String?,
              let uti = UTType(type)
        else { return false }
        return uti.conforms(to: .gif) || uti.conforms(to: .png) || uti.conforms(to: .webP)
            || uti.identifier == "public.heics"
    }
}
