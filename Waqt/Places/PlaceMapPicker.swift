import SwiftUI
import MapKit

/// Form rows for choosing a spot: search by name or address (Apple Maps), tap
/// the map, then pick how big the area is. Shared by saved places and one-off pins.
struct PlaceMapPicker: View {
    @Binding var pin: CLLocationCoordinate2D?
    @Binding var radius: Double
    @Binding var cameraPosition: MapCameraPosition
    var markerName: String
    /// Name of the chosen search result, or nil when the map was tapped instead.
    var onPick: (String?) -> Void = { _ in }

    @State private var query = ""
    @State private var results: [MKMapItem] = []
    @State private var searchFailed = false
    /// The area on screen, so nearby matches come first.
    @State private var visibleRegion: MKCoordinateRegion?

    var body: some View {
        searchRows

        MapReader { proxy in
            Map(position: $cameraPosition) {
                if let pin {
                    Marker(markerName, coordinate: pin)
                    MapCircle(center: pin, radius: radius)
                        .foregroundStyle(.blue.opacity(0.15))
                        .stroke(.blue, lineWidth: 1)
                }
            }
            .frame(height: 280)
            .onMapCameraChange { visibleRegion = $0.region }
            .onTapGesture { screenPoint in
                if let coord = proxy.convert(screenPoint, from: .local) {
                    pin = coord
                    onPick(nil)
                }
            }
        }
        .listRowInsets(EdgeInsets())

        radiusRow
    }

    // MARK: - Search

    @ViewBuilder
    private var searchRows: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search a place or address", text: $query)
                .autocorrectionDisabled()
                .accessibilityIdentifier("placeSearchField")
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Clear search")
            }
        }
        // Restarts on every keystroke; the pause keeps it to one search per word.
        .task(id: query) { await search() }

        ForEach(results, id: \.self) { item in
            Button {
                choose(item)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name ?? "Place").foregroundStyle(Color.primary)
                    if let address = item.placemark.title {
                        Text(address)
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }

        if searchFailed {
            Text("Nothing found. Try another name, or tap the map.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchFailed = false
        guard text.count >= 2 else {
            results = []
            return
        }
        do { try await Task.sleep(for: .milliseconds(400)) } catch { return }

        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        if let visibleRegion { request.region = visibleRegion }
        let response = try? await MKLocalSearch(request: request).start()
        // A newer keystroke replaced this search while it was running.
        guard !Task.isCancelled else { return }
        results = Array((response?.mapItems ?? []).prefix(5))
        searchFailed = results.isEmpty
    }

    private func choose(_ item: MKMapItem) {
        let coordinate = item.placemark.coordinate
        pin = coordinate
        cameraPosition = .region(MKCoordinateRegion(
            center: coordinate,
            latitudinalMeters: max(radius * 6, 1000),
            longitudinalMeters: max(radius * 6, 1000)
        ))
        onPick(item.name)
        query = ""
        results = []
    }

    // MARK: - Radius

    private static let presets: [(label: String, icon: String, meters: Double)] = [
        ("House", "house.fill", 150),
        ("Mall", "bag.fill", 500),
        ("Airport", "airplane", 900),
    ]

    private var radiusRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("How big is it? \(Int(radius)) m").font(.callout)
            HStack(spacing: 8) {
                ForEach(Self.presets, id: \.label) { preset in
                    let selected = radius == preset.meters
                    Button {
                        radius = preset.meters
                    } label: {
                        Label(preset.label, systemImage: preset.icon)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity)
                    }
                    // Not the default style: in a Form that makes the whole row one button.
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .tint(selected ? Color.tapBlue : Color.secondary)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            Slider(value: $radius, in: 50...1000, step: 25)
                .accessibilityLabel("Radius in meters")
        }
    }
}
