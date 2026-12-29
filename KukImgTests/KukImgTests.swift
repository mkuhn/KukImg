//
//  KukImgTests.swift
//  KukImgTests
//
//  Created by Miroslav Švarc on 03.05.2026.
//

import Foundation
import CoreServices
import SwiftUI
import CoreLocation
import CoreGraphics
import ImageIO
import AppKit
import Testing
@testable import Kuk

// MARK: - Helpers

private func item(_ name: String, in dir: String = "/tmp/kuk", modified: TimeInterval = 0, size: Int64 = 0) -> ImageItem {
    ImageItem(
        url: URL(fileURLWithPath: dir).appendingPathComponent(name),
        modifiedAt: Date(timeIntervalSince1970: modified),
        fileSize: size
    )
}

/// A scratch directory tree, removed when the test ends.
final class TempTree {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("kuk-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func file(_ path: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data([0]).write(to: url)
        return url
    }

    @discardableResult
    func folder(_ path: String) throws -> URL {
        let url = root.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

// MARK: - Grid navigation

struct GridMathTests {
    @Test func movesOneRowKeepingTheColumn() {
        // 10 items, 4 columns: rows [0-3] [4-7] [8-9]
        #expect(GridMath.verticalTarget(from: 1, direction: 1, columns: 4, groupStarts: [0], total: 10) == 5)
        #expect(GridMath.verticalTarget(from: 5, direction: -1, columns: 4, groupStarts: [0], total: 10) == 1)
    }

    @Test func clampsIntoAShortLastRow() {
        #expect(GridMath.verticalTarget(from: 7, direction: 1, columns: 4, groupStarts: [0], total: 10) == 9)
    }

    @Test func edgesGoToFirstAndLast() {
        #expect(GridMath.verticalTarget(from: 2, direction: -1, columns: 4, groupStarts: [0], total: 10) == 0)
        #expect(GridMath.verticalTarget(from: 9, direction: 1, columns: 4, groupStarts: [0], total: 10) == 9)
    }

    @Test func sectionsRestartRows() {
        // Sections of 3 and 5 items, 4 columns: [0-2] | [3-6] [7]
        let starts = [0, 3]
        #expect(GridMath.verticalTarget(from: 1, direction: 1, columns: 4, groupStarts: starts, total: 8) == 4)
        #expect(GridMath.verticalTarget(from: 4, direction: -1, columns: 4, groupStarts: starts, total: 8) == 1)
        // Column 3 doesn't exist in the 3-item section above: clamp to its end.
        #expect(GridMath.verticalTarget(from: 6, direction: -1, columns: 4, groupStarts: starts, total: 8) == 2)
        #expect(GridMath.verticalTarget(from: 5, direction: 1, columns: 4, groupStarts: starts, total: 8) == 7)
    }
}

@MainActor
struct GridSelectionTests {
    @Test func verticalNeighborsAreWhereTheArrowsLead() {
        let model = model(with: (0..<10).map { "\($0).jpg" })
        model.gridColumns = 4
        #expect(model.verticalGridNeighbors(of: 5) == [9, 1])
        #expect(model.verticalGridNeighbors(of: 0) == [4])
        #expect(model.verticalGridNeighbors(of: 9) == [5])
    }

    private func model(with names: [String]) -> AppModel {
        let model = AppModel()
        model.items = names.map { item($0) }
        return model
    }

    @Test func escapeStepsBackOneLevelAtATime() {
        let model = model(with: ["a.jpg", "b.jpg", "c.jpg"])
        model.selection = model.visibleItems[0].id
        model.selectAll()
        model.isFullscreen = true

        #expect(model.handleEscape())
        #expect(!model.isFullscreen)
        #expect(model.hasMultipleSelected)

        #expect(model.handleEscape())
        #expect(!model.hasMultipleSelected)
        #expect(model.currentItem != nil)

        #expect(model.handleEscape())
        #expect(model.currentItem == nil)

        // Nothing left to close: the key goes on to the system.
        #expect(!model.handleEscape())
    }

    @Test func arrowsAfterEscapeStartAtTheFirstImage() {
        let model = model(with: ["a.jpg", "b.jpg", "c.jpg"])
        model.selection = nil
        model.moveInGrid(by: 1)
        #expect(model.currentIndex == 0)
        model.moveInGrid(by: 1)
        #expect(model.currentIndex == 1)
        model.moveInGrid(by: 5)
        #expect(model.currentIndex == 2)
    }

    @Test func shiftArrowsExtendTheSelection() {
        let model = model(with: ["a.jpg", "b.jpg", "c.jpg"])
        model.selection = model.visibleItems[0].id
        model.moveInGrid(by: 2, extend: true)
        #expect(model.selectedIDs.count == 3)
    }

    @Test func flagSummaryFollowsFlagsAndItems() {
        let model = model(with: ["a.jpg", "b.jpg"])
        #expect(!model.hasPickedInCurrent)
        model.setFlag(.pick, for: [model.visibleItems[0]])
        #expect(model.hasPickedInCurrent)
        #expect(!model.hasRejectedInCurrent)
        model.setFlag(.reject, for: [model.visibleItems[1]])
        #expect(model.hasRejectedInCurrent)
        model.items = []
        #expect(!model.hasPickedInCurrent)
    }

    @Test func focusingAFolderClosesThePhoto() {
        let model = model(with: ["a.jpg"])
        model.selection = model.visibleItems[0].id
        let folder = URL(fileURLWithPath: "/tmp/kuk/sub")
        model.focusFolder(folder)
        #expect(model.currentItem == nil)
        #expect(model.focusedFolder == folder)

        // Selecting a photo again drops the folder focus.
        model.selection = model.visibleItems[0].id
        #expect(model.focusedFolder == nil)
    }
}

// MARK: - Flag filter

@MainActor
struct FlagFilterTests {
    private static let allFlags: [ImageFlag?] = [.pick, nil, .reject]

    @Test(arguments: [
        ([], [.pick, nil, .reject]),
        ([.picked], [.pick]),
        ([.unflagged], [nil]),
        ([.rejected], [.reject]),
        ([.picked, .unflagged], [.pick, nil]),
        ([.picked, .rejected], [.pick, .reject]),
        ([.unflagged, .rejected], [nil, .reject]),
        ([.picked, .unflagged, .rejected], [.pick, nil, .reject]),
    ] as [(Set<FlagFilter>, [ImageFlag?])])
    func showsTheUnionOfTheChosenFlags(filter: Set<FlagFilter>, shown: [ImageFlag?]) {
        #expect(Self.allFlags.filter { filter.matches($0) } == shown)
        #expect(filter.isFiltering == (shown.count < Self.allFlags.count))
    }

    @Test func survivesARelaunch() throws {
        let suite = "KukTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(Set<FlagFilter>(from: defaults).isEmpty)
        for filter in [[.picked, .rejected], [.unflagged], []] as [Set<FlagFilter>] {
            filter.save(to: defaults)
            #expect(Set<FlagFilter>(from: defaults) == filter)
        }
    }

    @Test func openingAHiddenImageClearsTheFilter() async throws {
        let tree = try TempTree()
        try tree.file("a.jpg")
        let url = try tree.file("b.jpg")
        let model = AppModel()
        model.flagFilter = [.picked]
        // Not handleDrop, which would add the folder to the user's recents.
        model.expectImage(url.canonicalPath)
        model.display(folder: tree.root.canonicalPath)
        for _ in 0..<200 where model.selection == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.flagFilter.isEmpty)
        #expect(model.currentItem?.name == "b.jpg")
    }

    @Test func changingAFlagUpdatesTheFilteredGrid() {
        let photo = ImageItem(
            url: URL(string: "photos-asset://x/c.jpg")!, modifiedAt: .distantPast, fileSize: 0,
            origin: .asset("x")
        )
        let model = AppModel()
        model.items = [item("a.jpg"), item("b.jpg"), photo]
        model.setFlag(.pick, for: [model.items[0]])

        model.flagFilter = [.unflagged]
        #expect(model.visibleItems.map(\.name) == ["b.jpg", "c.jpg"])
        model.setFlag(.reject, for: [model.items[1]])
        #expect(model.visibleItems.map(\.name) == ["c.jpg"])

        model.flagFilter = [.picked, .rejected]
        #expect(model.visibleItems.map(\.name) == ["a.jpg", "b.jpg"])
        model.setFlag(nil, for: [model.items[0]])
        #expect(model.visibleItems.map(\.name) == ["b.jpg"])

        model.flagFilter = []
        #expect(model.visibleItems.count == 3)
    }
}

// MARK: - Renaming

struct RenamePatternTests {
    @Test func replacesTheHashRunWithAPaddedCounter() {
        #expect(RenamePattern.name(pattern: "Trip-###", number: 7) == "Trip-007")
        #expect(RenamePattern.name(pattern: "Trip-#", number: 12) == "Trip-12")
    }

