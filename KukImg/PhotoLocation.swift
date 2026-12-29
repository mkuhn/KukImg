import SwiftUI
import MapKit
import CoreLocation

/// Validated map coordinate of a photo. Pure, so it can be tested without UI.
nonisolated enum PhotoLocation {
    /// The coordinate to show on a map, or nil when the values are not usable:
    /// non-finite, out of range, or exactly 0,0 (the "Null Island" many
    /// cameras and importers write for a missing fix).
    static func mapCoordinate(latitude: Double?, longitude: Double?) -> CLLocationCoordinate2D? {
        guard let latitude, let longitude,
              latitude.isFinite, longitude.isFinite,
              (-90...90).contains(latitude), (-180...180).contains(longitude),
              !(latitude == 0 && longitude == 0) else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

/// A small, non-interactive map for the info panel. Not interactive on
/// purpose: scrolling the panel must not zoom the map, and the map must never
/// take focus from photo navigation. Clicking opens the place in Maps.
struct LocationMap: View {
    let coordinate: CLLocationCoordinate2D
    let onOpen: () -> Void
    @State private var position: MapCameraPosition

    /// Camera distance in metres: roughly a city neighbourhood.
    private static let distance: CLLocationDistance = 6000

    init(coordinate: CLLocationCoordinate2D, onOpen: @escaping () -> Void) {
        self.coordinate = coordinate
        self.onOpen = onOpen
        _position = State(initialValue: Self.camera(at: coordinate))
    }

    private static func camera(at coordinate: CLLocationCoordinate2D) -> MapCameraPosition {
        .camera(MapCamera(centerCoordinate: coordinate, distance: distance))
    }

    var body: some View {
        Map(position: $position, interactionModes: []) {
            Marker("", coordinate: coordinate)
        }
        .allowsHitTesting(false)
        .frame(height: 170)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            // The map ignores the pointer, so scrolls reach the panel.
            Color.clear.contentShape(Rectangle()).onTapGesture(perform: onOpen)
        )
        .help("Open in Maps")
        .accessibilityElement()
        .accessibilityLabel("Map of where the photo was taken")
        .accessibilityAddTraits(.isButton)
        // One map view serves every photo; the camera follows the coordinate.
        .onChange(of: coordinate.latitude) { _, _ in position = Self.camera(at: coordinate) }
        .onChange(of: coordinate.longitude) { _, _ in position = Self.camera(at: coordinate) }
    }
}
