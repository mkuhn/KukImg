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
