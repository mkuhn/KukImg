import SwiftUI
import AppKit
import ImageIO

enum ZoomMode: Equatable {
    case fit
    case zoom(CGFloat)  // 1.0 = one image pixel per screen pixel
}

/// Zoom arithmetic shared by the detail view and the fullscreen viewer.
struct ZoomMath {
    let containerSize: CGSize
    let pixelSize: CGSize?
    let displayScale: CGFloat

    var imagePointSize: CGSize {
        guard let px = pixelSize, px.width > 0, px.height > 0 else {
            return CGSize(width: 1, height: 1)
        }
        return CGSize(width: px.width / displayScale, height: px.height / displayScale)
    }

    /// Zoom factor that fits the image into the current container.
    var fittedZoom: CGFloat {
        let pts = imagePointSize
        guard containerSize.width > 0, containerSize.height > 0 else { return 1 }
        return min(containerSize.width / pts.width, containerSize.height / pts.height)
    }

    func zoomValue(of mode: ZoomMode) -> CGFloat {
        switch mode {
        case .fit: fittedZoom
        case .zoom(let z): z
        }
    }

    func apply(_ command: ZoomCommand, to mode: ZoomMode) -> ZoomMode {
        switch command {
        case .zoomIn:     .zoom((zoomValue(of: mode) * 1.25).clamped(to: 0.05...20))
        case .zoomOut:    .zoom((zoomValue(of: mode) / 1.25).clamped(to: 0.05...20))
        case .actualSize: .zoom(1.0)
        case .fit:        .fit
        }
    }

    func label(for mode: ZoomMode) -> String {
        switch mode {
        case .fit:
            // Without the real dimensions the percentage would be nonsense.
            guard pixelSize != nil else { return String(localized: "Fit") }
            let percent = Int((fittedZoom * 100).rounded())
            return String(localized: "Fit · \(percent)%")
        case .zoom(let z):
            return "\(Int((z * 100).rounded()))%"
        }
    }
}

/// The point of a photo in the middle of the viewport, as a fraction of the
/// photo's size, so it carries over to a photo with other dimensions.
nonisolated struct PanPosition: Equatable {
    let x: CGFloat
    let y: CGFloat

    init?(center: CGPoint, in size: CGSize) {
        guard size.width > 0, size.height > 0 else { return nil }
        x = center.x / size.width
        y = center.y / size.height
    }

    func center(in size: CGSize) -> CGPoint {
        CGPoint(x: x * size.width, y: y * size.height)
    }
}

/// Tells a single step to a photo from skimming past several.
nonisolated struct SkimDetector {
    /// Changes closer together than this count as skimming. Longer than the
    /// time between quick key taps.
    static let interval = Duration.milliseconds(300)

    private var lastChange: ContinuousClock.Instant?
    private var isSingleStep = false

    mutating func photoChanged(at now: ContinuousClock.Instant) {
        isSingleStep = lastChange.map { $0.duration(to: now) >= Self.interval } ?? true
        lastChange = now
    }

    /// Whether to decode without waiting. True once per single step: later
    /// decodes of the same photo come from resizing the window, which has to
    /// settle first.
    mutating func takeImmediateDecode() -> Bool {
        defer { isSingleStep = false }
        return isSingleStep
    }
}

/// The image surface shared by DetailView and FullscreenView: progressive
/// loading, animation playback, and zoom & pan. Tells `DisplayPrefetcher` which
/// photo is shown so it can decode the ones around it.
///
/// Loading, cheapest first:
/// 1. a decode already in memory (stepping back, or a prefetched neighbour)
///    is shown in the same update as the selection change, with no debounce;
/// 2. otherwise the sharpest grid thumbnail in memory bridges the gap; if there
///    is none, the previous photo stays up until a thumbnail is ready, so the
///    canvas is never blank between two photos;
/// 3. the photo is decoded to the viewport's size: at once after a single step
///    or click, after a short debounce when photos follow each other quickly
///    (`SkimDetector`), so quick key taps don't decode every photo they pass. A
///    held arrow key waits for each photo (`HeldKeyStepper`), so it skips the
///    debounce as well;
/// 4. the native-resolution decode happens only once zoom needs its pixels.
///
/// A zoomed-in view stays at its zoom level and position when the photo changes.
struct PhotoCanvas: View {
    @Environment(AppModel.self) private var model
    @Environment(\.displayScale) private var scale
    let item: ImageItem
    @Binding var zoomMode: ZoomMode
    /// Native pixel dimensions, reported for the parent's zoom label.
    @Binding var pixelSize: CGSize?
    let backgroundColor: NSColor

