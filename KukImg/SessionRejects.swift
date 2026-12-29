import AppKit

/// The images the user rejected since Kuk was opened, for the option to move
/// them to the Trash on quit. Only user actions change it, never tags found by
/// a scan. It says what may be trashed; whether an image still is a reject is
/// checked against the disk and the asset store right before that.
nonisolated struct SessionRejects: Equatable, Sendable {
    static let trashOnQuitKey = "trashRejectsOnQuit"

    private(set) var files: Set<URL> = []
    private(set) var assets: Set<String> = []

    var isEmpty: Bool { files.isEmpty && assets.isEmpty }

    /// Records a flag the user set. `previous` are the flags before that:
    /// rejecting what already was a reject from an earlier session changes
    /// nothing, so it doesn't count.
    mutating func record(_ flag: ImageFlag?, for targets: [ImageItem], previous: [URL: ImageFlag]) {
        for target in targets {
            if flag != .reject {
                if let id = target.assetIdentifier { assets.remove(id) } else { files.remove(target.url) }
            } else if previous[target.url] != .reject {
                if let id = target.assetIdentifier { assets.insert(id) } else { files.insert(target.url) }
            }
        }
    }

    /// Follows renamed files. All at once, as a batch may reuse its own names.
    mutating func rename(_ moves: [(from: URL, to: URL)]) {
        let before = files
        for move in moves { files.remove(move.from) }
        for move in moves {
            // Whatever had the new name before is gone.
            if before.contains(move.from) { files.insert(move.to) } else { files.remove(move.to) }
        }
    }

    /// Forgets files that leave for the Trash. Returns the ones that were
    /// session rejects, for `restore` in case they come back.
    mutating func remove(files urls: [URL]) -> Set<URL> {
        let removed = files.intersection(urls)
        files.subtract(removed)
        return removed
    }

    mutating func restore(files urls: Set<URL>) { files.formUnion(urls) }

    mutating func remove(assets ids: [String]) { assets.subtract(ids) }

    /// Moves the files that are still rejected to the Trash. The rest, and
    /// what can't be trashed, stays where it is.
    @concurrent
    func trashFiles(using actions: RejectTrashActions) async {
        // Each tag is read right before its file goes.
        for url in files where actions.fileFlag(url) == .reject { actions.trashFile(url) }
    }

    /// Asks to delete the photos that are still rejected. If the user declines
    /// or the library refuses, they stay rejected.
    @concurrent
    func deleteAssets(using actions: RejectTrashActions) async {
        guard !assets.isEmpty else { return }
        let flags = actions.assetFlags()
        let rejected = assets.filter { flags[$0] == .reject }
        if !rejected.isEmpty { await actions.deleteAssets(rejected.sorted()) }
    }
}

/// What `SessionRejects` reads and does outside of itself; replaced in tests,
/// which must not trash anything.
nonisolated struct RejectTrashActions: Sendable {
    var fileFlag: @Sendable (URL) -> ImageFlag? = { FinderTags.read($0) }
    var trashFile: @Sendable (URL) -> Void = { _ = FileOperations.trash([$0]) }
    var assetFlags: @Sendable () -> [String: ImageFlag] = { AssetFlagStore.current().flags }
    var deleteAssets: @Sendable ([String]) async -> Void = { ids in
        if case .deleted(let deleted) = await PhotosEditing.delete(ids) {
            await AssetFlagStore.set(nil, for: deleted)
        }
    }
}

/// Holds a quit back until some work is done, and makes sure that AppKit gets
/// exactly one answer. (A second quit request meanwhile doesn't get here:
/// AppKit then terminates right away.)
final class QuitGate {
    private var isPending = false
    private var hasStarted = false

    /// `work` nil means there is nothing to do.
    func shouldTerminate(
        startTimeout: TimeInterval = 1.5,
        work: (@MainActor () async -> Void)?,
        reply: @escaping @MainActor () -> Void
    ) -> NSApplication.TerminateReply {
        if isPending { return .terminateLater }
        guard let work else { return .terminateNow }
        isPending = true
        hasStarted = false
        Task {
            // Too late if the timer below has answered already.
            guard isPending else { return }
            hasStarted = true
            await work()
            answer(reply)
        }
        // While AppKit waits for the answer it runs a nested run loop. That one
        // serves the main actor, unless the quit itself was requested from the
        // main queue: then the task can't start before the answer. A timer
        // fires even so, and lets the app quit without the work. It waits for
        // the second round, in case the main thread was just busy: the task
        // then starts between the two.
        var rounds = 0
        let timer = Timer(timeInterval: startTimeout, repeats: true) { [weak self] timer in
            let isDone = MainActor.assumeIsolated {
                guard let self, !self.hasStarted else { return true }
                rounds += 1
                guard rounds > 1 else { return false }
                self.answer(reply)
                return true
            }
            if isDone { timer.invalidate() }
        }
        RunLoop.main.add(timer, forMode: .common)
        return .terminateLater
    }

    private func answer(_ reply: @MainActor () -> Void) {
        guard isPending else { return }
        isPending = false
        reply()
    }
}
