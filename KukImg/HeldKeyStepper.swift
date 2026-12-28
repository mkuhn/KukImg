import AppKit
import SwiftUI

/// Paces a held arrow key by the photos themselves: a key repeat moves on only
/// once the current photo is fully shown and while the key is still down. All
/// other repeats are dropped, so nothing keeps moving after the key is released.
@MainActor
final class HeldKeyStepper {
    /// The photo the canvas has finished loading; nil while it is loading one.
    var shownItem: ImageItem?
    /// Whether the last move came from a held key. Such a move waits for its
    /// photo, so the photo is decoded without the debounce meant for skimming.
    private(set) var isHolding = false
    /// Canvases on screen (briefly two while fullscreen opens or closes).
    /// Without one there is no photo to wait for.
    private var canvasCount = 0
    var hasCanvas: Bool { canvasCount > 0 }

    func canvasAppeared() { canvasCount += 1 }
    func canvasDisappeared() { canvasCount -= 1 }

    /// Whether a key press should move the selection away from `current`.
    func shouldStep(isRepeat: Bool, from current: ImageItem?, isKeyDown: Bool) -> Bool {
        guard isRepeat else {
            isHolding = false
            return true
        }
        guard isKeyDown, current == nil || canvasCount == 0 || shownItem == current else { return false }
        isHolding = true
        return true
    }

    func shouldStep(for press: KeyPress, from current: ImageItem?) -> Bool {
        shouldStep(
            isRepeat: press.phase == .repeat,
            from: current,
            isKeyDown: Self.isCurrentKeyDown
        )
    }

    /// Whether the key of the event being handled is physically down right now.
    /// Repeats that piled up while the main thread was busy can arrive after
    /// the key was released.
    private static var isCurrentKeyDown: Bool {
        guard let event = NSApp.currentEvent, event.type == .keyDown else { return true }
        return CGEventSource.keyState(.combinedSessionState, key: event.keyCode)
    }
}