    @Test func appendsACounterWithoutHashes() {
        #expect(RenamePattern.name(pattern: "Trip", number: 3) == "Trip-3")
    }

    @Test func usesTheLongestRunAndKeepsOtherHashes() {
        #expect(RenamePattern.name(pattern: "A#B###", number: 5) == "A#B005")
    }

    @Test func sanitizesSlashes() {
        #expect(RenamePattern.name(pattern: "a/b-##", number: 1) == "a_b-01")
    }

    @Test func planKeepsExtensionsAndFolders() {
        let urls = [URL(fileURLWithPath: "/x/IMG_1.JPG"), URL(fileURLWithPath: "/x/IMG_2.heic")]
        let plan = RenamePattern.plan(urls, pattern: "Day-##", start: 1)
        #expect(plan.map(\.destination.path) == ["/x/Day-01.JPG", "/x/Day-02.heic"])
    }
}

// MARK: - Sorting & grouping

struct SortingTests {
    @Test func namesSortNaturally() {
        let items = [item("img10.jpg"), item("img2.jpg"), item("IMG1.jpg")]
        #expect(AppModel.sorted(items, by: .nameAsc).map(\.name) == ["IMG1.jpg", "img2.jpg", "img10.jpg"])
        #expect(AppModel.sorted(items, by: .nameDesc).map(\.name) == ["img10.jpg", "img2.jpg", "IMG1.jpg"])
    }

    @Test func tiesFallBackToTheName() {
        let items = [item("b.jpg", modified: 5), item("a.jpg", modified: 5), item("c.jpg", modified: 9)]
        #expect(AppModel.sorted(items, by: .modifiedDesc).map(\.name) == ["c.jpg", "a.jpg", "b.jpg"])
        let sized = [item("b.jpg"), item("a.jpg")]
        #expect(AppModel.sorted(sized, by: .sizeDesc).map(\.name) == ["a.jpg", "b.jpg"])
    }

    @Test func dateTakenFallsBackToModificationDate() {
        let a = item("a.jpg", modified: 100)
        let b = item("b.jpg", modified: 50)
        let dates = [b.url: Date(timeIntervalSince1970: 500)]
        #expect(AppModel.sorted([a, b], by: .dateTakenDesc, dateTaken: dates).map(\.name) == ["b.jpg", "a.jpg"])
    }

    @Test func groupsPutTheRootFirstThenSubfoldersAlphabetically() {
        let items = [
            item("1.jpg", in: "/r/zeta"),
            item("2.jpg", in: "/r"),
            item("3.jpg", in: "/r/alpha/deep"),
        ]
        let groups = AppModel.group(items, relativeTo: URL(fileURLWithPath: "/r"))
        #expect(groups.map(\.title) == ["r", "alpha / deep", "zeta"])
    }
}

// MARK: - Metadata

struct ExifDateTests {
    @Test func parsesExifDates() throws {
        let date = try #require(MetadataReader.parseExifDate("2024:07:23 14:05:09"))
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        #expect(parts.year == 2024 && parts.month == 7 && parts.day == 23)
        #expect(parts.hour == 14 && parts.minute == 5 && parts.second == 9)
    }

    @Test func rejectsEmptyAndZeroDates() {
        #expect(MetadataReader.parseExifDate("0000:00:00 00:00:00") == nil)
        #expect(MetadataReader.parseExifDate("") == nil)
        #expect(MetadataReader.parseExifDate("2024:07") == nil)
    }
}

// MARK: - Finder tags

struct ImageTotalTests {
    @Test func countsImagesInTheWholeSubtree() throws {
        let tree = try TempTree()
        try tree.file("a.jpg")
        try tree.file("notes.txt")
        try tree.file("sub/b.png")
        try tree.file("sub/deeper/c.heic")
        try tree.file(".hidden/d.jpg")
        try tree.folder("empty")
        #expect(FolderIndex.countImages(in: tree.root) == ImageTotal(count: 3, isCapped: false))
        #expect(FolderIndex.countImages(in: tree.root.appendingPathComponent("sub")) == ImageTotal(count: 2, isCapped: false))
    }

