import Foundation

/// Culling flags persisted as Finder tags on the files themselves: a green
/// "Pick" and a red "Reject" tag. They show up in Finder, travel with the file
/// when it is moved or copied and are searchable in Spotlight.
///
/// The tag list is written straight into the `_kMDItemUserTags` extended
/// attribute (the same binary plist Finder writes) because that is the only
/// way to give a tag its colour; other tags on the file are left untouched.
nonisolated enum FinderTags {
    static let pickName = "Pick"
    static let rejectName = "Reject"

    private static let attribute = "com.apple.metadata:_kMDItemUserTags"
    /// Finder's colour indices: 2 = green, 6 = red.
    private static let pickEntry = "\(pickName)\n2"
    private static let rejectEntry = "\(rejectName)\n6"

    /// The flag encoded in a file's tag names (as returned by `.tagNamesKey`).
    static func flag(fromTagNames names: [String]?) -> ImageFlag? {
        guard let names, !names.isEmpty else { return nil }
        if names.contains(pickName) { return .pick }
        if names.contains(rejectName) { return .reject }
        return nil
    }

    /// The file's flag as it is on disk now, past any cached resource values.
    static func read(_ url: URL) -> ImageFlag? {
        flag(fromTagNames: readEntries(url).map(tagName))
    }

    /// Replaces any Pick/Reject tag on the file with `flag` (nil removes both).
    @discardableResult
    static func write(_ flag: ImageFlag?, to url: URL) -> Bool {
        var entries = readEntries(url).filter { entry in
            let name = tagName(of: entry)
            return name != pickName && name != rejectName
        }
        switch flag {
        case .pick:   entries.append(pickEntry)
        case .reject: entries.append(rejectEntry)
        case nil:     break
        }
        return writeEntries(entries, to: url)
    }

    /// Tag entries are "Name" or "Name\n<colour index>".
    static func tagName(of entry: String) -> String {
        entry.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            .first.map(String.init) ?? entry
    }

    static func encode(_ entries: [String]) -> Data? {
        try? PropertyListSerialization.data(fromPropertyList: entries, format: .binary, options: 0)
    }

    static func decode(_ data: Data) -> [String] {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String] ?? []
    }

    private static func readEntries(_ url: URL) -> [String] {
        url.withUnsafeFileSystemRepresentation { path -> [String] in
            guard let path else { return [] }
            let size = getxattr(path, attribute, nil, 0, 0, 0)
            guard size > 0 else { return [] }
            var data = Data(count: size)
            let read = data.withUnsafeMutableBytes { buffer in
                getxattr(path, attribute, buffer.baseAddress, size, 0, 0)
            }
            guard read > 0 else { return [] }
            return decode(data.prefix(read))
        }
    }

    private static func writeEntries(_ entries: [String], to url: URL) -> Bool {
        url.withUnsafeFileSystemRepresentation { path -> Bool in
            guard let path else { return false }
            if entries.isEmpty {
                return removexattr(path, attribute, 0) == 0 || errno == ENOATTR
            }
            guard let data = encode(entries) else { return false }
            return data.withUnsafeBytes { buffer in
                setxattr(path, attribute, buffer.baseAddress, data.count, 0, 0) == 0
            }
        }
    }
}

/// Flags of Photos assets. A Pick is the photo's heart (Favorite) in the
/// library, so it syncs with the user's other devices. Photos has nothing like
/// a Reject, so those live in the app's defaults, keyed by the asset's local
/// identifier, together with picks of assets that can't be hearted.
nonisolated enum AssetFlagStore {
    private static let key = "assetFlags"
    private static let migratedKey = "assetPicksMovedToHearts"

    struct Snapshot: Sendable {
        var flags: [String: ImageFlag]
        /// Rejects hearted since (say, on the iPhone); their entry is obsolete.
        var outdatedRejects: [String]
    }

    /// Flags kept in the defaults only.
    static func stored() -> [String: ImageFlag] {
        let raw = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        return raw.compactMapValues(ImageFlag.init(rawValue:))
    }

    /// All flags, hearts included. Queries the library: call it off the main
    /// thread.
    static func current() -> Snapshot {
        // Defaults first: a reject is stored only once its heart is gone, so
        // a heart found afterwards is newer than the reject.
        let stored = stored()
        return merge(stored: stored, hearted: PhotosEditing.hearted())
    }

    static func merge(stored: [String: ImageFlag], hearted: Set<String>) -> Snapshot {
        var flags = stored
        for id in hearted { flags[id] = .pick }
        let outdated = stored.filter { $0.value == .reject && hearted.contains($0.key) }.map(\.key)
        return Snapshot(flags: flags, outdatedRejects: outdated)
    }

    /// Main actor only, so that updates of the dictionary can't get lost.
    @MainActor
    static func set(_ flag: ImageFlag?, for ids: [String]) {
        guard !ids.isEmpty else { return }
        var raw = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        for id in ids { raw[id] = flag?.rawValue }
        UserDefaults.standard.set(raw, forKey: key)
    }

    /// Brings the library in line with a flag the user set. False if the
    /// library refused, in which case the stored flags are unchanged.
    @MainActor
    static func write(_ flag: ImageFlag?, for ids: [String]) async -> Bool {
        let result = await PhotosEditing.setHeart(flag == .pick, for: ids)
        guard !result.failed else { return false }
        if flag == .pick {
            set(nil, for: result.changed)
            set(.pick, for: result.unsupported)
        } else {
            set(flag, for: ids)
        }
        return true
    }

    /// Picks made before they were hearts become hearts, once.
    @MainActor
    static func migratePicks() async {
        let defaults = UserDefaults.standard
        guard !AppEnvironment.isRunningTests, !defaults.bool(forKey: migratedKey) else { return }
        let picks = stored().filter { $0.value == .pick }.map(\.key)
        if !picks.isEmpty {
            guard await write(.pick, for: picks) else { return }
        }
        defaults.set(true, forKey: migratedKey)
    }
}
