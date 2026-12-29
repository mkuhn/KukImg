import AppKit

/// Which photos to decode ahead of time, best first.
nonisolated enum PrefetchPlan {
    /// The direct neighbours, then outwards in both directions. Each side
    /// advances at the same pace while photos follow each other quickly; a gap
    /// in time counts like extra photos in between, so the rest of the current
    /// sequence comes before the next batch.
    static func order(around index: Int, count: Int, reach: Int, date: (Int) -> Date) -> [Int] {
        guard (0..<count).contains(index), reach > 0 else { return [] }
        let last = min(count - 1, index + reach), first = max(0, index - reach)
        var order: [Int] = []
        if index + 1 <= last { order.append(index + 1) }
        if index - 1 >= first { order.append(index - 1) }

        func step(_ a: Int, _ b: Int) -> Double {
            // 2 s adds 0.5 photos, a minute 5.6, an hour 17, a day 26.
            1 + 2 * log2(1 + abs(date(a).timeIntervalSince(date(b))) / 10)
        }
        var ahead = index + 2, behind = index - 2
        var aheadCost = ahead <= last ? step(index, index + 1) + step(index + 1, ahead) : .infinity
        var behindCost = behind >= first ? step(index, index - 1) + step(index - 1, behind) : .infinity
        while aheadCost < .infinity || behindCost < .infinity {
            if aheadCost <= behindCost {
                order.append(ahead)
                ahead += 1
                aheadCost = ahead <= last ? aheadCost + step(ahead - 1, ahead) : .infinity
            } else {
                order.append(behind)
                behind -= 1
                behindCost = behind >= first ? behindCost + step(behind + 1, behind) : .infinity
            }
        }
        return order
    }
}

/// The system's memory pressure, kept current by the kernel's notifications.
@MainActor
final class MemoryPressure {
    enum Level: Int, Comparable {
        case normal, warning, critical
        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    private(set) var level: Level
    private let source = DispatchSource.makeMemoryPressureSource(
        eventMask: [.normal, .warning, .critical], queue: .main
    )

    init(onChange: @escaping @MainActor (Level) -> Void) {
        // The source only reports changes, so ask for the current level once.
        var raw: Int32 = 1
        var size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &raw, &size, nil, 0)
        level = raw >= 4 ? .critical : raw >= 2 ? .warning : .normal

        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let event = self.source.data
                self.level = event.contains(.critical) ? .critical : event.contains(.warning) ? .warning : .normal
                onChange(self.level)
            }
        }
        source.activate()
    }

    deinit { source.cancel() }
}

/// Decodes the photos around the one in the viewer, up to a quarter of the RAM.
///
/// The closest ones (the core) are held in regular memory; the rest is volatile
/// and only survives while nobody else needs the memory (`PurgeableBitmap`).
/// Under pressure the system discards volatile memory within milliseconds, so
/// then the core shrinks but stays, and nothing is prefetched beyond it.
///
/// In Low Data Mode only photos already on this Mac are prefetched.
@MainActor
final class DisplayPrefetcher {
    struct Limits {
        /// Everything prefetched, core included.
        var window = Int(ProcessInfo.processInfo.physicalMemory / 4)
        var core = Int(ProcessInfo.processInfo.physicalMemory / 8)
        /// The core under memory pressure and while the app is in the background.
        var reducedCore = 768 * 1024 * 1024
    }

    /// Photos per side considered at all.
    private static let maximumReach = 200
    /// More would gain little and slow down the photo the user is waiting for.
    private static let concurrentDecodes = min(4, max(2, ProcessInfo.processInfo.activeProcessorCount / 2))
    /// How long to stay within the core after the system took photos back.
    private static let backOff = Duration.seconds(60)

    private let cache: FullImageCache
    private let limits: Limits
    private var pressure: MemoryPressure?
    /// Overrides the system's level in tests.
    private let fixedLevel: MemoryPressure.Level?

    /// The photo in the viewer, then the ones around it, best first.
    private var plan: [ImageItem] = []
    /// How many photos after the current one are a single key press away. They
    /// are decoded first and held whatever the limits.
    private var nearCount = 0
    /// What is left of the plan to look at.
    private var queue: ArraySlice<ImageItem> = []
    private var box: DecodeBox?
    /// Bytes of the current plan already in memory.
    private var usedBytes = 0
    /// Decodes under way, including those of an outdated plan.
    private var running: Set<ImageItem> = []
    /// Bumped with every plan, so late results of an old one aren't counted.
    private var generation = 0
    private var planning: Task<Void, Never>?

    private var coreItems: Set<ImageItem> = []
    /// Holding an image keeps the system from discarding its pixels.
    private var core: [ImageItem: NSImage] = [:]