    @Test func stopsEarlyOnHugeTrees() throws {
        let tree = try TempTree()
        for i in 0..<5 { try tree.file("\(i).jpg") }
        let total = FolderIndex.countImages(in: tree.root, limit: 3)
        #expect(total.isCapped)
        #expect(total.count == 3)
    }
}

struct ContentQueryTests {
    private func record(_ labels: [String: Float], text: String = "") -> ContentRecord {
        ContentRecord(modified: 0, size: 0, asset: nil, labels: labels, text: text)
    }

    @Test func matchesWholeLabelWordsAndPlurals() {
        let dog = record(["animal": 0.9, "dog": 0.8, "blue_sky": 0.5])
        #expect(ContentQuery("dog").matches(name: "IMG_1.jpg", record: dog))
        #expect(ContentQuery("Dogs").matches(name: "IMG_1.jpg", record: dog))
        #expect(ContentQuery("sky").matches(name: "IMG_1.jpg", record: dog))
        #expect(!ContentQuery("do").matches(name: "IMG_1.jpg", record: dog))
        #expect(ContentQuery("puppies").matches(name: "x.jpg", record: record(["puppy": 0.9])))
    }

    @Test func everyTermMustMatchSomewhere() {
        let beachDog = record(["dog": 0.8, "beach": 0.6], text: "uctenka tesco")
        #expect(ContentQuery("dog beach").matches(name: "a.jpg", record: beachDog))
        #expect(!ContentQuery("dog cat").matches(name: "a.jpg", record: beachDog))
        // Recognized text, diacritics folded, and the filename count too.
        #expect(ContentQuery("Účtenka").matches(name: "a.jpg", record: beachDog))
        #expect(ContentQuery("holiday dog").matches(name: "Holiday 2026.jpg", record: beachDog))
    }

    @Test func weakLabelsDontMatch() {
        #expect(!ContentQuery("cat").matches(name: "a.jpg", record: record(["cat": 0.2])))
        #expect(!ContentQuery("cat").matches(name: "a.jpg", record: nil))
        #expect(!ContentQuery("  ").matches(name: "a.jpg", record: record(["cat": 0.9])))
    }
}

struct ContentIndexTests {
    private func record(_ labels: [String: Float], asset: String? = nil) -> ContentRecord {
        ContentRecord(modified: 0, size: 0, asset: asset, labels: labels, text: "")
    }

    @Test func searchesOpenFoldersAndPhotos() async throws {
        let tree = try TempTree()
        let index = ContentIndex(storeURL: tree.root.appendingPathComponent("index.json"))
        await index.insert(record(["dog": 0.9]), at: "/Pictures/a/dog.jpg")
        await index.insert(record(["cat": 0.9]), at: "/Pictures/a/cat.jpg")
        await index.insert(record(["dog": 0.9]), at: "/Other/dog2.jpg")
        await index.insert(record(["dog": 0.9], asset: "ID1"), at: "/Cache/ID1-1/IMG_9.heic")

        let roots = [URL(fileURLWithPath: "/Pictures")]
        let files = await index.search(ContentQuery("dog"), roots: roots, includePhotos: false)
        #expect(files.map(\.url.path) == ["/Pictures/a/dog.jpg"])

        let withPhotos = await index.search(ContentQuery("dog"), roots: roots, includePhotos: true)
        #expect(Set(withPhotos.map(\.url.path)) == ["/Pictures/a/dog.jpg", "/Cache/ID1-1/IMG_9.heic"])
        #expect(withPhotos.first { $0.isAsset }?.assetIdentifier == "ID1")

        let current = [item("dog.jpg", in: "/Pictures/a"), item("cat.jpg", in: "/Pictures/a")]
        let matches = await index.matches(ContentQuery("dog"), among: current)
        #expect(matches == [URL(fileURLWithPath: "/Pictures/a/dog.jpg")])
    }

    @Test func persistsRenamesAndPrunes() async throws {
        let tree = try TempTree()
        let store = tree.root.appendingPathComponent("index.json")
        let index = ContentIndex(storeURL: store)
        await index.insert(record(["dog": 0.9]), at: "/P/old.jpg")
        await index.insert(record(["cat": 0.9]), at: "/P/gone.jpg")
        await index.move([("/P/old.jpg", "/P/new.jpg")])
        await index.prune(under: URL(fileURLWithPath: "/P"), keeping: [item("new.jpg", in: "/P")])
        await index.save()

        let reloaded = ContentIndex(storeURL: store)
        let all = await reloaded.search(
            ContentQuery("jpg"), roots: [URL(fileURLWithPath: "/P")], includePhotos: false
        )
        #expect(all.map(\.url.path) == ["/P/new.jpg"])
    }

    /// A white PNG with one line of large black text.
    private func textImage(_ text: String, named name: String, in tree: TempTree) throws -> URL {
        let image = NSImage(size: NSSize(width: 1600, height: 600))
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 1600, height: 600).fill()
        (text as NSString).draw(
            at: NSPoint(x: 80, y: 250), withAttributes: [.font: NSFont.systemFont(ofSize: 80)]
        )
        image.unlockFocus()
        let url = tree.root.appendingPathComponent(name)
        let tiff = try #require(image.tiffRepresentation)
        let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        try png.write(to: url)
        return url
    }

