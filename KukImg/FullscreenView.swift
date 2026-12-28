import SwiftUI
import AppKit

struct FullscreenView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.displayScale) private var scale
    /// Nil while the next folder loads (folder navigation keeps fullscreen up).
    let item: ImageItem?

    @State private var zoomMode: ZoomMode = .fit
    @State private var pixelSize: CGSize?
    @State private var containerSize: CGSize = .zero
    @State private var chromeVisible = true
    /// True while the pointer rests on a chrome bar — blocks auto-hide.
    @State private var overChrome = false
    @State private var hideChromeTask: Task<Void, Never>?
    @State private var isPlaying = false
    @State private var slideshowTask: Task<Void, Never>?
    /// Local monitor for trackpad swipes and mouse back/forward buttons.
    @State private var eventMonitor: Any?
    /// Last filmstrip scroll; rapid steps (a held arrow key) skip the animation.
    @State private var lastFilmstripScroll = Date.distantPast
    @FocusState private var focused: Bool
    @AppStorage("slideshowInterval") private var interval: Double = 4.0
    @AppStorage("slideshowLoop") private var loops = false
    @AppStorage("slideshowShuffle") private var shuffle = false

    private static let intervals: [Double] = [2, 4, 8, 15]

    private var math: ZoomMath {
        ZoomMath(containerSize: containerSize, pixelSize: pixelSize, displayScale: scale)
    }

    var body: some View {
        ZStack {
            Color.black
            if let item {
                PhotoCanvas(
                    item: item,
                    zoomMode: $zoomMode,
                    pixelSize: $pixelSize,
                    backgroundColor: .black
                )
                .onGeometryChange(for: CGSize.self) { $0.size } action: { containerSize = $0 }
            } else {
                ProgressView().tint(.white)
            }
            chrome
        }
        // The photo stays below the window toolbar; this covers the split view
        // that would otherwise show through behind it.
        .background { Color(nsColor: .windowBackgroundColor).ignoresSafeArea() }
        .zoomToolbar(mode: $zoomMode, math: math)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onContinuousHover { phase in
            guard case .active = phase else { return }
            showChrome()
        }
        .onAppear {
            focused = true
            showChrome()
            installEventMonitor()
        }
        .onDisappear {
            stopSlideshow()
            hideChromeTask?.cancel()
            removeEventMonitor()
        }
        // Key handlers can run with an outdated copy of this view, so they read
        // the photo from the model: `item` may still be an earlier one.
        // ⌘/⌥ arrows belong to the Go menu (folder navigation).
        .onKeyPress(keys: [.leftArrow, .upArrow, .pageUp], phases: [.down, .repeat]) { press in
            guard !press.modifiers.hasMenuModifier else { return .ignored }
            return step(press, by: -1)
        }
        .onKeyPress(keys: [.rightArrow, .downArrow, .pageDown], phases: [.down, .repeat]) { press in
            guard !press.modifiers.hasMenuModifier else { return .ignored }
            return step(press, by: 1)
        }
        .onKeyPress(.home)       { navigate { model.selectFirst() } }
        .onKeyPress(.end)        { navigate { model.selectLast() } }
        .onKeyPress(.return)     { model.isFullscreen = false; return .handled }
        .onKeyPress(.space)      { toggleSlideshow(); return .handled }
        .onKeyPress("p")         { flag(.pick) }
        .onKeyPress("x")         { flag(.reject) }
        .onKeyPress("u")         { flag(nil) }
        // Only the image on screen — never a wider selection made in the grid.
        .onKeyPress(.delete) {
            if let current = model.currentItem { model.delete([current]) }
            return .handled
        }
        .onChange(of: model.zoomRequest) { _, request in
            guard let request else { return }
            zoomMode = math.apply(request.command, to: zoomMode)
        }
    }

    // MARK: - Chrome

    /// Everything here auto-hides except the flag badge, which always shows.
    private var chrome: some View {
        VStack {
            HStack {
                Spacer()
                chromeButton(systemName: "square.and.arrow.up") {
                    if let item { Sharing.share([item]) }
                }
                slideshowSettingsMenu
                chromeButton(systemName: isPlaying ? "pause.fill" : "play.fill") {
                    toggleSlideshow()
                }
                chromeButton(systemName: "xmark") {
                    model.isFullscreen = false
                }
            }
            .padding()
            .onHover { overChrome = $0 }
            .opacity(chromeVisible ? 1 : 0)

            Spacer()

            VStack(spacing: 10) {
                if model.visibleItems.count > 1 {
                    filmstrip
                        .opacity(chromeVisible ? 1 : 0)
                }
                HStack {
                    // First in the row, so it stays put in the corner while
                    // the labels next to it come and go.
                    if let item, let flag = model.flag(for: item) {
                        flagBadge(flag)
                    }
                    HStack {
                        if let item {
                            chromeLabel { Text(item.name) }
                        }
                        if isPlaying {
                            chromeLabel { Label("Slideshow", systemImage: "play.fill") }
                        }
                        if case .zoom = zoomMode {
                            chromeLabel { Text(math.label(for: zoomMode)) }
                        }
                        Spacer()
                        if let idx = model.currentIndex {
                            chromeLabel { Text("\(idx + 1) / \(model.visibleItems.count)") }
                        }
                    }
                    .opacity(chromeVisible ? 1 : 0)
                }
            }
            .padding()
            .onHover { overChrome = $0 }
        }
        .allowsHitTesting(chromeVisible)
        .animation(.easeInOut(duration: 0.2), value: chromeVisible)
        .animation(.easeInOut(duration: 0.2), value: isPlaying)
    }

    /// Chrome shows on any mouse movement and hides again after two idle
    /// seconds (unless the pointer rests on a control), Preview-style.
    private func showChrome() {
        if !chromeVisible { chromeVisible = true }
        hideChromeTask?.cancel()
        hideChromeTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, !overChrome else { return }
            chromeVisible = false
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }

    private var filmstrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    ForEach(model.visibleItems) { thumb in
                        FilmstripThumb(item: thumb, isCurrent: thumb.id == model.selection)
                            .id(thumb.id)
                            .onTapGesture {
                                navigate { model.select(thumb.id) }
                            }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .frame(height: 68)
            .glassEffect(.regular, in: .rect(cornerRadius: 14))
            .onChange(of: model.selection) { _, id in
                guard let id else { return }
                // Animations queued by a held arrow key pile up and stutter.
                let now = Date()
                let animate = now.timeIntervalSince(lastFilmstripScroll) > 0.25
                lastFilmstripScroll = now
                if animate {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                } else {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
            .onAppear {
                if let id = model.selection { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private var slideshowSettingsMenu: some View {
        Menu {
            Picker("Interval", selection: $interval) {
                ForEach(Self.intervals, id: \.self) { value in
                    Text("\(Int(value)) s").tag(value)
                }
            }
            .pickerStyle(.inline)
            Divider()
            Toggle("Loop", isOn: $loops)
            Toggle("Shuffle", isOn: $shuffle)
        } label: {
            Image(systemName: "timer")
                .font(.title3)
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .glassEffect(.regular.interactive(), in: .circle)
        .help("Slideshow settings")
    }

    private func chromeButton(systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.title3)
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
    }

    /// On a dark capsule rather than glass, which turns mid-grey over dark
    /// photos and leaves the colours hard to read.
    private func flagBadge(_ flag: ImageFlag) -> some View {
        Label {
            Text(flag == .pick ? "Picked" : "Rejected")
                .foregroundStyle(.white)
        } icon: {
            Image(systemName: flag == .pick ? "checkmark.circle.fill" : "xmark.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(Color.white, flag == .pick ? Color.green : Color.red)
        }
        .fontWeight(.medium)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.black.opacity(0.7), in: .capsule)
        .overlay(Capsule().strokeBorder(.white.opacity(0.25)))
    }

    private func chromeLabel<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .glassEffect(.regular, in: .capsule)
    }

    // MARK: - Navigation

    private func flag(_ flag: ImageFlag?) -> KeyPress.Result {
        if let current = model.currentItem { model.setFlag(flag, for: [current]) }
        return .handled
    }

    /// A held key waits for each photo; repeats that come too early do nothing.
    private func step(_ press: KeyPress, by offset: Int) -> KeyPress.Result {
        guard model.keyStepper.shouldStep(for: press, from: model.currentItem) else { return .handled }
        return navigate { model.move(by: offset) }
    }

    /// Manual navigation during a slideshow restarts its timer, so the next
    /// automatic advance comes a full interval after the interaction.
    @discardableResult
    private func navigate(_ move: () -> Void) -> KeyPress.Result {
        move()
        if isPlaying { startSlideshow() }
        return .handled
    }

    /// Trackpad two-finger swipes and mouse back/forward buttons page through
    /// the photos — SwiftUI exposes neither, so a local monitor fills in.
    private func installEventMonitor() {
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.swipe, .otherMouseUp]) { event in
            switch event.type {
            case .swipe where event.deltaX > 0:
                navigate { model.move(by: -1) }
                return nil
            case .swipe where event.deltaX < 0:
                navigate { model.move(by: 1) }
                return nil
            case .otherMouseUp where event.buttonNumber == 3:
                navigate { model.move(by: -1) }
                return nil
            case .otherMouseUp where event.buttonNumber == 4:
                navigate { model.move(by: 1) }
                return nil
            default:
                return event
            }
        }
    }

    private func removeEventMonitor() {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
    }

    // MARK: - Slideshow

    private func toggleSlideshow() {
        if isPlaying { stopSlideshow() } else { startSlideshow() }
    }

    private func startSlideshow() {
        isPlaying = true
        NSCursor.setHiddenUntilMouseMoves(true)
        slideshowTask?.cancel()
        slideshowTask = Task { @MainActor [weak model = model] in
            // Shuffle plays every image exactly once per pass in random order.
            var shuffleQueue: [ImageItem.ID] = []
            var playedFullPass = false
            while !Task.isCancelled {
                // Read settings each round so changes apply mid-slideshow.
                let defaults = UserDefaults.standard
                let stored = defaults.double(forKey: "slideshowInterval")
                try? await Task.sleep(for: .seconds(stored > 0 ? stored : 4.0))
                if Task.isCancelled { break }
                guard let model else { break }
                let looping = defaults.bool(forKey: "slideshowLoop")

                if defaults.bool(forKey: "slideshowShuffle") {
                    if shuffleQueue.isEmpty {
                        if playedFullPass, !looping { break }
                        shuffleQueue = model.visibleItems.map(\.id).shuffled()
                            .filter { $0 != model.selection }
                        playedFullPass = true
                        guard !shuffleQueue.isEmpty else { break }
                    }
                    let next = shuffleQueue.removeFirst()
                    guard model.visibleItems.contains(where: { $0.id == next }) else { continue }
                    NSCursor.setHiddenUntilMouseMoves(true)
                    model.selection = next
                } else {
                    let atEnd = (model.currentIndex ?? 0) >= model.visibleItems.count - 1
                    if atEnd {
                        guard looping, model.visibleItems.count > 1 else { break }
                        NSCursor.setHiddenUntilMouseMoves(true)
                        model.selectFirst()
                    } else {
                        NSCursor.setHiddenUntilMouseMoves(true)
                        model.move(by: 1)
                    }
                }
            }
            // Cancelled means stopped, or replaced by a new timer that plays on.
            if !Task.isCancelled { self.isPlaying = false }
        }
    }

    private func stopSlideshow() {
        isPlaying = false
        slideshowTask?.cancel()
        slideshowTask = nil
    }
}

/// One thumbnail in the fullscreen filmstrip.
private struct FilmstripThumb: View {
    let item: ImageItem
    let isCurrent: Bool
    @Environment(\.displayScale) private var scale
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4)
                .fill(.white.opacity(0.08))
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }
        }
        .frame(width: 52, height: 52)
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(isCurrent ? Color.white : .clear, lineWidth: 2)
        )
        .help(item.name)
        .task(id: "\(item.id.path)|\(item.modifiedAt.timeIntervalSince1970)") {
            image = await ImageLoading.thumbnail(for: item, pointSize: 128, scale: scale)
        }
    }
}
