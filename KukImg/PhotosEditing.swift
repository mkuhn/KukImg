import Foundation
import Photos

/// The only changes Kuk makes to the Photos library: the heart, which mirrors
/// the Pick flag in both directions, and moving photos to Recently Deleted.
nonisolated enum PhotosEditing {
    /// Shared-album photos and the like can't be hearted; their picks have to
    /// stay in the app's defaults.
    struct HeartResult: Sendable {
        var changed: [String] = []
        var unsupported: [String] = []
        var failed = false
    }

    enum DeleteResult: Sendable {
        case deleted([String])
        /// The user declined the confirmation macOS shows.
        case cancelled
        case failed
    }

    /// Checked before every fetch: PhotoKit may prompt for access otherwise.
    static var isAuthorized: Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return status == .authorized || status == .limited
    }

    /// Identifiers of all hearted images, fresh from the library.
    static func hearted() -> Set<String> {
        guard isAuthorized else { return [] }
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "isFavorite == YES")
        var ids: Set<String> = []
        PHAsset.fetchAssets(with: .image, options: options).enumerateObjects { asset, _, _ in
            ids.insert(asset.localIdentifier)
        }
        return ids
    }

    /// Adds or removes the heart. Assets already in the wanted state count as
    /// changed; ones no longer in the library are in neither list.
    @concurrent
    static func setHeart(_ hearted: Bool, for ids: [String]) async -> HeartResult {
        var result = HeartResult()
        guard isAuthorized else {
            result.unsupported = ids
            return result
        }
        var pending: [PHAsset] = []
        for asset in assets(ids) {
            if asset.isFavorite == hearted {
                result.changed.append(asset.localIdentifier)
            } else if asset.canPerform(.properties) {
                pending.append(asset)
            } else {
                result.unsupported.append(asset.localIdentifier)
            }
        }
        guard !pending.isEmpty else { return result }

        let pendingIDs = pending.map(\.localIdentifier)
        do {
            try await PHPhotoLibrary.shared().performChanges {
                for asset in assets(pendingIDs) {
                    PHAssetChangeRequest(for: asset).isFavorite = hearted
                }
            }
        } catch {
            result.failed = true
            return result
        }
        result.changed += pendingIDs
        // A heart bumps the modification date like an edit would.
        let versions = PhotosAssetVersions.shared
        let before = Dictionary(
            pending.map { ($0.localIdentifier, versions.version(of: $0.localIdentifier, modified: $0.modificationDate)) },
            uniquingKeysWith: { first, _ in first }
        )
        for asset in assets(pendingIDs) {
            versions.keep(before[asset.localIdentifier] ?? nil, for: asset.localIdentifier, modified: asset.modificationDate)
        }
        return result
    }

    /// Moves photos to Recently Deleted. macOS always asks the user first.
    @concurrent
    static func delete(_ ids: [String]) async -> DeleteResult {
        guard isAuthorized else { return .failed }
        let deletable = assets(ids).filter { $0.canPerform(.delete) }.map(\.localIdentifier)
        guard !deletable.isEmpty else { return .failed }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assets(deletable) as NSArray)
            }
            return .deleted(deletable)
        } catch let error as PHPhotosError where error.code == .userCancelled {
            return .cancelled
        } catch {
            return .failed
        }
    }

    private static func assets(_ ids: [String]) -> [PHAsset] {
        var result: [PHAsset] = []
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { asset, _, _ in
            result.append(asset)
        }
        return result
    }
}

/// An asset's modification date is part of its item URL, so that edits reach
/// every cache. Hearting a photo in Kuk changes that date too, but not the
/// picture: the asset then keeps its previous version, and with it its URL,
/// decoded image and zoom, until something else modifies it.
nonisolated final class PhotosAssetVersions: @unchecked Sendable {
    static let shared = PhotosAssetVersions()

    private let lock = NSLock()
    private var kept: [String: (modified: Date?, version: Date?)] = [:]

    func keep(_ version: Date?, for id: String, modified: Date?) {
        lock.withLock { kept[id] = (modified, version) }
    }

    func version(of id: String, modified: Date?) -> Date? {
        lock.withLock {
            guard let entry = kept[id], entry.modified == modified else { return modified }
            return entry.version
        }
    }
}