    @Test func indexesQueuedImages() async throws {
        let tree = try TempTree()
        let words = ["Mango", "Kiwi", "Banana", "Cherry", "Lemon", "Papaya"]
        var items: [ImageItem] = []
        for (i, word) in words.enumerated() {
            let url = try textImage(word, named: "\(i).png", in: tree)
            items.append(ImageItem(url: url, modifiedAt: Date(timeIntervalSince1970: 1), fileSize: 1))
        }
        let index = ContentIndex(storeURL: tree.root.appendingPathComponent("index.json"))
        await index.enqueue(items)
        // Usually well under a second, but the first Vision use after a fresh
        // build can take half a minute on a busy machine; only a real hang
        // should fail this.
        for _ in 0..<2400 where !(await index.isIdle) {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(await index.isIdle)
        let found = await index.search(ContentQuery("papaya"), roots: [tree.root], includePhotos: false)
        #expect(found.map(\.name) == ["5.png"])

        // Up-to-date images aren't queued again.
        await index.enqueue(items)
        #expect(await index.isIdle)
    }

    @Test func readsTextInImages() async throws {
        let tree = try TempTree()
        let url = try textImage("ÚČTENKA Tesco Praha", named: "receipt.png", in: tree)

        let record = try #require(await ContentAnalyzer.analyze(ImageItem(url: url, modifiedAt: .now, fileSize: 1)))
        #expect(record.text.contains("uctenka"))
        #expect(ContentQuery("tesco").matches(name: "receipt.png", record: record))
    }
}

struct FinderTagsTests {
    @Test func readsFlagsFromTagNames() {
        #expect(FinderTags.flag(fromTagNames: ["Work", "Pick"]) == .pick)
        #expect(FinderTags.flag(fromTagNames: ["Reject"]) == .reject)
        #expect(FinderTags.flag(fromTagNames: ["Work"]) == nil)
        #expect(FinderTags.flag(fromTagNames: nil) == nil)
    }

    @Test func tagEntriesRoundTrip() throws {
        let entries = ["Pick\n2", "Work"]
        let data = try #require(FinderTags.encode(entries))
        #expect(FinderTags.decode(data) == entries)
        #expect(FinderTags.tagName(of: "Pick\n2") == "Pick")
        #expect(FinderTags.tagName(of: "Work") == "Work")
    }

    @Test func writingReplacesOnlyCullingTags() throws {
        let tree = try TempTree()
        let url = try tree.file("photo.jpg")
        try (url as NSURL).setResourceValue(["Work"], forKey: .tagNamesKey)

        #expect(FinderTags.write(.pick, to: url))
        #expect(Set(try tagNames(url)) == ["Work", "Pick"])

        #expect(FinderTags.write(.reject, to: url))
        #expect(Set(try tagNames(url)) == ["Work", "Reject"])

        #expect(FinderTags.write(nil, to: url))
        #expect(try tagNames(url) == ["Work"])
    }

    private func tagNames(_ url: URL) throws -> [String] {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        return try fresh.resourceValues(forKeys: [.tagNamesKey]).tagNames ?? []
    }
}

// MARK: - Held arrow keys

@MainActor
struct SkimDetectorTests {
    private let start = ContinuousClock.now

    @Test func singleStepDecodesAtOnceButOnlyOnce() {
        var detector = SkimDetector()
        detector.photoChanged(at: start)
        let first = detector.takeImmediateDecode()
        // The window is resized: the same photo needs a bigger decode.
        let second = detector.takeImmediateDecode()
        #expect(first)
        #expect(!second)
    }

    @Test func quickStepsWaitUntilTheyStop() {
        var detector = SkimDetector()
        detector.photoChanged(at: start)
        detector.photoChanged(at: start + .milliseconds(150))
        let second = detector.takeImmediateDecode()
        detector.photoChanged(at: start + .milliseconds(300))
        let third = detector.takeImmediateDecode()
        detector.photoChanged(at: start + .milliseconds(900))
        let afterPause = detector.takeImmediateDecode()
        #expect(!second)
        #expect(!third)
        #expect(afterPause)
    }
}

@MainActor
struct HeldKeyStepperTests {
    @Test func repeatsWaitForThePhoto() {
        let stepper = HeldKeyStepper()
        stepper.canvasAppeared()
        let a = item("a.jpg"), b = item("b.jpg")

        stepper.shownItem = a
        #expect(stepper.shouldStep(isRepeat: true, from: a, isKeyDown: true))
        // Now on b, which is still loading: repeats are dropped, not queued.
        #expect(!stepper.shouldStep(isRepeat: true, from: b, isKeyDown: true))
        stepper.shownItem = nil
        #expect(!stepper.shouldStep(isRepeat: true, from: b, isKeyDown: true))
        stepper.shownItem = b
        #expect(stepper.shouldStep(isRepeat: true, from: b, isKeyDown: true))
    }

    @Test func repeatsStopWhenTheKeyIsReleased() {
        let stepper = HeldKeyStepper()
        stepper.canvasAppeared()
        let a = item("a.jpg")
        stepper.shownItem = a
        #expect(!stepper.shouldStep(isRepeat: true, from: a, isKeyDown: false))
    }

    @Test func freshPressesAlwaysMove() {
        let stepper = HeldKeyStepper()
        stepper.canvasAppeared()
        #expect(stepper.shouldStep(isRepeat: false, from: item("a.jpg"), isKeyDown: false))
        #expect(!stepper.isHolding)
    }

    @Test func nothingToWaitForWithoutAPhoto() {
        let stepper = HeldKeyStepper()
        // No canvas on screen, then a focused folder tile.
        #expect(stepper.shouldStep(isRepeat: true, from: item("a.jpg"), isKeyDown: true))
        stepper.canvasAppeared()
        #expect(stepper.shouldStep(isRepeat: true, from: nil, isKeyDown: true))
        #expect(stepper.isHolding)
    }
}

// MARK: - Prefetch order

struct PrefetchPlanTests {
    private func order(_ seconds: [TimeInterval], around index: Int, reach: Int = 100) -> [Int] {
        PrefetchPlan.order(around: index, count: seconds.count, reach: reach) {
            Date(timeIntervalSince1970: seconds[$0])
        }
    }

    @Test func alternatesWithinASequence() {
        #expect(order([0, 2, 4, 6, 8, 10, 12], around: 3) == [4, 2, 5, 1, 6, 0])
    }

    @Test func staysInTheSequenceBeforeCrossingAGap() {
        // The photo after the current one was taken an hour later.
        #expect(order([0, 2, 4, 6, 3606, 3608], around: 3) == [4, 2, 1, 0, 5])
    }

    @Test func respectsTheEndsAndTheReach() {
        #expect(order([0, 2, 4, 6], around: 0) == [1, 2, 3])
        #expect(order([0, 2, 4, 6, 8, 10, 12], around: 3, reach: 1) == [4, 2])
        #expect(order([0], around: 0).isEmpty)
        #expect(order([0, 2], around: 0, reach: 0).isEmpty)
    }
}

// MARK: - Decode sizes

@MainActor
struct DecodeBoxTests {
    @Test func roundsTheViewportUpToAStep() {
        #expect(DecodeBox(viewport: CGSize(width: 1000, height: 700), scale: 2) == DecodeBox(width: 2048, height: 1536))
        #expect(DecodeBox(viewport: CGSize(width: 1512, height: 982), scale: 2) == DecodeBox(width: 3072, height: 2048))
    }

