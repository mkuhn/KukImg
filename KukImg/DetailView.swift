import SwiftUI
import AppKit

struct DetailView: View {
    let item: ImageItem
    @Environment(AppModel.self) private var model
    @Environment(\.displayScale) private var scale

    @State private var zoomMode: ZoomMode = .fit
    @State private var pixelSize: CGSize?
    @State private var containerSize: CGSize = .zero
    /// Dimensions behind the zoom label while those of a new photo are still
    /// being read, so the label doesn't blink on every switch.
    @State private var lastPixelSize: CGSize?

    /// Widest usual label; reserves the space so the toolbar never moves.
    private static let widestZoomLabel = String(localized: "Fit · \(8888)%")

    private var math: ZoomMath {
        ZoomMath(containerSize: containerSize, pixelSize: pixelSize, displayScale: scale)
    }

    private var zoomLabel: String {
        ZoomMath(
            containerSize: containerSize,
            pixelSize: pixelSize ?? lastPixelSize,
            displayScale: scale
        ).label(for: zoomMode)
    }

    var body: some View {
        HStack(spacing: 0) {
            PhotoCanvas(
                item: item,
                zoomMode: $zoomMode,
                pixelSize: $pixelSize,
                backgroundColor: .windowBackgroundColor
            )
            .onGeometryChange(for: CGSize.self) { $0.size } action: { containerSize = $0 }

            if model.showInfoPanel {
                Divider()
                InfoPanel(item: item)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.showInfoPanel)
        .toolbar {
            ToolbarItemGroup {
                Button { zoomMode = math.apply(.zoomOut, to: zoomMode) } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                Button { zoomMode = math.apply(.actualSize, to: zoomMode) } label: {
                    // A label that changed its width would shift every other
                    // toolbar item along with it.
                    Text(Self.widestZoomLabel)
                        .hidden()
                        .overlay { Text(zoomLabel) }
                        .monospacedDigit()
                }
                Button { zoomMode = math.apply(.zoomIn, to: zoomMode) } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
                Button { zoomMode = .fit } label: { Text("Fit") }
                    .disabled(zoomMode == .fit)
            }
        }
        .navigationTitle(item.name)
        .task(id: pixelSize) {
            if pixelSize == nil {
                // Dimensions that never arrive (an unreadable file) must not
                // leave the previous photo's percentage up for good.
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
            }
            lastPixelSize = pixelSize
        }
        .onChange(of: model.zoomRequest) { _, request in
            // The fullscreen viewer consumes zoom commands while it is up.
            guard let request, !model.isFullscreen else { return }
            zoomMode = math.apply(request.command, to: zoomMode)
        }
    }
}
