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

    /// A single toolbar item, so all buttons share one glass bubble; in a
    /// `ToolbarItemGroup` the text buttons get bubbles of their own.
    private var controls: some View {
        HStack(spacing: 6) {
            Button { mode = math.apply(.zoomOut, to: mode) } label: {
                Label("Zoom Out", systemImage: "minus.magnifyingglass")
                    .labelStyle(.iconOnly)
                    .frame(width: 26, height: 26)
                    .contentShape(.rect)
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
            .accessibilityLabel("Actual Size")
            .accessibilityValue(label)
            Button { mode = math.apply(.zoomIn, to: mode) } label: {
                Label("Zoom In", systemImage: "plus.magnifyingglass")
                    .labelStyle(.iconOnly)
                    .frame(width: 26, height: 26)
                    .contentShape(.rect)
            }
            .help("Zoom In")
            Button { mode = .fit } label: { Text("Fit") }
                .help("Zoom to Fit")
                .accessibilityLabel("Zoom to Fit")
                .foregroundStyle(mode == .fit ? .secondary : .primary)
                .disabled(mode == .fit)
        }
        // Bordered buttons would draw a bezel each inside the bubble.
        .buttonStyle(.borderless)
        .foregroundStyle(.primary)
        .padding(.horizontal, 6)
    }

    func body(content: Content) -> some View {
        content
            .toolbar {
                // Without the spacers, the bubble would merge with its neighbours.
                ToolbarSpacer(.fixed)
                ToolbarItem { controls }
                ToolbarSpacer(.fixed)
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