    @Test func clampsToTheLimits() {
        #expect(DecodeBox(viewport: .zero, scale: 2) == nil)
        #expect(DecodeBox(viewport: CGSize(width: 9000, height: 100), scale: 2)
                == DecodeBox(width: DecodeBox.maximum, height: DecodeBox.minimum))
    }

    @Test func fitsPhotosIntoTheBox() {
        let box = DecodeBox(width: 5120, height: 3072)
        #expect(box.fittedLongestSide(width: 8000, height: 4000) == 5120)
        #expect(box.fittedLongestSide(width: 4000, height: 6000) == 3072)
        // Never upscaled.
        #expect(box.fittedLongestSide(width: 800, height: 600) == 800)
    }

    @Test func thumbnailBuckets() {
        #expect(ThumbnailCache.bucket(for: 160) == 192)
        #expect(ThumbnailCache.bucket(for: 257) == 384)
        #expect(ThumbnailCache.bucket(for: 5000) == 1024)
    }

    @Test func thumbnailCacheGrowsWithTheMemory() {
        let gigabyte: UInt64 = 1024 * 1024 * 1024
        #expect(ThumbnailCache.gridCostLimit(physicalMemory: 4 * gigabyte) == 256 * 1024 * 1024)
        #expect(ThumbnailCache.gridCostLimit(physicalMemory: 24 * gigabyte) == 768 * 1024 * 1024)
        #expect(ThumbnailCache.gridCostLimit(physicalMemory: 128 * gigabyte) == 1024 * 1024 * 1024)
    }

    @Test func zoomMath() {
        let math = ZoomMath(
            containerSize: CGSize(width: 500, height: 500),
            pixelSize: CGSize(width: 2000, height: 1000),
            displayScale: 2
        )
        #expect(math.fittedZoom == 0.5)
        #expect(math.apply(.zoomIn, to: .fit) == .zoom(0.625))
        #expect(math.apply(.actualSize, to: .fit) == .zoom(1))
    }

    /// Steps through photos of the given sizes (in points) while zoomed in, and
    /// returns the relative position at the end.
    private func positionAfterStepping(through sizes: [CGSize], zoom: CGFloat) throws -> PanPosition {
        let scroll = ZoomableImageView.makeScrollView()
        scroll.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        let coordinator = ZoomableImageView.Coordinator()
        coordinator.attach(to: scroll)
        var mode = ZoomMode.fit
        func show(_ size: CGSize) {
            coordinator.update(scroll: scroll, view: ZoomableImageView(
                image: NSImage(size: size), animatedURL: nil, pointSize: size, backgroundColor: .black,
                zoom: Binding(get: { mode }, set: { mode = $0 })
            ))
        }
        show(sizes[0])
        mode = .zoom(zoom)
        show(sizes[0])
        // The user pans to a spot off the center.
        let clip = scroll.contentView
        clip.setBoundsOrigin(CGPoint(
            x: sizes[0].width * 0.3 - clip.bounds.width / 2,
            y: sizes[0].height * 0.7 - clip.bounds.height / 2
        ))
        for size in sizes.dropFirst() { show(size) }
        #expect(mode == .zoom(zoom))
        #expect(abs(scroll.magnification - zoom) < 0.001)
        let size = try #require(sizes.last)
        return try #require(PanPosition(center: CGPoint(x: clip.bounds.midX, y: clip.bounds.midY), in: size))
    }

    @Test(arguments: [
        [CGSize(width: 2000, height: 1500), CGSize(width: 2000, height: 1500)],
        [CGSize(width: 2000, height: 1500), CGSize(width: 3000, height: 4000)],
        // The photo in between fits the viewport, so it can't show the spot.
        [CGSize(width: 2000, height: 1500), CGSize(width: 100, height: 80), CGSize(width: 2000, height: 1500)]
    ])
    func zoomAndPositionCarryOverToTheNextPhoto(sizes: [CGSize]) throws {
        let position = try positionAfterStepping(through: sizes, zoom: 1.5)
        #expect(abs(position.x - 0.3) < 0.005)
        #expect(abs(position.y - 0.7) < 0.005)
    }

    @Test func fitLabelHasNoPercentageUntilTheSizeIsKnown() {
        let container = CGSize(width: 500, height: 500)
        let unknown = ZoomMath(containerSize: container, pixelSize: nil, displayScale: 2)
        let known = ZoomMath(
            containerSize: container,
            pixelSize: CGSize(width: 2000, height: 1000),
            displayScale: 2
        )
        #expect(!unknown.label(for: .fit).contains("%"))
        #expect(known.label(for: .fit).contains("50"))
    }
}

// MARK: - Scanning & folder navigation

struct ScannerTests {
    @Test func nonRecursiveScanIgnoresSubfolders() throws {
        let tree = try TempTree()
        try tree.file("a.jpg")
        try tree.file("notes.txt")
        try tree.file("sub/b.jpg")
        try tree.file("sub/deep/c.png")

        let flat = try #require(ImageScanner.scan(tree.root, recursive: false))
        #expect(flat.items.map(\.name) == ["a.jpg"])

        let all = try #require(ImageScanner.scan(tree.root, recursive: true))
        #expect(Set(all.items.map(\.name)) == ["a.jpg", "b.jpg", "c.png"])
    }

    @Test func scanReadsFlagsFromTags() throws {
        let tree = try TempTree()
        let picked = try tree.file("picked.jpg")
        try tree.file("plain.jpg")
        FinderTags.write(.pick, to: picked)

        let result = try #require(ImageScanner.scan(tree.root, recursive: false))
        #expect(result.flags.count == 1)
        #expect(result.flags.first?.value == .pick)
        #expect(result.flags.first?.key.lastPathComponent == "picked.jpg")
    }
}

struct FolderNavigatorTests {
    /// root/ a/ (a1/ img) b/ (empty) c/ img
    private func makeTree() throws -> TempTree {
        let tree = try TempTree()
        try tree.file("root/a/a1/1.jpg")
        try tree.folder("root/b")
        try tree.file("root/c/2.jpg")
        return tree
    }