    @State private var decoded: DisplayImage?
    @State private var preview: NSImage?
    /// Set for animations; playback happens in the AppKit layer.
    @State private var animatedURL: URL?
    @State private var animationChecked = false
    /// Decode size the viewport calls for (nil until it has been laid out).
    @State private var box: DecodeBox?
    /// The item the current state belongs to. Trails `item` while a photo that
    /// isn't in memory yet is fetched and the previous one stays on screen.
    @State private var loadedItem: ImageItem?
    /// The item whose decode failed: there is nothing more to wait for.
    @State private var failedItem: ImageItem?
    /// Set once loading takes long enough to be worth a spinner.
    @State private var showsSpinner = false
    /// Set when the current zoom outresolves the decode; drives the lazy
    /// native-size decode task.
    @State private var nativeRequest: ImageItem?
    @State private var skimDetector = SkimDetector()

    private struct LoadKey: Hashable {
        let item: ImageItem
        let box: DecodeBox?
    }

    private struct SpinnerKey: Hashable {
        let item: ImageItem
        let isLoading: Bool
    }

    private static let spinnerDelay = Duration.milliseconds(300)

    private var isLoading: Bool {
        loadedItem != item || (decoded == nil && animatedURL == nil && failedItem != item)
    }

    var body: some View {
        ZStack {
            Color(nsColor: backgroundColor)
            if let image = decoded?.image ?? preview {
                ZoomableImageView(
                    image: image,
                    animatedURL: animatedURL,
                    pointSize: documentPointSize(fallback: image),
                    backgroundColor: backgroundColor,
                    zoom: $zoomMode
                )
                .overlay(alignment: .topTrailing) {
                    if isLoading && showsSpinner {
                        ProgressView()
                            .controlSize(.small)
                            .padding(8)
                            .background(.thinMaterial, in: Capsule())
                            .padding(8)
                    }
                }
            } else if showsSpinner {
                ProgressView()
                    .tint(backgroundColor == .black ? Color.white : nil)
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            box = DecodeBox(viewport: size, scale: scale)
        }
        .onChange(of: zoomMode) { _, _ in requestNativeIfNeeded() }
        // Runs before the frame with the new item is drawn, unlike the tasks
        // below, so a photo in memory replaces the old one without a gap.
        .onChange(of: item, initial: true) { _, new in
            skimDetector.photoChanged(at: .now)
            showFromMemory(new, box: box)
        }
        // Fires in the update that puts the finished photo on screen, so the
        // next key repeat is handled only after it was drawn.
        .onChange(of: isLoading ? nil : item, initial: true) { _, shown in
            model.keyStepper.shownItem = shown
        }
        .onAppear { model.keyStepper.canvasAppeared() }
        .onDisappear {
            model.keyStepper.canvasDisappeared()
            if !model.keyStepper.hasCanvas { model.displayPrefetcher.cancelAll() }
        }
        .task(id: SpinnerKey(item: item, isLoading: isLoading)) {
            showsSpinner = false
            guard isLoading else { return }
            try? await Task.sleep(for: Self.spinnerDelay)
            guard !Task.isCancelled else { return }
            showsSpinner = true
        }
        .task(id: nativeRequest) {
            guard let target = nativeRequest else { return }
            // Stepping while zoomed in asks for every photo passed, and a
            // native decode that has started can't be stopped.
            try? await Task.sleep(for: ImageLoading.settleDelay)
            guard !Task.isCancelled else { return }
            let img = await ImageLoading.fullImage(for: target)
            if !Task.isCancelled, let img, loadedItem == target {
                decoded = img
            }
        }
        // Keyed on the whole item (not just the URL) so an externally modified
        // file reloads — the item's modifiedAt changes on rescan — and on the
        // box, so growing the window (or entering fullscreen) sharpens it.
        .task(id: LoadKey(item: item, box: box)) { await load() }
    }

    private func documentPointSize(fallback image: NSImage) -> CGSize {
        if let px = pixelSize, px.width > 0, px.height > 0 {
            return CGSize(width: px.width / scale, height: px.height / scale)
        }
        // Pixel dimensions not known yet: size the document from the bitmap.
        let px = image.pixelLongestSide
        let pts = max(image.size.width, image.size.height)
        guard px > 0, pts > 0 else { return image.size }
        let factor = px / pts / scale
        return CGSize(width: image.size.width * factor, height: image.size.height * factor)
    }

    /// Replaces the photo on screen in one step. Image, dimensions and zoom have
    /// to change together: the new photo in the old one's document size would be
    /// drawn distorted.
    private func present(_ target: ImageItem, preview newPreview: NSImage?) {
        let newSize = ImageLoading.knownPixelSize(for: target)
        // A new canvas has no position to keep, and without the dimensions the
        // zoom level would apply to the size of the thumbnail.
        if loadedItem == nil || newSize == nil { zoomMode = .fit }
        loadedItem = target
        decoded = nil
        preview = newPreview
        animatedURL = nil
        animationChecked = false
        nativeRequest = nil
        failedItem = nil
        pixelSize = newSize
    }

    /// Whether the photo on screen is zoomed, so the next one has to be too.
    private var carriesZoom: Bool { loadedItem != nil && zoomMode != .fit }

    /// Switches to `target` using only what is in memory: a big enough decode,
    /// or else a smaller one or the best thumbnail. Leaves the previous photo
    /// up when there is nothing to show yet.
    private func showFromMemory(_ target: ImageItem, box: DecodeBox?) {
        guard loadedItem != target else { return }
        if carriesZoom {
            // `load` reads the dimensions first; until then the old photo stays.
            guard ImageLoading.knownPixelSize(for: target) != nil else { return }
            // Going back and forth between two zoomed photos stays sharp.
            if let native = ImageLoading.cachedFullImage(for: target) {
                present(target, preview: nil)
                show(native)
                return
            }
        }
        if let box, let decode = ImageLoading.cachedDisplayImage(for: target, box: box) {
            present(target, preview: nil)
            show(decode)
        } else if let standIn = ImageLoading.largestCachedDisplayImage(for: target)
                    ?? ImageLoading.cachedThumbnail(for: target, scale: scale) {
            present(target, preview: standIn)
        }
    }

    private func load() async {
        let target = item
        let box = box
        showFromMemory(target, box: box)
        if loadedItem != target, carriesZoom, ImageLoading.knownPixelSize(for: target) == nil {
            _ = await ImageLoading.metadata(for: target)
            guard !Task.isCancelled else { return }
            showFromMemory(target, box: box)
        }
        if loadedItem != target {
            let thumb = await ImageLoading.thumbnail(for: target, pointSize: 512, scale: scale)
            guard !Task.isCancelled else { return }
            // Also without a thumbnail: the previous photo must not linger
            // under the new one's name.
            present(target, preview: thumb)
        }
        guard animatedURL == nil else { return }

        // The viewport grew (or was just laid out) and memory has a decode
        // that is big enough for it.
        if let box, !isResolved(box),
           let cached = ImageLoading.cachedDisplayImage(for: target, box: box) {
            show(cached)
        }
        // Dimensions came only from memory so far; the file is read after any
        // debounce, so skimming past photos doesn't touch the disk.
        guard let box else { return }

        let needsDecode = !isResolved(box)
        if needsDecode, !skimDetector.takeImmediateDecode(), !model.keyStepper.isHolding {
            // 3. Debounce, then decode at viewport size.
            try? await Task.sleep(for: ImageLoading.settleDelay)
            guard !Task.isCancelled else { return }
        }
        if pixelSize == nil, let meta = await ImageLoading.metadata(for: target) {
            guard !Task.isCancelled else { return }
            pixelSize = meta.pixelSize
        }
        // Checked even when a decode came from the cache: the neighbour
        // prefetch decodes an animation's first frame like any still image.
        if !animationChecked {
            let url = await ImageLoading.animationURL(for: target)
            guard !Task.isCancelled else { return }
            animationChecked = true
            if let url {
                animatedURL = url
                prefetch(around: target, box: box)
                return
            }
        }
        if needsDecode {
            let img = await ImageLoading.displayImage(for: target, box: box)
            guard !Task.isCancelled else { return }
            guard let img else {
                failedItem = target
                return
            }
            show(img)
        }
        // The user may have zoomed in while the decode was running.
        requestNativeIfNeeded()
        prefetch(around: target, box: box)
    }

    private func show(_ new: DisplayImage) {
        decoded = new
        if pixelSize == nil, new.isNative {
            pixelSize = new.image.pixelDimensions
        }
    }

    private func isResolved(_ box: DecodeBox) -> Bool {
        decoded?.resolves(box) == true
    }

    private func prefetch(around target: ImageItem, box: DecodeBox) {
        guard let index = model.index(of: target.id) else { return }
        // In fullscreen up and down go to the direct neighbours instead.
        let jumps = model.isFullscreen ? [] : model.verticalGridNeighbors(of: index)
        model.displayPrefetcher.update(items: model.visibleItems, index: index, jumps: jumps, box: box)
    }

    /// The decode ran out of pixels for the current zoom — fetch the
    /// native-size decode lazily.
    private func requestNativeIfNeeded() {
        // While the previous photo is still up, zooming it must not decode `item`.
        guard loadedItem == item, let decoded, !decoded.isNative,
              case .zoom(let z) = zoomMode, let px = pixelSize else { return }
        if z * max(px.width, px.height) > decoded.image.pixelLongestSide * 1.05 {
            nativeRequest = item
        }
    }
}

// MARK: - AppKit zoom & pan

/// NSScrollView-backed image view: native pinch zoom anchored at the cursor,
/// two-finger scroll and drag-to-pan when zoomed, double-click to toggle
/// fit ↔ 100 %. The document is sized so magnification 1.0 means one image
/// pixel per screen pixel, matching `ZoomMode.zoom`'s semantics.
struct ZoomableImageView: NSViewRepresentable {
    let image: NSImage
    let animatedURL: URL?
    /// Document size in points (native pixels / screen scale).
    let pointSize: CGSize
    let backgroundColor: NSColor
    @Binding var zoom: ZoomMode

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = Self.makeScrollView()
        context.coordinator.attach(to: scroll)
        return scroll
    }

