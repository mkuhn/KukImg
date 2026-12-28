import AppKit
import Darwin

/// Decoded pixels in purgeable memory. While an image made from them is in use
/// they are ordinary memory; the rest of the time they are "volatile": the
/// kernel may discard them, without swapping, as soon as any app needs the RAM.
/// Volatile memory doesn't count towards the app's footprint.
nonisolated final class PurgeableBitmap: @unchecked Sendable {
    let byteCount: Int

    private static let task = task_self_trap()

    private let address: vm_address_t
    private let width: Int
    private let height: Int
    private let bitsPerComponent: Int
    private let bitsPerPixel: Int
    private let bytesPerRow: Int
    private let colorSpace: CGColorSpace
    private let bitmapInfo: CGBitmapInfo

    private let lock = NSLock()
    /// CGImages reading the pixels right now; volatile only at zero.
    private var pins = 0
    /// Handed out again while alive, so repeated lookups return the same object.
    private weak var liveImage: NSImage?

    /// Copies the pixels unchanged. Nil for the rare layouts that can't be
    /// recreated from raw bytes. The memory stays non-volatile until the first
    /// image from `makeImage` is released.
    init?(copying source: CGImage) {
        guard !source.isMask, source.decode == nil,
              let space = source.colorSpace, space.model != .indexed,
              let data = source.dataProvider?.data, let bytes = CFDataGetBytePtr(data)
        else { return nil }
        let size = source.bytesPerRow * source.height
        let lastRow = (source.width * source.bitsPerPixel + 7) / 8
        guard size > 0, CFDataGetLength(data) >= size - source.bytesPerRow + lastRow else { return nil }

        var address: vm_address_t = 0
        guard vm_allocate(Self.task, &address, vm_size_t(size), VM_FLAGS_ANYWHERE | VM_FLAGS_PURGABLE) == KERN_SUCCESS,
              let target = UnsafeMutableRawPointer(bitPattern: address)
        else { return nil }
        memcpy(target, bytes, min(size, CFDataGetLength(data)))

        self.address = address
        byteCount = size
        width = source.width
        height = source.height
        bitsPerComponent = source.bitsPerComponent
        bitsPerPixel = source.bitsPerPixel
        bytesPerRow = source.bytesPerRow
        colorSpace = space
        bitmapInfo = source.bitmapInfo
    }

    deinit {
        // Images retain the bitmap, so nothing can be reading it any more.
        vm_deallocate(Self.task, address, vm_size_t(byteCount))
    }

    /// An image of the pixels, which stay in memory for as long as it lives.
    /// Nil once the kernel has discarded them.
    func makeImage() -> NSImage? {
        lock.lock()
        if let liveImage {
            lock.unlock()
            return liveImage
        }
        if pins == 0, setState(VM_PURGABLE_NONVOLATILE) == VM_PURGABLE_EMPTY {
            // Keep it marked as empty: the pages would read as zeros.
            _ = setState(VM_PURGABLE_EMPTY)
            lock.unlock()
            return nil
        }
        pins += 1
        lock.unlock()

        let retained = Unmanaged.passRetained(self)
        guard let provider = CGDataProvider(
            dataInfo: retained.toOpaque(),
            data: UnsafeRawPointer(bitPattern: address)!,
            size: byteCount,
            releaseData: { info, _, _ in
                let bitmap = Unmanaged<PurgeableBitmap>.fromOpaque(info!).takeRetainedValue()
                bitmap.unpin()
            }
        ) else {
            unpin()
            retained.release()
            return nil
        }
        guard let cg = CGImage(
            width: width, height: height,
            bitsPerComponent: bitsPerComponent, bitsPerPixel: bitsPerPixel, bytesPerRow: bytesPerRow,
            space: colorSpace, bitmapInfo: bitmapInfo, provider: provider,
            decode: nil, shouldInterpolate: true, intent: .defaultIntent
        ) else { return nil }
        let image = NSImage(cgImage: cg, size: CGSize(width: width, height: height))
        lock.withLock { liveImage = image }
        return image
    }

    /// False once the kernel has discarded the pixels.
    var isIntact: Bool {
        var state: Int32 = 0
        guard vm_purgable_control(Self.task, address, VM_PURGABLE_GET_STATE, &state) == KERN_SUCCESS else { return false }
        return state & VM_PURGABLE_STATE_MASK != VM_PURGABLE_EMPTY
    }

    /// Does what the kernel does under memory pressure. Only for tests; no
    /// effect while an image is in use.
    func discardForTesting() {
        lock.withLock { if pins == 0 { _ = setState(VM_PURGABLE_EMPTY) } }
    }

    private func unpin() {
        lock.withLock {
            pins -= 1
            if pins == 0 { _ = setState(VM_PURGABLE_VOLATILE) }
        }
    }

    /// Returns the previous state.
    private func setState(_ new: Int32) -> Int32 {
        var state = new
        guard vm_purgable_control(Self.task, address, VM_PURGABLE_SET_STATE, &state) == KERN_SUCCESS else {
            return VM_PURGABLE_EMPTY
        }
        return state & VM_PURGABLE_STATE_MASK
    }
}