    @Test func nextSkipsFoldersWithoutImages() throws {
        let tree = try makeTree()
        let root = tree.root.appendingPathComponent("root")
        let a1 = FolderNavigator.step(from: root, roots: [root], forward: true, descend: true)
        #expect(a1?.lastPathComponent == "a1")
        let c = FolderNavigator.step(from: try #require(a1), roots: [root], forward: true, descend: true)
        #expect(c?.lastPathComponent == "c")
        #expect(FolderNavigator.step(from: try #require(c), roots: [root], forward: true, descend: true) == nil)
    }

    @Test func previousWalksBackDepthFirst() throws {
        let tree = try makeTree()
        let root = tree.root.appendingPathComponent("root")
        let c = root.appendingPathComponent("c")
        let back = FolderNavigator.step(from: c, roots: [root], forward: false, descend: true)
        #expect(back?.lastPathComponent == "a1")
    }

    @Test func withSubfoldersIncludedOnlySiblingsAreVisited() throws {
        let tree = try makeTree()
        let root = tree.root.appendingPathComponent("root")
        let a = root.appendingPathComponent("a")
        // "a" has images below it, "b" none at all, so the next stop is "c".
        let next = FolderNavigator.step(from: a, roots: [root], forward: true, descend: false)
        #expect(next?.lastPathComponent == "c")
    }
}

// MARK: - Decoding pipeline

/// Writes a solid-colour image (optionally several frames) with ImageIO.
private func writeImage(_ url: URL, type: String, width: Int, height: Int, frames: Int = 1, orientation: Int = 1) throws {
    let context = try #require(CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ))
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try #require(context.makeImage())
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, frames, nil))
    for _ in 0..<frames { CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: orientation] as CFDictionary) }
    #expect(CGImageDestinationFinalize(destination))
}

struct DecodingTests {
    private let box = DecodeBox(width: 1536, height: 1024)

    @Test func decodesToTheRequestedSizeOrNative() throws {
        let tree = try TempTree()
        let url = tree.root.appendingPathComponent("big.jpg")
        try writeImage(url, type: "public.jpeg", width: 3000, height: 2000)

        let fitted = try #require(ImageDecoder.decode(url: url, box: box))
        #expect(fitted.image.width == 1536)
        #expect(!fitted.isNative)
        let native = try #require(ImageDecoder.decode(url: url))
        #expect(native.image.width == 3000)
        #expect(native.isNative)
        // A box above the native size never upscales.
        let small = try #require(ImageDecoder.decode(url: url, box: DecodeBox(width: 8192, height: 8192)))
        #expect(small.image.width == 3000)
        #expect(small.isNative)
    }

    @Test func portraitPhotosAreFittedByHeight() throws {
        let tree = try TempTree()
        let url = tree.root.appendingPathComponent("portrait.jpg")
        try writeImage(url, type: "public.jpeg", width: 2000, height: 3000)
        let upright = try #require(ImageDecoder.decode(url: url, box: box))
        #expect(upright.image.height == 1024)

        // The same shape stored sideways with an EXIF rotation.
        let turned = tree.root.appendingPathComponent("turned.jpg")
        try writeImage(turned, type: "public.jpeg", width: 3000, height: 2000, orientation: 6)
        let rotated = try #require(ImageDecoder.decode(url: turned, box: box))
        #expect(rotated.image.height == 1024)
        #expect(rotated.image.width < 1024)
    }

    @Test func onlyRealAnimationsCountAsAnimated() throws {
        let tree = try TempTree()
        let gif = tree.root.appendingPathComponent("anim.gif")
        let tiff = tree.root.appendingPathComponent("pages.tiff")
        let still = tree.root.appendingPathComponent("still.gif")
        try writeImage(gif, type: "com.compuserve.gif", width: 20, height: 20, frames: 3)
        try writeImage(tiff, type: "public.tiff", width: 20, height: 20, frames: 3)
        try writeImage(still, type: "com.compuserve.gif", width: 20, height: 20)

        #expect(ImageDecoder.isAnimated(url: gif))
        #expect(!ImageDecoder.isAnimated(url: tiff))
        #expect(!ImageDecoder.isAnimated(url: still))
    }

    private func photo(_ name: String, in tree: TempTree, width: Int = 3000, height: Int = 2000) throws -> ImageItem {
        let url = tree.root.appendingPathComponent(name)
        try writeImage(url, type: "public.jpeg", width: width, height: height)
        return ImageItem(url: url, modifiedAt: Date(timeIntervalSince1970: 0), fileSize: 0)
    }

    @Test func aBiggerCachedDecodeServesSmallerRequests() async throws {
        let tree = try TempTree()
        let photo = try photo("photo.jpg", in: tree)
        let cache = FullImageCache()
        let big = DecodeBox(width: 2048, height: 1536)

        #expect(cache.cached(for: photo, box: box) == nil)
        let decoded = try #require(await cache.image(for: photo, box: big))
        #expect(decoded.image.pixelLongestSide == 2048)
        #expect(cache.cached(for: photo, box: box)?.image === decoded.image)
        #expect(cache.cached(for: photo, box: DecodeBox(width: 2560, height: 2048)) == nil)
        #expect(cache.largestCached(for: photo) === decoded.image)
    }

    @Test func evictsTheLeastRecentlyUsedPhoto() async throws {
        let tree = try TempTree()
        let photos = try (0..<3).map { try photo("\($0).jpg", in: tree) }
        let cache = FullImageCache(countLimit: 2)
        // Held, or the system could discard them while the test runs.
        var held: [DisplayImage?] = []
        for photo in photos.prefix(2) { held.append(await cache.image(for: photo, box: box)) }
        _ = cache.cached(for: photos[0], box: box)
        held.append(await cache.image(for: photos[2], box: box))
        #expect(photos.map { cache.cached(for: $0, box: box) != nil } == [true, false, true])
        withExtendedLifetime(held) {}
    }

    @Test func discardedPixelsAreAMissUnlessInUse() async throws {
        let tree = try TempTree()
        let photos = try (0..<2).map { try photo("\($0).jpg", in: tree) }
        let cache = FullImageCache()
        let shown = try #require(await cache.image(for: photos[0], box: box))
        var other = await cache.image(for: photos[1], box: box)
        #expect(cache.cachedCost(for: photos[1], box: box) != nil)
        #expect(other != nil)
        other = nil

        cache.purgeForTesting()
        #expect(cache.cached(for: photos[0], box: box)?.image === shown.image)
        #expect(cache.cached(for: photos[1], box: box) == nil)
        #expect(cache.lastPurge != nil)
        // Decoded again, not served as an empty bitmap.
        #expect(await cache.image(for: photos[1], box: box) != nil)
    }

