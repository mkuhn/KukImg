import AppKit
import Foundation
import ImageIO
import Testing
@testable import Kuk

/// A scratch folder with real images in it, removed when the test ends.
@MainActor
private final class ImageFolder {
    let url: URL

    init() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("kuk-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.canonicalPath
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    /// Names of everything in the folder, hidden files included.
    var names: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
    }

    func image(
        _ name: String, type: String = "public.jpeg", width: Int = 60, height: Int = 40,
        properties: [CFString: Any] = [:]
    ) throws -> ImageItem {
        let file = url.appendingPathComponent(name)
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(file as CFURL, type as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        return ImageItem(url: file, modifiedAt: Date(), fileSize: 1)
    }
}

@MainActor
private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
}

@MainActor
struct MetadataRegressionTests {
    @Test func oddExposureTimesHaveNoShutterSpeed() throws {
        let folder = try ImageFolder()
        let photo = try folder.image("a.jpg", properties: [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifExposureTime: 0.0]
        ])
        #expect(MetadataReader.read(url: photo.url).shutterSpeed == nil)
        for odd in [0, -1, 1e-300, Double.infinity, .nan] { #expect(MetadataReader.formatShutter(odd) == nil) }
        #expect(MetadataReader.formatShutter(0.004) == "1/250s")
    }

    @Test func overlongExifDatesAreRejected() {
        #expect(MetadataReader.parseExifDate(String(repeating: "9", count: 40)) == nil)
    }
}

@MainActor
struct ConversionRegressionTests {
    @Test func sameBaseNamesGetTheirOwnOutput() async throws {
        let folder = try ImageFolder()
        var items: [ImageItem] = []
        for index in 0..<4 {
            items.append(try folder.image("\(index).jpg", width: 1500, height: 1000))
            items.append(try folder.image("\(index).tiff", type: "public.tiff", width: 1500, height: 1000))
        }
        let job = ConversionJob()
        job.start(items: items, options: ConversionOptions(format: .png))
        try await waitUntil { job.isFinished }
        #expect(job.succeeded.count == 8)
        #expect(Set(job.succeeded.compactMap(\.output)).count == 8)
        #expect(folder.names.filter { $0.hasSuffix(".png") }.count == 8)
    }

    @Test func failedConversionsLeaveNothingBehind() throws {
        let folder = try ImageFolder()
        let broken = folder.url.appendingPathComponent("broken.jpg")
        try Data([0, 1, 2]).write(to: broken)
        #expect(throws: (any Error).self) { try ImageConverter.convert(broken, options: ConversionOptions(format: .png)) }
        #expect(folder.names == ["broken.jpg"])
    }
}

@MainActor
struct ConversionOrientationTests {
    @Test(arguments: ConversionFormat.available)
    func rotatedPhotosStayUpright(format: ConversionFormat) throws {
        let folder = try ImageFolder()
        let photo = try folder.image("a.jpg", width: 60, height: 40, properties: [kCGImagePropertyOrientation: 6])
        let output = try ImageConverter.convert(photo.url, options: ConversionOptions(format: format))
        let result = MetadataReader.read(url: output)
        #expect(result.pixelWidth == 40)
        #expect(result.pixelHeight == 60)
    }
}

@MainActor
struct RotationRegressionTests {
    @Test func rotatingKeepsTheFlagAndLeavesNothingBehind() throws {
        let folder = try ImageFolder()
        let photo = try folder.image("a.jpg", width: 60, height: 40)
        FinderTags.write(.pick, to: photo.url)
        try ImageRotator.rotateByExif(photo.url, clockwise: true)
        #expect(MetadataReader.read(url: photo.url).pixelWidth == 40)
        #expect(ImageScanner.scan(folder.url, recursive: false)?.flags.values.first == .pick)
        #expect(folder.names == ["a.jpg"])
    }

    @Test func gifsAreLeftAlone() throws {
        let folder = try ImageFolder()
        let gif = try folder.image("a.gif", type: "com.compuserve.gif")
        #expect(!gif.canRotate)
        #expect(throws: (any Error).self) { try ImageRotator.rotateByExif(gif.url, clockwise: true) }
        #expect(folder.names == ["a.gif"])
    }
}

@MainActor
struct RenameRegressionTests {
    /// Files whose content is their original name.
    private func files(_ names: [String], in folder: ImageFolder) throws -> [ImageItem] {
        try names.map { name in
            let url = folder.url.appendingPathComponent(name)
            try Data(name.utf8).write(to: url)
            return ImageItem(url: url, modifiedAt: Date(), fileSize: 1)
        }
    }

    private func content(_ name: String, in folder: ImageFolder) throws -> String {
        try String(contentsOf: folder.url.appendingPathComponent(name), encoding: .utf8)
    }

