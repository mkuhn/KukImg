import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// An application offered in the "Edit In" menu.
nonisolated struct EditorApp: Identifiable, Equatable, Sendable {
    /// Bundle identifier, or the path of an app that has none.
    let id: String
    let url: URL

    /// Without the ".app" that Finder may be set to show.
    var name: String {
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
    var isPhotos: Bool { id == EditorCatalog.photosID }
}

/// Decides which applications count as image editors. Pure, so it can be
/// tested without looking at what is installed.
nonisolated enum EditorCatalog {
    static let photosID = "com.apple.Photos"

    /// Well-known editors in menu order. Prefixes, because many put their
    /// version number into the identifier; compared without case.
    private static let knownPrefixes = [
        photosID,
        "com.pixelmatorteam.pixelmator",  // Photomator and Pixelmator Pro
        "com.adobe.Photoshop",
        "com.adobe.Lightroom",
        "com.canva.affinity",
        "com.seriflabs.affinityphoto",
        "com.captureone.captureone",
        "com.dxo.photolab",
        "com.skylum.luminar",
        "com.flyingmeat.Acorn",
        "org.darktable",
        "com.rawtherapee",
        "org.gimp.gimp",
        "org.kde.krita",
        "com.apple.Preview",
    ]

    static func rank(of id: String) -> Int? {
        knownPrefixes.firstIndex { id.range(of: $0, options: [.anchored, .caseInsensitive]) != nil }
    }

    /// The well-known ones among the installed apps, then those the user added.
    /// Of several copies of an app, the first one wins.
    static func editors(installed: [EditorApp], added: [EditorApp]) -> [EditorApp] {
        var seen: Set<String> = []
        var known: [(rank: Int, name: String, app: EditorApp)] = []
        for app in installed {
            guard let rank = rank(of: app.id), seen.insert(app.id).inserted else { continue }
            known.append((rank, app.name, app))
        }
        known.sort { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        return known.map(\.app) + added.filter { seen.insert($0.id).inserted }
    }

    /// Editing an exported copy of a Photos item would never reach the
    /// library, so only Photos itself is offered for those.
    static func editors(_ editors: [EditorApp], for items: [ImageItem]) -> [EditorApp] {
        items.contains(where: \.isAsset) ? editors.filter(\.isPhotos) : editors
    }
}

/// The installed image editors plus the apps the user added.
@Observable
final class EditorApps {
    static let shared = EditorApps()
    private static let addedKey = "addedEditors"

    private(set) var editors: [EditorApp] = []
    private(set) var added: [EditorApp] = []
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        refresh()
    }

    /// Looks the applications up again, as some may have come or gone.
    func refresh() {
        let workspace = NSWorkspace.shared
        added = addedIDs.compactMap { id in
            if id.hasPrefix("/") {
                return FileManager.default.fileExists(atPath: id)
                    ? EditorApp(id: id, url: URL(fileURLWithPath: id)) : nil
            }
            return workspace.urlForApplication(withBundleIdentifier: id).map { EditorApp(id: id, url: $0) }
        }
        let types: [UTType] = [.jpeg, .heic, .rawImage]
        var urls = types.flatMap { workspace.urlsForApplications(toOpen: $0) }
        // Photos doesn't have to be registered for any of the types.
        if let photos = workspace.urlForApplication(withBundleIdentifier: EditorCatalog.photosID) {
            urls.append(photos)
        }
        editors = EditorCatalog.editors(installed: urls.map(Self.app), added: added)
    }

    func add(_ url: URL) {
        let app = Self.app(at: url)
        guard app.id != Bundle.main.bundleIdentifier, !addedIDs.contains(app.id) else { return }
        addedIDs.append(app.id)
        refresh()
    }

    func remove(_ app: EditorApp) {
        addedIDs.removeAll { $0 == app.id }
        refresh()
    }

    func chooseApplication() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = String(localized: "Add")
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach(add)
    }

    private var addedIDs: [String] {
        get { defaults.stringArray(forKey: Self.addedKey) ?? [] }
        set { defaults.set(newValue, forKey: Self.addedKey) }
    }

    private static func app(at url: URL) -> EditorApp {
        EditorApp(id: Bundle(url: url)?.bundleIdentifier ?? url.path, url: url)
    }

    // MARK: - Opening

    /// Files are opened in place. A Photos item is shown in Photos.
    static func edit(_ items: [ImageItem], in app: EditorApp) {
        let assets = items.compactMap(\.assetIdentifier)
        let files = items.filter { !$0.isAsset }.map(\.url)
        Task {
            if let asset = assets.first, app.isPhotos {
                await showInPhotos(asset)
            } else if !files.isEmpty {
                do {
                    try await NSWorkspace.shared.open(
                        files, withApplicationAt: app.url, configuration: NSWorkspace.OpenConfiguration()
                    )
                } catch {
                    NSSound.beep()
                }
            }
        }
    }

    /// Photos has no public URL for a photo, but its script command shows one.
    /// `osascript` runs it, so the main thread doesn't wait for Photos or for
    /// the permission macOS asks for the first time.
    private static func showInPhotos(_ id: String) async {
        let script = """
        on run argv
            tell application id "\(EditorCatalog.photosID)"
                activate
                spotlight media item id (item 1 of argv)
            end tell
        end run
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script, id]
        let errors = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        let succeeded = await withCheckedContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus == 0) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(returning: false)
            }
        }
        guard !succeeded else { return }
        try? errors.fileHandleForWriting.close()
        let message = String(decoding: (try? errors.fileHandleForReading.readToEnd()) ?? Data(), as: UTF8.self)
        // errAEEventNotPermitted: the user declined, now or earlier.
        guard message.contains("-1743") else { NSSound.beep(); return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Kuk isn't allowed to control Photos")
        alert.informativeText = String(localized: "To show a photo in Photos, allow it for Kuk in System Settings under Privacy & Security → Automation.")
        alert.runModal()
    }
}

/// Contents of the "Edit In" menu for the given images.
struct EditInMenu: View {
    let items: [ImageItem]
    private var apps: EditorApps { .shared }

    var body: some View {
        let hasAssets = items.contains(where: \.isAsset)
        ForEach(EditorCatalog.editors(apps.editors, for: items)) { app in
            Button { EditorApps.edit(items, in: app) } label: {
                Label {
                    // Opening a file there copies it into the library.
                    Text(app.isPhotos && !hasAssets ? String(localized: "Photos (Import)") : app.name)
                } icon: {
                    Image(nsImage: Self.icon(of: app))
                }
            }
            // Photos can only show one photo at a time.
            .disabled(hasAssets && items.count > 1)
        }
        if !hasAssets {
            Divider()
            Button("Add Application…") { apps.chooseApplication() }
        }
    }

    static func icon(of app: EditorApp) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: app.url.path)
        icon.size = NSSize(width: 16, height: 16)
        return icon
    }
}