    @Test func purgeableCopiesKeepTheirPixels() throws {
        let tree = try TempTree()
        let photo = try photo("photo.jpg", in: tree, width: 301, height: 200)
        let source = try #require(ImageDecoder.decode(url: photo.url)).image
        let bitmap = try #require(PurgeableBitmap(copying: source))
        // Twice, so the second image comes back out of volatile memory, unless
        // the system has discarded it by then.
        for pass in 0..<2 {
            try autoreleasepool {
                let made = bitmap.makeImage()
                if pass == 1, made == nil { return }
                let image = try #require(made)
                let cg = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
                #expect(cg.colorSpace == source.colorSpace)
                let copy = NSBitmapImageRep(cgImage: cg), original = NSBitmapImageRep(cgImage: source)
                for (x, y) in [(0, 0), (300, 199), (150, 100)] {
                    #expect(copy.colorAt(x: x, y: y) == original.colorAt(x: x, y: y))
                }
            }
        }
    }

    /// Prefetches around the middle of nine photos and returns those in memory
    /// afterwards, before and after the system takes back all volatile memory.
    @MainActor private func prefetched(
        window: Int, core: Int, reducedCore: Int, level: MemoryPressure.Level, jumps: [Int] = []
    ) async throws -> (before: Set<Int>, afterPurge: Set<Int>) {
        let tree = try TempTree()
        let photos = try (0..<9).map { try photo("\($0).jpg", in: tree) }
        let cache = FullImageCache()
        let one = 1536 * 1024 * 4
        let prefetcher = DisplayPrefetcher(
            cache: cache,
            limits: .init(window: window * one, core: core * one, reducedCore: reducedCore * one),
            fixedLevel: level
        )
        // The viewer holds the photo it shows.
        let shown = await cache.image(for: photos[4], box: box)
        prefetcher.update(items: photos, index: 4, jumps: jumps, box: box)
        func loaded() -> Set<Int> {
            Set(photos.indices.filter { cache.cachedCost(for: photos[$0], box: box) != nil })
        }
        try await Task.sleep(for: .seconds(2))
        let before = loaded()
        cache.purgeForTesting()
        return withExtendedLifetime((shown, prefetcher)) { (before, loaded()) }
    }

    @Test @MainActor func theCoreSurvivesMemoryPressure() async throws {
        let result = try await prefetched(window: 9, core: 9, reducedCore: 5, level: .warning)
        #expect(result.afterPurge.isSuperset(of: [2, 3, 4, 5, 6]))
        // Nothing is prefetched far beyond what can be held.
        #expect(!result.before.contains(0) && !result.before.contains(8))
    }

    @Test @MainActor func criticalPressureLeavesTheDirectNeighbours() async throws {
        let result = try await prefetched(window: 9, core: 9, reducedCore: 9, level: .critical)
        #expect(result.afterPurge == [3, 4, 5])
    }

    @Test @MainActor func gridRowJumpsAreHeldWhateverTheLimits() async throws {
        // A 4-column grid: up and down lead to photos 0 and 8.
        let result = try await prefetched(window: 9, core: 9, reducedCore: 9, level: .critical, jumps: [8, 0])
        #expect(result.afterPurge == [0, 3, 4, 5, 8])
    }

    @Test func concurrentThumbnailRequestsShareOneResult() async throws {
        let tree = try TempTree()
        let url = tree.root.appendingPathComponent("thumb.png")
        try writeImage(url, type: "public.png", width: 1200, height: 800)
        let photo = ImageItem(url: url, modifiedAt: Date(), fileSize: 0)
        let cache = ThumbnailCache()

        async let first = cache.thumbnail(for: photo, pointSize: 200, scale: 2)
        async let second = cache.thumbnail(for: photo, pointSize: 250, scale: 2)  // same bucket
        let (a, b) = await (first, second)
        let image = try #require(a)
        #expect(image === b)
        #expect(cache.bestCached(for: photo, scale: 2) === image)
        #expect(cache.cached(for: photo, pointSize: 200, scale: 2) === image)
        #expect(cache.cached(for: photo, pointSize: 100, scale: 2) == nil)  // other bucket
    }

    @Test func stuckQuickLookIsAskedOncePerInterval() {
        let start = ContinuousClock.now
        let retry = start + .seconds(10) + QuickLookHealth.retryInterval
        var health = QuickLookHealth()
        let whenHealthy = health.shouldAsk(at: start)
        health.timedOut(startedAt: start, now: start + .seconds(10))
        let whenStuck = health.shouldAsk(at: start + .seconds(11))
        let firstRetry = health.shouldAsk(at: retry)
        let secondRetry = health.shouldAsk(at: retry + .seconds(1))
        health.answered(at: retry + .seconds(2))
        let afterAnswer = health.shouldAsk(at: retry + .seconds(3))
        #expect(whenHealthy)
        #expect(!whenStuck)
        #expect(firstRetry)
        #expect(!secondRetry)  // one try at a time
        #expect(afterAnswer)
    }

    @Test func slowRequestDoesNotMakeQuickLookStuck() {
        let start = ContinuousClock.now
        var health = QuickLookHealth()
        health.answered(at: start + .seconds(5))
        health.timedOut(startedAt: start, now: start + .seconds(10))
        let asks = health.shouldAsk(at: start + .seconds(11))
        #expect(asks)
    }
}

// MARK: - Folder watching

@MainActor
struct FolderWatcherTests {
    private func event(_ path: String, _ flags: Int) -> FolderWatcher.Event {
        FolderWatcher.Event(path: path, flags: FSEventStreamEventFlags(flags))
    }

    @Test func ignoresAttributeOnlyChanges() {
        let tagged = event("/r/a.jpg", kFSEventStreamEventFlagItemXattrMod | kFSEventStreamEventFlagItemIsFile)
        #expect(!FolderWatcher.isRelevant(tagged, root: "/r", recursive: false))
    }

    @Test func ignoresHiddenFiles() {
        let store = event("/r/.DS_Store", kFSEventStreamEventFlagItemModified)
        #expect(!FolderWatcher.isRelevant(store, root: "/r", recursive: true))
    }