    @Test func blockedRenamesKeepEveryFileVisible() throws {
        let folder = try ImageFolder()
        let all = try files(["foo.jpg", "n1.jpg", "n2.jpg", "n3.jpg"], in: folder)
        // n2 can't become n3, so n1 can't become n2, so foo can't become n1.
        #expect(AppModel().renameBatch(Array(all.prefix(3)), pattern: "n#", start: 1) == 3)
        #expect(folder.names == ["foo.jpg", "n1.jpg", "n2.jpg", "n3.jpg"])
        for name in folder.names { #expect(try content(name, in: folder) == name) }
    }

    @Test func batchesMayReuseTheirOwnNames() throws {
        let folder = try ImageFolder()
        let all = try files(["foo.jpg", "n1.jpg", "n2.jpg"], in: folder)
        #expect(AppModel().renameBatch(all, pattern: "n#", start: 1) == 0)
        #expect(folder.names == ["n1.jpg", "n2.jpg", "n3.jpg"])
        #expect(try content("n1.jpg", in: folder) == "foo.jpg")
        #expect(try content("n3.jpg", in: folder) == "n2.jpg")
    }

    @Test func caseCanBeChanged() throws {
        let folder = try ImageFolder()
        let all = try files(["photo.jpg", "trip-1.jpg", "trip-2.jpg"], in: folder)
        #expect(AppModel().rename(all[0], to: "Photo") == nil)
        #expect(AppModel().renameBatch(Array(all.suffix(2)), pattern: "Trip-#", start: 1) == 0)
        #expect(folder.names == ["Photo.jpg", "Trip-1.jpg", "Trip-2.jpg"])
    }

    @Test func otherFilesAreNotOverwritten() throws {
        let folder = try ImageFolder()
        let all = try files(["a.jpg", "b.jpg"], in: folder)
        #expect(AppModel().rename(all[0], to: "b") != nil)
        #expect(try content("b.jpg", in: folder) == "b.jpg")
    }
}

@MainActor
struct ScanRegressionTests {
    @Test func flagsSetDuringAScanStay() async throws {
        let folder = try ImageFolder()
        _ = try folder.image("a.jpg")
        let model = AppModel()
        model.display(folder: folder.url)
        try await waitUntil { !model.isLoading }
        let photo = try #require(model.items.first)

        _ = try folder.image("b.jpg")
        model.rescan()
        model.setFlag(.reject, for: [photo])
        // As if the scan had read the file before it was tagged.
        FinderTags.write(nil, to: photo.url)
        try await waitUntil { model.items.count == 2 }
        #expect(model.flag(for: photo) == .reject)

        // The next scan trusts the disk again.
        model.rescan()
        try await waitUntil { model.flag(for: photo) == nil }
        #expect(model.flag(for: photo) == nil)
    }
}

@MainActor
struct RememberedSelectionTests {
    @Test func anEmptiedFolderIsEmpty() async throws {
        let first = try ImageFolder(), second = try ImageFolder()
        let photo = try first.image("a.jpg")
        _ = try second.image("b.jpg")
        let model = AppModel()
        for folder in [first, second] {
            model.display(folder: folder.url)
            try await waitUntil { !model.isLoading }
            #expect(model.items.count == 1)
        }
        try FileManager.default.removeItem(at: photo.url)
        model.display(folder: first.url)
        try await waitUntil { !model.isLoading }
        #expect(model.items.isEmpty)
    }
}

@MainActor
struct PhotosCacheTests {
    @Test func trimmingSparesRunningExports() throws {
        let folder = try ImageFolder()
        let fm = FileManager.default
        for (name, age) in [("running", 0.0), ("abandoned", 86_400.0)] {
            let export = folder.url.appendingPathComponent(name, isDirectory: true)
            try fm.createDirectory(at: export, withIntermediateDirectories: true)
            let partial = export.appendingPathComponent(".partial-1")
            try Data([0]).write(to: partial)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: partial.path)
        }
        PhotosMaterializer.trimCache(in: folder.url, maxBytes: 0)
        #expect(fm.fileExists(atPath: folder.url.appendingPathComponent("running/.partial-1").path))
        #expect(!fm.fileExists(atPath: folder.url.appendingPathComponent("abandoned/.partial-1").path))
    }
}

@MainActor
struct SearchSortTests {
    @Test func dateTakenComesFromTheFiles() async throws {
        let folder = try ImageFolder()
        var items: [ImageItem] = []
        // The newer photo has the older file.
        for (name, year, modified) in [("old.jpg", 2001, 2000.0), ("new.jpg", 2020, 1000.0)] {
            let photo = try folder.image(name, properties: [
                kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "\(year):01:01 00:00:00"]
            ])
            let date = Date(timeIntervalSince1970: modified)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: photo.url.path)
            items.append(ImageItem(url: photo.url, modifiedAt: date, fileSize: photo.fileSize))
        }
        let result = await SearchResultCheck.run(items, order: .dateTakenDesc)
        #expect(result.items.map(\.name) == ["new.jpg", "old.jpg"])
    }
}