    static func makeScrollView() -> NSScrollView {
        let scroll = NSScrollView()
        // The coordinator adds the scrollers while zoomed.
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.autohidesScrollers = true
        scroll.horizontalScrollElasticity = .none
        scroll.verticalScrollElasticity = .none
        scroll.allowsMagnification = true
        scroll.minMagnification = 0.005
        scroll.maxMagnification = 20
        scroll.drawsBackground = true
        scroll.contentView = CenteringClipView()
        scroll.postsFrameChangedNotifications = true
        scroll.contentView.postsBoundsChangedNotifications = true

        let imageView = PannableImageView()
        imageView.imageScaling = .scaleAxesIndependently
        imageView.animates = false
        scroll.documentView = imageView
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(scroll: scroll, view: self)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.stopAnimation()
    }

    final class Coordinator: NSObject {
        private var view: ZoomableImageView?
        private weak var scroll: NSScrollView?
        private var contentKey: AnyHashable?
        private var isFit = true {
            didSet { if isFit != oldValue { updateScrollers() } }
        }
        /// Viewport size at the moment fit was last applied. A different size
        /// in `scrollContentChanged` means layout resized the viewport (e.g.
        /// the initial zero → real size pass), not a user zoom.
        private var fitContentSize: CGSize = .zero
        /// Non-zero while the coordinator itself changes the scroll view, so
        /// the resulting notifications aren't echoed back into the binding.
        private var programmaticDepth = 0
        /// Where the user is looking while zoomed. Kept apart from the scroll
        /// position: a smaller photo may not be able to show that place, but
        /// the one after it should.
        private var position: PanPosition?
        /// The visible center after the last `restorePosition`. Layout can
        /// report it again later, which isn't the user scrolling.
        private var restoredCenter: NSPoint?
        private var animation: AnimationPlayer?

