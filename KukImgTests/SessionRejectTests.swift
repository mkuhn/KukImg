import AppKit
import Testing
@testable import Kuk

/// Notes what would have been trashed, so that no test touches the Trash.
private nonisolated final class TrashLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []

    var all: [String] { lock.withLock { entries } }
    func add(_ new: [String]) { lock.withLock { entries += new } }

    func actions(assetFlags: [String: ImageFlag] = [:]) -> RejectTrashActions {
        RejectTrashActions(
            trashFile: { self.add([$0.lastPathComponent]) },
            assetFlags: { assetFlags },
            deleteAssets: { self.add($0) }
        )
    }
}

@MainActor
struct SessionRejectTests {
    private func file(_ url: URL) -> ImageItem { ImageItem(url: url, modifiedAt: .distantPast, fileSize: 1) }

    private func asset(_ id: String) -> ImageItem {
        ImageItem(url: URL(fileURLWithPath: "/tmp/kuk/\(id)"), modifiedAt: .distantPast, fileSize: 0, origin: .asset(id))
    }

    /// Names of the files that quitting would trash.
    private func trashed(by model: AppModel) async -> [String] {
        let log = TrashLog()
        await model.trashSessionRejects(using: log.actions())
        return log.all.sorted()
    }

    @Test func onlyRejectsOfThisSessionCount() async throws {
        let tree = try TempTree()
        FinderTags.write(.reject, to: try tree.file("earlier.jpg"))
        try tree.file("now.jpg")
        let model = AppModel()
        model.display(folder: tree.root)
        for _ in 0..<500 where model.isLoading { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.sessionRejects.isEmpty)
        let items = model.items.filter { $0.name == "now.jpg" }
        try #require(items.count == 1)
        model.setFlag(.reject, for: items)
        #expect(await trashed(by: model) == ["now.jpg"])
    }

    @Test func rejectingAnEarlierRejectAgainDoesNotAdoptIt() {
        let a = file(URL(fileURLWithPath: "/tmp/kuk/a.jpg")), b = file(URL(fileURLWithPath: "/tmp/kuk/b.jpg"))
        var rejects = SessionRejects()
        rejects.record(.reject, for: [a, b], previous: [a.url: .reject])
        #expect(rejects.files == [b.url])
        // Cleared and rejected anew, it is one of this session.
        rejects.record(nil, for: [a], previous: [a.url: .reject])
        rejects.record(.reject, for: [a], previous: [:])
        #expect(rejects.files == [a.url, b.url])
    }

    @Test func clearedAndPickedImagesStay() async throws {
        let tree = try TempTree()
        let items = try ["cleared.jpg", "picked.jpg", "toggled.jpg", "rejected.jpg"].map { file(try tree.file($0)) }
        let model = AppModel()
        model.setFlag(.reject, for: items)
        model.setFlag(nil, for: [items[0]])
        model.setFlag(.pick, for: [items[1]])
        model.setFlag(.reject, for: [items[2]])
        #expect(await trashed(by: model) == ["rejected.jpg"])
    }

    @Test func pendingTagWritesAreAwaited() async throws {
        let tree = try TempTree()
        let items = try (0..<100).map { file(try tree.file("\($0).jpg")) }
        let model = AppModel()
        model.setFlag(.reject, for: items)
        model.setFlag(nil, for: Array(items.prefix(98)))
        model.setFlag(.reject, for: [items[0]])
        #expect(await trashed(by: model) == ["0.jpg", "98.jpg", "99.jpg"])
    }

    @Test func renamedFilesAreFollowed() async throws {
        let tree = try TempTree()
        let items = try ["a.jpg", "n1.jpg", "n2.jpg"].map { file(try tree.file($0)) }
        let model = AppModel()
        model.setFlag(.reject, for: [items[0], items[1]])
        // a → n1, n1 → n2, n2 → n3
        #expect(model.renameBatch(items, pattern: "n#", start: 1) == 0)
        #expect(await trashed(by: model) == ["n1.jpg", "n2.jpg"])

        let first = file(tree.root.appendingPathComponent("n1.jpg"))
        #expect(model.rename(first, to: "single") == nil)
        #expect(await trashed(by: model) == ["n2.jpg", "single.jpg"])
    }

