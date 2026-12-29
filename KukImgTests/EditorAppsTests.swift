import Foundation
import Testing
@testable import Kuk

struct EditorAppsTests {
    private func app(_ id: String, _ path: String) -> EditorApp {
        EditorApp(id: id, url: URL(fileURLWithPath: path))
    }

    @Test func picksKnownEditorsInMenuOrderAndAppendsAddedOnes() {
        let photos = app("com.apple.Photos", "/x/Photos.app")
        let photomator = app("com.pixelmatorteam.pixelmator.touch.x.photo", "/x/Photomator.app")
        let capture = app("com.captureone.captureone16", "/x/Capture One.app")
        let browser = app("com.apple.Safari", "/x/Safari.app")
        let other = app("org.example.editor", "/x/Other.app")
        let copy = app(photomator.id, "/y/Photomator.app")
        let result = EditorCatalog.editors(
            installed: [capture, browser, photomator, copy, photos], added: [other, photomator]
        )
        #expect(result == [photos, photomator, capture, other])
        #expect(result.map(\.name) == ["Photos", "Photomator", "Capture One", "Other"])
    }

    @Test func offersOnlyPhotosForLibraryItems() {
        let photos = app("com.apple.Photos", "/x/Photos.app")
        let other = app("org.example.editor", "/x/Other.app")
        let file = ImageItem(url: URL(fileURLWithPath: "/x/a.jpg"), modifiedAt: .distantPast, fileSize: 0)
        let asset = ImageItem(
            url: URL(string: "photos-asset://x/c.jpg")!, modifiedAt: .distantPast, fileSize: 0, origin: .asset("x")
        )
        #expect(EditorCatalog.editors([photos, other], for: [file]) == [photos, other])
        #expect(EditorCatalog.editors([photos, other], for: [asset]) == [photos])
        #expect(EditorCatalog.editors([photos, other], for: [file, asset]) == [photos])
    }
}