        func attach(to scroll: NSScrollView) {
            self.scroll = scroll
            (scroll.documentView as? PannableImageView)?.onDoubleClick = { [weak self] point in
                self?.toggleZoom(at: point)
            }
            let center = NotificationCenter.default
            center.addObserver(
                self, selector: #selector(scrollContentChanged),
                name: NSView.boundsDidChangeNotification, object: scroll.contentView
            )
            center.addObserver(
                self, selector: #selector(containerResized),
                name: NSView.frameDidChangeNotification, object: scroll
            )
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        func update(scroll: NSScrollView, view: ZoomableImageView) {
            self.view = view
            self.scroll = scroll
            guard let imageView = scroll.documentView as? PannableImageView else { return }
            programmaticDepth += 1
            defer { programmaticDepth -= 1 }

            scroll.backgroundColor = view.backgroundColor

            // Swapping preview → full decode keeps the zoom; only a genuinely
            // different content (new item, animation) resets anything.
            let key: AnyHashable = view.animatedURL.map(AnyHashable.init)
                ?? AnyHashable(ObjectIdentifier(view.image))
            if contentKey != key {
                contentKey = key
                stopAnimation()
                imageView.image = view.image
                if let url = view.animatedURL { startAnimation(url, in: imageView) }
            }
            if imageView.frame.size != view.pointSize {
                imageView.frame = NSRect(origin: .zero, size: view.pointSize)
                if isFit { applyFit() } else { restorePosition() }
            }

            switch view.zoom {
            case .fit:
                if !isFit { applyFit() }
            case .zoom(let z):
                isFit = false
                if abs(scroll.magnification - z) > 0.005 {
                    scroll.setMagnification(z, centeredAt: visibleCenter)
                    recordPosition()
                }
            }
        }

        /// Plays GIF, APNG and animated WebP/HEICS frame by frame. ImageIO
        /// decodes the frames itself, so even a huge animation never loads on
        /// the main thread in one go.
        private func startAnimation(_ url: URL, in imageView: NSImageView) {
            let player = AnimationPlayer(imageView: imageView)
            animation = player
            CGAnimateImageAtURLWithBlock(url as CFURL, nil) { _, frame, stop in
                if !player.show(frame) { stop.pointee = true }
            }
        }

        func stopAnimation() {
            animation?.stop()
            animation = nil
        }

        /// Scrollers exist only while zoomed. Always-visible ones take space
        /// from the viewport, so if they came up while a new photo is laid out
        /// (still at the old magnification), it would be fitted to the smaller
        /// area and shift once they went away.
        private func updateScrollers() {
            guard let scroll else { return }
            programmaticDepth += 1
            defer { programmaticDepth -= 1 }
            scroll.hasHorizontalScroller = !isFit
            scroll.hasVerticalScroller = !isFit
            scroll.tile()
        }

        private func applyFit() {
            // First, so the viewport is measured without scrollers.
            isFit = true
            guard let scroll, let doc = scroll.documentView,
                  doc.frame.width > 0, doc.frame.height > 0,
                  scroll.contentSize.width > 0, scroll.contentSize.height > 0 else { return }
            programmaticDepth += 1
            defer { programmaticDepth -= 1 }
            scroll.magnify(toFit: doc.frame)
            fitContentSize = scroll.contentSize
        }

        private func toggleZoom(at point: NSPoint) {
            guard let scroll else { return }
            if isFit {
                isFit = false
                programmaticDepth += 1
                scroll.setMagnification(1.0, centeredAt: point)
                programmaticDepth -= 1
                recordPosition()
                view?.zoom = .zoom(1.0)
            } else {
                view?.zoom = .fit
                applyFit()
            }
        }

        /// Fires on every scroll/pan/magnification change; forwards genuine
        /// zoom changes (live pinch included) into the SwiftUI binding.
        @objc private func scrollContentChanged(_ note: Notification) {
            guard programmaticDepth == 0, let scroll, let view else { return }
            let mag = scroll.magnification
            if isFit {
                if scroll.contentSize != fitContentSize {
                    applyFit()
                    return
                }
                guard let fitMag = fitMagnification, abs(mag - fitMag) > 0.005 else { return }
                isFit = false
            }
            if !isRestoredCenter { recordPosition() }
            if case .zoom(let z) = view.zoom, abs(z - mag) < 0.001 { return }
            view.zoom = .zoom(mag)
        }

        @objc private func containerResized(_ note: Notification) {
            if isFit { applyFit() }
        }

        private var fitMagnification: CGFloat? {
            guard let scroll, let doc = scroll.documentView,
                  doc.frame.width > 0, doc.frame.height > 0,
                  scroll.contentSize.width > 0, scroll.contentSize.height > 0 else { return nil }
            return min(
                scroll.contentSize.width / doc.frame.width,
                scroll.contentSize.height / doc.frame.height
            )
        }

        private func recordPosition() {
            guard let doc = scroll?.documentView else { return }
            position = PanPosition(center: visibleCenter, in: doc.frame.size)
            restoredCenter = nil
        }

        /// Scrolls to `position`, or as close as the photo allows.
        private func restorePosition() {
            guard let scroll, let doc = scroll.documentView, let position else { return }
            let clip = scroll.contentView
            let center = position.center(in: doc.frame.size)
            var bounds = clip.bounds
            bounds.origin = NSPoint(x: center.x - bounds.width / 2, y: center.y - bounds.height / 2)
            clip.setBoundsOrigin(clip.constrainBoundsRect(bounds).origin)
            scroll.reflectScrolledClipView(clip)
            restoredCenter = visibleCenter
        }

        private var isRestoredCenter: Bool {
            guard let restoredCenter else { return false }
            let center = visibleCenter
            return abs(center.x - restoredCenter.x) < 0.5 && abs(center.y - restoredCenter.y) < 0.5
        }

        private var visibleCenter: NSPoint {
            guard let scroll else { return .zero }
            let bounds = scroll.contentView.bounds
            return NSPoint(x: bounds.midX, y: bounds.midY)
        }
    }
}

/// Receives animation frames from ImageIO and tells it to stop once the view
/// shows something else.
nonisolated private final class AnimationPlayer: @unchecked Sendable {
    private weak var imageView: NSImageView?
    private var stopped = false
    private let lock = NSLock()

    init(imageView: NSImageView) {
        self.imageView = imageView
    }

    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    /// Returns false when playback should end.
    func show(_ frame: CGImage) -> Bool {
        guard !isStopped else { return false }
        let image = NSImage(cgImage: frame, size: .zero)
        let apply: @Sendable () -> Void = { [weak self] in
            MainActor.assumeIsolated {
                // Checked again: the view may have moved on to another photo
                // while this frame was queued.
                guard let self, !self.isStopped, let view = self.imageView else { return }
                view.image = image
            }
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
        return true
    }
}

/// Keeps a document smaller than the viewport centered instead of pinned to
/// the bottom-left corner.
private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let doc = documentView else { return rect }
        if doc.frame.width < rect.width {
            rect.origin.x = (doc.frame.width - rect.width) / 2
        }
        if doc.frame.height < rect.height {
            rect.origin.y = (doc.frame.height - rect.height) / 2
        }
        return rect
    }
}

/// Grab-and-drag panning plus double-click zoom toggling on the document view.
private final class PannableImageView: NSImageView {
    var onDoubleClick: ((NSPoint) -> Void)?
    private var lastWindowPoint: NSPoint?

    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { false }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?(convert(event.locationInWindow, from: nil))
        } else {
            lastWindowPoint = event.locationInWindow
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let last = lastWindowPoint,
              let clip = superview as? NSClipView,
              let scroll = enclosingScrollView else { return }
        let current = event.locationInWindow
        lastWindowPoint = current
        let magnification = max(scroll.magnification, 0.001)
        var origin = clip.bounds.origin
        origin.x -= (current.x - last.x) / magnification
        origin.y -= (current.y - last.y) / magnification
        clip.setBoundsOrigin(
            clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin
        )
        scroll.reflectScrolledClipView(clip)
    }

    override func mouseUp(with event: NSEvent) {
        lastWindowPoint = nil
    }
}