    @Test func theDiskHasTheLastWord() async throws {
        let tree = try TempTree()
        let items = try ["untagged.jpg", "replaced.jpg", "gone.jpg", "kept.jpg"].map { file(try tree.file($0)) }
        let model = AppModel()
        model.setFlag(.reject, for: items)
        FinderTags.write(nil, to: items[0].url)
        for item in items[1...2] { try FileManager.default.removeItem(at: item.url) }
        try tree.file("replaced.jpg")
        #expect(await trashed(by: model) == ["kept.jpg"])
    }

    @Test func undoneTrashingBringsTheRejectBack() {
        let a = file(URL(fileURLWithPath: "/tmp/kuk/a.jpg")), b = file(URL(fileURLWithPath: "/tmp/kuk/b.jpg"))
        var rejects = SessionRejects()
        rejects.record(.reject, for: [a], previous: [:])
        let removed = rejects.remove(files: [a.url, b.url])
        #expect(removed == [a.url])
        #expect(rejects.isEmpty)
        rejects.restore(files: removed)
        #expect(rejects.files == [a.url])
    }

    @Test func photosItemsAreCheckedAgainstTheStore() async {
        var rejects = SessionRejects()
        rejects.record(.reject, for: ["a", "b", "c", "d"].map(asset), previous: [:])
        rejects.record(nil, for: [asset("d")], previous: [:])
        let log = TrashLog()
        // b was hearted elsewhere, c has lost its flag, e is an earlier reject.
        await rejects.deleteAssets(using: log.actions(assetFlags: ["a": .reject, "b": .pick, "d": .reject, "e": .reject]))
        #expect(log.all == ["a"])

        // Nothing left to delete: Photos must not be asked at all.
        let idle = TrashLog()
        await rejects.deleteAssets(using: idle.actions())
        #expect(idle.all.isEmpty)
    }

    @Test func nothingHappensWhenTheOptionIsOff() throws {
        let tree = try TempTree()
        let model = AppModel()
        #expect(!model.hasRejectsToTrashOnQuit(enabled: true))
        model.setFlag(.reject, for: [file(try tree.file("a.jpg"))])
        #expect(!model.hasRejectsToTrashOnQuit(enabled: false))
        #expect(model.hasRejectsToTrashOnQuit(enabled: true))
    }
}

// Serialized, because one of them blocks the main queue.
@MainActor
@Suite(.serialized)
struct QuitGateTests {
    @Test func quitsAtOnceWithoutWork() {
        var replies = 0
        #expect(QuitGate().shouldTerminate(work: nil) { replies += 1 } == .terminateNow)
        #expect(replies == 0)
    }

    @Test func answersOnceAfterTheWork() async throws {
        let gate = QuitGate()
        var works = 0, replies = 0
        for _ in 0..<2 {
            let answer = gate.shouldTerminate(startTimeout: 0.05, work: {
                works += 1
                // Outlasts the start timeout, which must not cut it short.
                try? await Task.sleep(for: .milliseconds(200))
                #expect(replies == 0)
            }, reply: { replies += 1 })
            #expect(answer == .terminateLater)
        }
        for _ in 0..<500 where replies == 0 { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(works == 1)
        #expect(replies == 1)
    }

    /// A quit requested from the main queue blocks it, as this test does.
    @Test func quitsWithoutTheWorkWhenItCannotStart() async throws {
        var works = 0, replies = 0
        _ = QuitGate().shouldTerminate(startTimeout: 0.05, work: { works += 1 }, reply: { replies += 1 })
        spinRunLoop(until: { replies > 0 })
        #expect(replies == 1)
        try await Task.sleep(for: .milliseconds(50))
        #expect(works == 0)
        #expect(replies == 1)
    }

    private func spinRunLoop(until done: () -> Bool) {
        let deadline = Date(timeIntervalSinceNow: 5)
        while !done(), Date() < deadline { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05)) }
    }
}
