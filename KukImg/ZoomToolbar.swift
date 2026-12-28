import SwiftUI

extension View {
    /// Adds the photo zoom controls to the window toolbar. The detail view and
    /// the fullscreen viewer both use it; only one of them is up at a time.
    func zoomToolbar(mode: Binding<ZoomMode>, math: ZoomMath) -> some View {
        modifier(ZoomToolbar(mode: mode, math: math))
    }
}

private struct ZoomToolbar: ViewModifier {
    @Binding var mode: ZoomMode
    let math: ZoomMath

    /// Dimensions behind the zoom label while those of a new photo are still
    /// being read, so the label doesn't blink on every switch.
    @State private var lastPixelSize: CGSize?

    /// Widest usual label; reserves the space so the toolbar never moves.
    private static let widestLabel = String(localized: "Fit · \(8888)%")

    private var label: String {
        ZoomMath(
            containerSize: math.containerSize,
            pixelSize: math.pixelSize ?? lastPixelSize,
            displayScale: math.displayScale
        ).label(for: mode)
    }

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItemGroup {
                    Button { mode = math.apply(.zoomOut, to: mode) } label: {
                        Image(systemName: "minus.magnifyingglass")
                    }
                    .help("Zoom Out")
                    Button { mode = math.apply(.actualSize, to: mode) } label: {
                        // A label that changed its width would shift every other
                        // toolbar item along with it.
                        Text(Self.widestLabel)
                            .hidden()
                            .overlay { Text(label) }
                            .monospacedDigit()
                    }
                    .help("Actual Size")
                    Button { mode = math.apply(.zoomIn, to: mode) } label: {
                        Image(systemName: "plus.magnifyingglass")
                    }
                    .help("Zoom In")
                    Button { mode = .fit } label: { Text("Fit") }
                        .help("Zoom to Fit")
                        .disabled(mode == .fit)
                }
            }
            .task(id: math.pixelSize) {
                if math.pixelSize == nil {
                    // Dimensions that never arrive (an unreadable file) must not
                    // leave the previous photo's percentage up for good.
                    try? await Task.sleep(for: .milliseconds(500))
                    guard !Task.isCancelled else { return }
                }
                lastPixelSize = math.pixelSize
            }
    }
}