    @Test func nonRecursiveOnlyCaresAboutDirectChildren() {
        let direct = event("/r/a.jpg", kFSEventStreamEventFlagItemCreated)
        let nested = event("/r/sub/a.jpg", kFSEventStreamEventFlagItemCreated)
        #expect(FolderWatcher.isRelevant(direct, root: "/r", recursive: false))
        #expect(!FolderWatcher.isRelevant(nested, root: "/r", recursive: false))
        #expect(FolderWatcher.isRelevant(nested, root: "/r", recursive: true))
    }

    @Test func droppedEventsAlwaysRescan() {
        let dropped = event("/r/sub", kFSEventStreamEventFlagMustScanSubDirs)
        #expect(FolderWatcher.isRelevant(dropped, root: "/r", recursive: false))
    }
}

// MARK: - Leaving the sandbox

struct SandboxMigrationTests {
    @Test func testHostIsDetected() {
        // The host app then skips indexing and restoring folders.
        #expect(AppEnvironment.isRunningTests)
    }

    @Test func movesTheIndexAndRewritesPhotosPaths() throws {
        let tree = try TempTree()
        let oldCache = tree.root.appendingPathComponent("old/Caches/Kuk/Photos", isDirectory: true)
        let newCache = tree.root.appendingPathComponent("new/Caches/Kuk/Photos", isDirectory: true)
        let fileKey = "/Users/someone/Pictures/a.jpg"
        let source = try tree.file("old/ContentIndex.json")
        try JSONEncoder().encode([oldCache.path + "/ABC-1/IMG_1.heic": 1, fileKey: 2]).write(to: source)
        let destination = tree.root.appendingPathComponent("new/Kuk/ContentIndex.json")

        SandboxMigration.migrateContentIndex(
            from: source, to: destination, oldPhotosCache: oldCache, newPhotosCache: newCache
        )

        let moved = try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: destination))
        #expect(moved == [newCache.path + "/ABC-1/IMG_1.heic": 1, fileKey: 2])
    }

    @Test func keepsAnExistingIndex() throws {
        let tree = try TempTree()
        let source = try tree.file("old.json")
        try JSONEncoder().encode(["old": 1]).write(to: source)
        let destination = try tree.file("new.json")
        try JSONEncoder().encode(["new": 2]).write(to: destination)

        SandboxMigration.migrateContentIndex(
            from: source, to: destination, oldPhotosCache: tree.root, newPhotosCache: tree.root
        )

        let kept = try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: destination))
        #expect(kept == ["new": 2])
    }
}

struct LastShownAlbumTests {
    @Test func remembersTheAlbumUntilAFolderIsShown() throws {
        let suite = "LastShownAlbumTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(PhotoAlbum.lastShownID(in: defaults) == nil)

        for kind in [PhotoAlbum.Kind.allPhotos, .favorites, .recents, .collection("ABC/L0/040")] {
            PhotoAlbum.setLastShown(PhotoAlbum(kind: kind, title: "", symbol: "", count: 1), in: defaults)
            #expect(PhotoAlbum.lastShownID(in: defaults) == kind.id)
        }
        PhotoAlbum.setLastShown(nil, in: defaults)
        #expect(PhotoAlbum.lastShownID(in: defaults) == nil)
    }
}

struct RecentFoldersTests {
    @Test func fallsBackToThePathWhenTheBookmarkFails() throws {
        let tree = try TempTree()
        let folder = try tree.folder("Trip")
        let recent = RecentFolder(bookmark: Data([1, 2, 3]), path: folder.path, name: "Trip", lastOpened: .now)
        #expect(RecentFolders.resolve(recent)?.path == folder.path)

        let gone = tree.root.appendingPathComponent("Gone").path
        #expect(RecentFolders.resolve(RecentFolder(bookmark: Data(), path: gone, name: "Gone", lastOpened: .now)) == nil)
    }
}

// MARK: - Photos flags

struct AssetFlagTests {
    @Test func heartsArePicks() {
        let result = AssetFlagStore.merge(stored: ["a": .reject, "b": .pick], hearted: ["c"])
        #expect(result.flags == ["a": .reject, "b": .pick, "c": .pick])
        #expect(result.outdatedRejects.isEmpty)
    }

    @Test func aHeartOverridesAnOlderReject() {
        let result = AssetFlagStore.merge(stored: ["a": .reject, "b": .reject], hearted: ["a"])
        #expect(result.flags == ["a": .pick, "b": .reject])
        #expect(result.outdatedRejects == ["a"])
    }

    @Test func aHeartKeepsTheVersionUntilTheNextEdit() {
        let versions = PhotosAssetVersions()
        let original = Date(timeIntervalSince1970: 1)
        let hearted = Date(timeIntervalSince1970: 2)
        let edited = Date(timeIntervalSince1970: 3)
        #expect(versions.version(of: "a", modified: original) == original)
        versions.keep(original, for: "a", modified: hearted)
        #expect(versions.version(of: "a", modified: hearted) == original)
        #expect(versions.version(of: "a", modified: edited) == edited)
    }
}

// MARK: - Photo location

struct PhotoLocationTests {
    @Test func acceptsOrdinaryCoordinates() {
        let c = PhotoLocation.mapCoordinate(latitude: 50.08, longitude: 14.42)
        #expect(c?.latitude == 50.08)
        #expect(c?.longitude == 14.42)
        #expect(PhotoLocation.mapCoordinate(latitude: -90, longitude: 180) != nil)
        #expect(PhotoLocation.mapCoordinate(latitude: 0, longitude: 10) != nil)
    }

    @Test func rejectsMissingOutOfRangeAndNonFinite() {
        #expect(PhotoLocation.mapCoordinate(latitude: nil, longitude: 1) == nil)
        #expect(PhotoLocation.mapCoordinate(latitude: 1, longitude: nil) == nil)
        #expect(PhotoLocation.mapCoordinate(latitude: 90.1, longitude: 0) == nil)
        #expect(PhotoLocation.mapCoordinate(latitude: 0, longitude: -180.5) == nil)
        #expect(PhotoLocation.mapCoordinate(latitude: .nan, longitude: 1) == nil)
        #expect(PhotoLocation.mapCoordinate(latitude: 1, longitude: .infinity) == nil)
    }

    @Test func zeroZeroIsTreatedAsMissing() {
        #expect(PhotoLocation.mapCoordinate(latitude: 0, longitude: 0) == nil)
    }
}
