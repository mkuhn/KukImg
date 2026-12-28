# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Kuk is a native macOS 26+ image viewer (SwiftUI + AppKit), built with Xcode 26. The only package dependency is Sparkle (auto-updates, via SPM). `README.md` has the feature list, keyboard shortcuts and a per-type architecture overview. Keep its "Architecture notes" and "Features" sections current when behaviour changes.

## Commands

```bash
# Debug build
xcodebuild -project KukImg.xcodeproj -scheme KukImg -configuration Debug build -quiet

# All tests (Swift Testing, target KukImgTests, hosted in the app)
xcodebuild test -project KukImg.xcodeproj -scheme KukImg -destination 'platform=macOS'

# One suite or one test: -only-testing:<target>/<suite struct>/<test func>
xcodebuild test -project KukImg.xcodeproj -scheme KukImg -destination 'platform=macOS' \
    -only-testing:KukImgTests/GridMathTests/movesOneRowKeepingTheColumn
```

There is no linter or formatter configured.

When done with a change to the app, make sure the build is current and print the full path of the built `Kuk.app`, so the user can open it.

**Releases publish to the outside world. Do not run them unless explicitly asked.**
- `scripts/release.sh <version> "<notes>"` does everything: it pushes `main`, builds, signs, creates the GitHub release, commits and pushes `appcast.xml` + `packaging/kuk.rb`, and pushes the Homebrew tap in `../homebrew-tap`.
- `scripts/make-release.sh <version>` only builds into `dist/`, Sparkle-signs (the EdDSA key is in the login Keychain) and edits `appcast.xml` and `packaging/kuk.rb` locally. It publishes nothing.
- Release commits are titled `release X.Y.Z`. The version comes from the script's `MARKETING_VERSION` override, so `MARKETING_VERSION = 1.0` in the project is expected.

## Project setup that affects code

- **The module is `Kuk`, not `KukImg`.** `PRODUCT_NAME = Kuk` gives `Kuk.app`, so tests use `@testable import Kuk`. The target, scheme and folder are named `KukImg`.
- **Swift 6 with `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`** (plus approachable concurrency). Every type is main-actor by default. Value types, enums and helpers that are used off the main thread must be marked `nonisolated` explicitly, e.g. `ImageItem`, `ImageOrigin` and `SandboxMigration`. Caches and indexes that do background work are `actor`s (`ThumbnailCache`, `ContentIndex`, …). Decoding must stay off the main thread and check for task cancellation.
- **File-system synchronized groups.** Any `.swift` file placed in `KukImg/` or `KukImgTests/` is compiled automatically, so `project.pbxproj` does not need editing to add files.
- **Not sandboxed since 1.8** (`ENABLE_APP_SANDBOX = NO`). `SandboxMigration` copies preferences and the content index out of the old container once, on first launch. Don't reintroduce container-relative paths.
- **Localization** uses `Localizable.xcstrings` with English as the source language and a Czech (`cs`) translation. Use `String(localized:)` or SwiftUI string literals, and add a `cs` translation for every new user-facing string.
- Settings are `@AppStorage` with string keys spread across the views (`"thumbSize"`, `"showFilenames"`, …). Before adding a key, grep for existing ones so names don't collide or get duplicated.

## Architecture (big picture)

- **Two image origins behind one façade.** Every item is an `ImageItem` whose `ImageOrigin` is either a file URL or a Photos asset. `ImageLoading` hides which one it is for thumbnails, previews, full decodes and metadata. New features must handle both origins. Photos originals only exist on disk after `PhotosMaterializer` exports them to an LRU cache, and Photos items can't be renamed or rotated. The only library writes are in `PhotosEditing`: deletion (macOS confirms, no undo) and the heart, which is a Photos item's Pick, synced both ways. Rejects are stored in defaults (`AssetFlagStore`).
- **`AppModel` (`AppModel.swift`) is the single `@Observable` state hub.** It holds scanning, selection, filtering/sorting/grouping, flags, folder watching, prefetch orchestration and trash/undo. Views read from it and call into it, and most features touch it.
- **Tiered image pipeline.** `ThumbnailCache` quantizes sizes into buckets and serves them from QuickLook with an ImageIO fallback. `FullImageCache` / `DecodeBox` decode to fit the viewport in 512 px steps, and a larger cached decode can serve a smaller request. Its pixels are purgeable (`PurgeableBitmap`): the kernel may discard any photo that no live `NSImage` uses, so a cache lookup can miss at any time. RAW files show their embedded preview until a zoom needs more detail. Both caches share in-flight work; only `ThumbnailCache` cancels a request once no caller is waiting for it. `PhotoCanvas` is the shared detail/fullscreen surface that drives progressive loading and tells `DisplayPrefetcher` what to prefetch around.
- **Persistence locations:** flags are Finder tags (`FinderTags`, in `Flags.swift`), or hearts and defaults for Photos items (`AssetFlagStore`). The content-search index is JSON in Application Support (`ContentIndex.defaultStoreURL`), filled by Vision via `ContentAnalyzer`. Recent folders are security-scoped bookmarks (`RecentFolders`).
- Pure logic, such as grid math, rename patterns, sorting, EXIF date parsing and content queries, is kept testable without UI. Tests that touch the disk use the `TempTree` helper in `KukImgTests.swift`.
