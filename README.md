<div align="center">

<img src="docs/icon.png" width="128" alt="Kuk icon">

# Kuk

**A fast, native macOS image viewer built with SwiftUI.**

Designed for flipping through large folders of photos with zero friction — thumbnails come from the system QuickLook cache, everything decodes off the main thread, and stale work is cancelled the moment you move on.

[![Latest release](https://img.shields.io/github/v/release/mirasvarc/KukImg?label=release)](https://github.com/mirasvarc/KukImg/releases)
[![Platform](https://img.shields.io/badge/platform-macOS%2026%2B-blue)](#requirements)
[![License](https://img.shields.io/github/license/mirasvarc/KukImg)](LICENSE)

[Features](#features) · [Shortcuts](#keyboard-shortcuts) · [Installation](#installation) · [Building](#building)

</div>

<!-- Add a screenshot: docs/screenshot.png -->

## Features

- **Fast grid browsing** — lazy grid with quantized thumbnail sizes, adjustable via a slider in the window toolbar above the grid, next to the sort menu, the Select button and the flag filter; thumbnails are served from a memory cache backed by QuickLook (the same cache Finder uses) with an ImageIO fallback
- **Instant navigation** — photos are decoded at the size of the viewer (not their native resolution), the photos around the current one are decoded ahead of time in both directions (those taken close together first), a photo already in memory appears without any delay, the previous photo stays up until the next one is ready (no blank flash), and queued prefetches that are no longer nearby are dropped, so browsing stays smooth even in folders with thousands of images. In macOS Low Data Mode, photos are not downloaded from iCloud ahead of time. Holding an arrow key moves from photo to photo, each one fully drawn before the next, and stops the moment the key is released
- **RAW friendly** — camera RAW files are shown from their embedded full-size preview while browsing; the raw data is only developed when you zoom in past it
- **Detail view** — fit-to-window by default, pinch to zoom, double-click to toggle fit ↔ 100 %, zoom shortcuts (⌘+/⌘−/⌘1/⌘0), zoom level and position kept when moving to another photo, progressive loading (instant preview → viewer-size decode → full native decode only when zoom needs it), animated GIF, APNG and WebP playback, EXIF orientation handled correctly
- **Apple Photos library** — browse All Photos, Favorites, Recents and your albums straight from the sidebar; photos are rendered by PhotoKit at screen size, edits made in Photos are shown, the album updates when the library changes, and originals are exported to a size-capped cache only for sharing, converting or deep zoom
- **Fullscreen mode** — distraction-free viewing below the window toolbar, which keeps the zoom controls at hand, with a slideshow (adjustable interval, optional loop, neighbors preloaded, cursor auto-hidden)
- **Culling** — flag images as Pick (P) or Reject (X), clear with U; the flag of the current photo always shows in fullscreen, even when the controls hide; filter the grid with the picked / unflagged / rejected buttons above it (any combination, remembered across launches; none shows all images), copy or move all picked images to a folder (in the background, with progress), send all rejected to Trash, or have the ones rejected since Kuk was opened moved there when it quits (off by default, in Settings). Flags are saved as green "Pick" and red "Reject" Finder tags, so they survive quitting, travel with the files and are searchable in Finder and Spotlight. For Photos items a Pick is the heart (Favorite), synced both ways with Photos on all your devices; their Rejects are kept inside Kuk
- **Multi-selection** — ⇧/⌘-click, ⌘A, or an iPhone-style Selection Mode (⇧⌘S) with checkboxes; share, convert, copy, trash and rename act on the whole selection
- **Convert** (⇧⌘E) — batch conversion to PNG, JPEG, HEIC, TIFF, WebP, GIF or BMP with adjustable quality
- **Rename** (⌘⌥R) — single rename or batch rename with a numbered pattern (`Trip-###` → Trip-001, Trip-002, …)
- **Edit In** — open the selected images in Photomator, Pixelmator Pro, Photoshop, Affinity and other common editors found on the Mac, or in any app added by hand; edits go straight into the file. Items of the Photos library are shown in Photos instead, as edits to an exported copy would not reach the library
- **Rotate** (⌘L/⌘R) — lossless rotation via the EXIF orientation tag
- **Metadata panel** — dimensions, camera, lens, ISO, shutter, aperture, focal length, GPS from EXIF with a small map of where the photo was taken (tiles come from Apple's servers) and an Open in Maps link
- **Filter & sort** — live filename filter, eight sort orders (including Date Taken from EXIF), optional recursive folder scan with per-folder grouped sections, optional filename labels under thumbnails
- **Content search** (opt-in in Settings) — finds images by what's in them, using English words ("dog", "beach", "dog beach") or text visible in the photo (receipts, signs, screenshots); searches the current folder or everywhere (all open folders and the Photos library). Images are analyzed on this Mac with Apple's Vision framework and the index is kept on disk, so only new or changed images are processed again
- **Live folder watching** — files added or removed in Finder show up automatically
- **Finder integration** — drag & drop a folder (or a single image) in, drag images out, reveal in Finder, copy (file + bitmap), Open With menu, move to Trash with Undo (Photos items go to Recently Deleted after macOS asks for confirmation, and are restored in Photos)
- **Open With** — registers as a viewer for images and folders, so it appears in Finder's Open With menu and can be set as the default image viewer (Get Info → Open with → Change All…)
- **Folder tree** — sidebar shows each open folder as a lazily loaded tree of its subfolders with per-folder image counts (optionally including all subfolders); multiple folders can be open at once (Add Folder… button, multi-select in the open panel) and closed individually
- **Folder navigation** — jump to the next or previous folder that contains images (⌥⌘↓ / ⌥⌘↑) and to the enclosing folder (⌘↑) straight from the keyboard, also in fullscreen; the sidebar follows along; optionally, subfolders and a “..” tile show up as tiles at the top of the grid and open with a double-click or Return
- **Settings** (⌘,) — startup, browsing (filenames, subfolders, folders in the grid), sidebar (hide empty folders, count images in subfolders too), content search, viewer, culling and slideshow options, plus app info and update check
- **Recent folders** — sidebar and File → Open Recent, restored across launches via bookmarks that follow moved or renamed folders; individual entries removable from the sidebar; the last shown folder or Photos album is reopened at launch (can be turned off in Settings)
- **Localized** — English and Czech
- **Automatic updates** — new versions are offered and installed in-app via [Sparkle](https://sparkle-project.org)

## Keyboard shortcuts

| Key | Action |
|---|---|
| ← → ↑ ↓ | Move selection (grid: by row/column); hold to keep moving |
| Home / End | First / last image |
| Page Up / Page Down | Move by one screen of rows (fullscreen: previous / next image) |
| ⌥⌘↓ / ⌥⌘↑ | Next / previous folder with images |
| ⌘↑ | Enclosing folder |
| Return / Space | Open fullscreen (on a folder tile: open the folder) |
| Esc | Leave fullscreen / collapse selection / close the open photo |
| Space (fullscreen) | Toggle slideshow |
| P / X / U | Pick / Reject / Clear flag |
| ⌫, ⌘⌫ | Move to Trash |
| ⌘Z | Undo Move to Trash |
| ⌘+ / ⌘− | Zoom in / out |
| ⌘1 / ⌘0 | Actual size / Zoom to fit |
| ⌘O | Open folder |
| ⌘A | Select all |
| ⇧⌘S | Selection Mode |
| ⌘⌥S | Share |
| ⇧⌘E | Convert… |
| ⌘L / ⌘R | Rotate left / right |
| ⌘⌥R | Rename… |
| ⇧⌘C | Copy image |
| ⇧⌘R | Show in Finder |

## Installation

Download the latest `Kuk-v*.zip` from [Releases](https://github.com/mirasvarc/KukImg/releases), unzip, and move `Kuk.app` to `/Applications`.

> **Note:** the app is not notarized. On first launch macOS will refuse to open it — go to System Settings → Privacy & Security and click **Open Anyway**. This is needed only once; automatic updates install without it.

Or with Homebrew:

```bash
brew tap mirasvarc/tap
brew install --cask kuk
```

(The cask removes the quarantine flag automatically, so the app starts without Gatekeeper prompts.)

## Requirements

- macOS 26 (Tahoe) or later
- Xcode 26 or later to build

## Building

```bash
git clone https://github.com/mirasvarc/KukImg.git
cd KukImg
open KukImg.xcodeproj
```

Build and run the `KukImg` scheme (⌘R). The only dependency is [Sparkle](https://sparkle-project.org) (automatic updates), resolved automatically via Swift Package Manager; everything else uses system frameworks (SwiftUI, AppKit, QuickLookThumbnailing, ImageIO, PhotoKit, Vision).

## Architecture notes

- `AppModel` — single `@Observable` model: folder scanning, selection & multi-selection, filtering and search, sorting, grouping, folder tiles, culling flags, folder watching, prefetch orchestration, trash with undo
- `PhotosLibraryModel` / `PhotosMaterializer` — Photos albums as lightweight items; originals are exported to an LRU-trimmed cache only when something needs a real file
- `ImageLoading` — one façade over both origins (files and Photos assets) for thumbnails, previews, full decodes and metadata
- `ThumbnailCache` — one actor for thumbnails of files (QuickLook, ImageIO fallback) and Photos assets (PhotoKit); when QuickLook stops answering, `QuickLookHealth` sends files straight to ImageIO and retries QuickLook once a minute; requests are quantized into size buckets, concurrent requests for the same thumbnail share one generation, and a generation is cancelled once nobody waits for it. Keeps grid thumbnails in up to 1/32 of the RAM (256 MB to 1 GB); grid cells show a cached one without a placeholder
- `FullImageCache` / `DecodeBox` — decodes fitted into the viewport, rounded up in 512 px steps (a bigger cached decode serves a smaller request), RAW embedded previews, shared in-flight decodes. Keeps up to half of the RAM, least recently used out first; native decodes for zoom are kept apart (two at most)
- `PurgeableBitmap` — the cache's pixels in purgeable memory: while no image uses them, macOS can discard them, without swapping, when any app needs the RAM. A discarded photo is simply decoded again
- `DisplayPrefetcher` / `PrefetchPlan` — decodes photos around the current one, up to a quarter of the RAM: first the direct neighbours and the photos one grid row up and down, i.e. all that an arrow key can lead to, then both directions equally, but the rest of a sequence before photos across a gap in time. The closest are held in regular memory (an eighth of the RAM; 768 MB under memory pressure or in the background; only what an arrow key leads to when it is critical), because macOS discards volatile memory at once under pressure. Prefetching stops at that core under pressure and for a minute after macOS reclaimed cached photos. Up to four photos are decoded at once, fewer on Macs with few cores
- `FolderNavigator` — depth-first walk of the open folder trees for next/previous folder
- `ContentIndex` / `ContentAnalyzer` — content search: an actor queues images for Vision (classification, plus text recognition when a quick detector finds text), keeps the results in a JSON index in Application Support and answers queries; the displayed folder is indexed first, unchanged images are never analyzed twice
- `FinderTags` / `AssetFlagStore` — culling flags persisted as coloured Finder tags; for Photos items a pick is the asset's heart and a reject is kept in the app's defaults
- `EditorApps` / `EditorCatalog` — the "Edit In" menu: well-known editors are matched by bundle identifier among the installed apps, added ones are kept in the defaults; a Photos item is shown in Photos through its script command, which needs the Automation permission
- `SessionRejects` / `QuitGate` — trash on quit: remembers what the user rejected since the launch (in memory only), and before trashing it checks each flag again on disk or in the asset store. Quitting waits for that, and for the confirmation macOS shows for Photos items; the app quits whatever the outcome
- `PhotosEditing` — the only writes to the Photos library: hearts and deletion. `PhotosAssetVersions` keeps an asset's URL (and so its cached images) stable when Kuk changes its heart
- `MetadataCache` — deduplicated EXIF reads shared by the status bar and info panel
- `PhotoCanvas` — shared image surface of the detail and fullscreen views: progressive loading, gapless switching (synchronous cache lookups; the old photo is replaced in one step), a debounce only while photos follow each other quickly (`SkimDetector`), zoom & pan (NSScrollView-backed), both kept from photo to photo (`PanPosition`)
- `ZoomToolbar` — the zoom buttons and percentage as one item (one glass bubble) in the window toolbar, shared by the detail and fullscreen views
- Toolbar sections — `ContentView` attaches the controls of the thumbnail list to the grid column and the actions on the current photo to the detail column, so each sits above its column; the fullscreen viewer leaves the grid's out
- `HeldKeyStepper` — paces a held arrow key: a key repeat counts only once `PhotoCanvas` has fully shown the current photo and while the key is still down; other repeats are dropped, never queued
- All decoding runs off the main thread. Thumbnail work is cancelled once nobody waits for it; a display-size decode that has started finishes and is cached

## License

[MIT](LICENSE)