    init(cache: FullImageCache = .shared, limits: Limits = Limits(), fixedLevel: MemoryPressure.Level? = nil) {
        self.cache = cache
        self.limits = limits
        self.fixedLevel = fixedLevel
        _ = LowDataMode.shared  // starts watching, so the answer is there in time
        pressure = MemoryPressure { [weak self] _ in self?.conditionsChanged() }
        for name in [NSApplication.didResignActiveNotification, NSApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(conditionsChanged), name: name, object: nil
            )
        }
    }

    /// Replaces the plan with one around `index`. Decodes that are already
    /// running finish, everything else that was queued is dropped. `jumps` are
    /// the photos other than the direct neighbours that one key press leads to:
    /// the grid's rows above and below.
    func update(items: [ImageItem], index: Int, jumps: [Int] = [], box: DecodeBox) {
        guard items.indices.contains(index) else { return cancelAll() }
        stopQueue()
        if box != self.box { coreItems = [] }
        self.box = box
        let current = items[index]
        let reach = Self.maximumReach

        // What the next key press can show at once; the old core stays until
        // the full plan is known.
        var nearIndices = PrefetchPlan.order(around: index, count: items.count, reach: 1) { items[$0].modifiedAt }
        for jump in jumps where jump != index && items.indices.contains(jump) && !nearIndices.contains(jump) {
            nearIndices.append(jump)
        }
        let near = nearIndices.map { items[$0] }
        nearCount = near.count
        plan = [current] + near
        coreItems.formUnion(plan)
        holdCore()
        queue = near[...]
        pump()

        // Capture dates may have to be read from the files first.
        let lo = max(0, index - reach), hi = min(items.count - 1, index + reach)
        let window = Array(items[lo...hi])
        let started = generation
        planning = Task {
            let ordered = await Task.detached(priority: .userInitiated) {
                let taken = MetadataReader.dateTakenMap(for: window)
                return PrefetchPlan.order(around: index - lo, count: window.count, reach: reach) {
                    taken[window[$0].url] ?? window[$0].modifiedAt
                }.map { window[$0] }
            }.value
            guard !Task.isCancelled, started == self.generation else { return }
            let rest = ordered.filter { !near.contains($0) }
            self.plan = [current] + near + rest
            self.queue += rest
            self.chooseCore()
            self.pump()
        }
    }

    func cancelAll() {
        stopQueue()
        plan = []
        coreItems = []
        core = [:]
    }

    private func stopQueue() {
        generation += 1
        planning?.cancel()
        planning = nil
        queue = []
        usedBytes = 0
    }

    private var level: MemoryPressure.Level { fixedLevel ?? pressure?.level ?? .normal }

    private var coreLimit: Int {
        switch level {
        case .critical: 0  // `chooseCore` keeps the nearest photos anyway.
        case .warning: min(limits.reducedCore, limits.core)
        case .normal: NSApp.isActive ? limits.core : min(limits.reducedCore, limits.core)
        }
    }

    /// Past the core photos are volatile: pointless while they'd be discarded.
    private var windowLimit: Int {
        let isReclaiming = cache.lastPurge.map { $0.duration(to: .now) < Self.backOff } ?? false
        return level > .normal || isReclaiming ? min(coreLimit, limits.window) : limits.window
    }

    /// Picks the start of the plan that fits the limit, and lets go of the rest.
    private func chooseCore() {
        guard let box else { return }
        let limit = coreLimit
        var bytes = 0
        coreItems = []
        for (position, item) in plan.enumerated() {
            // Photos not decoded yet count as filling the whole box.
            bytes += cache.cachedCost(for: item, box: box) ?? box.width * box.height * 4
            if position > nearCount, bytes > limit { break }
            coreItems.insert(item)
        }
        holdCore()
    }

    private func holdCore() {
        guard let box else { return }
        core = core.filter { coreItems.contains($0.key) }
        for item in coreItems {
            if let image = cache.cached(for: item, box: box)?.image { core[item] = image }
        }
    }

    private func pump() {
        guard let box else { return }
        // Running decodes count as filling the whole box, or several at once
        // would overshoot the limit. What the next key press can show is always
        // worth it.
        while running.count < Self.concurrentDecodes,
              usedBytes + running.count * box.width * box.height * 4 < windowLimit
                || queue.first.map({ plan.prefix(nearCount + 1).contains($0) }) == true,
              let item = queue.popFirst() {
            // Photos assets have their dimensions at hand; they are never cached.
            if let cost = cache.cachedCost(for: item, box: box),
               item.isAsset || ImageLoading.cachedMetadata(for: item) != nil {
                usedBytes += cost
                continue
            }
            guard !running.contains(item) else { continue }
            running.insert(item)
            let started = generation
            Task {
                // Metadata too: the viewer needs the dimensions to lay it out.
                let decoded = await cache.image(for: item, box: box, allowsNetwork: !LowDataMode.shared.isOn)
                if coreItems.contains(item), let decoded { core[item] = decoded.image }
                _ = await ImageLoading.metadata(for: item)
                running.remove(item)
                if started == generation { usedBytes += cache.cachedCost(for: item, box: box) ?? 0 }
                pump()
            }
        }
    }

    /// Memory pressure or the app's activation changed: adapt the core, and
    /// carry on with the plan if there is room again.
    @objc private func conditionsChanged() {
        guard !plan.isEmpty else { return }
        chooseCore()
        pump()
    }
}
