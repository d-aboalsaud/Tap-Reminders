import Foundation
import Combine
import MapKit

/// Suggestions while typing, from Apple Maps.
final class PlaceSearch: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published private(set) var suggestions: [MKLocalSearchCompletion] = []

    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest, .query]
    }

    /// `region` is the area on screen, so nearby matches come first.
    func suggest(for text: String, near region: MKCoordinateRegion?) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            completer.cancel()
            suggestions = []
            return
        }
        if let region { completer.region = region }
        completer.queryFragment = trimmed
    }

    // Both are called on the main thread, where the completer was created.
    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        suggestions = Array(completer.results.prefix(8))
    }

    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        suggestions = []
    }

    // MARK: - One-off lookups

    static func places(for suggestion: MKLocalSearchCompletion) async -> [MKMapItem] {
        await places(MKLocalSearch.Request(completion: suggestion))
    }

    /// The one result with the suggestion's name and address. Nil for
    /// suggestions like "Coffee, Search Nearby", which mean several places.
    static func exactMatch(for suggestion: MKLocalSearchCompletion, in items: [MKMapItem]) -> MKMapItem? {
        let street = suggestion.subtitle.split(separator: ",").first.map(String.init) ?? ""
        guard !street.isEmpty else { return nil }
        let matches = items.filter { item in
            item.name?.localizedCaseInsensitiveCompare(suggestion.title) == .orderedSame
                && item.placemark.title?.localizedCaseInsensitiveContains(street) == true
        }
        return matches.count == 1 ? matches[0] : nil
    }

    static func places(matching text: String, near region: MKCoordinateRegion?) async -> [MKMapItem] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        if let region { request.region = region }
        return await places(request)
    }

    private static func places(_ request: MKLocalSearch.Request) async -> [MKMapItem] {
        let response = try? await MKLocalSearch(request: request).start()
        return Array((response?.mapItems ?? []).prefix(15))
    }

    /// The shop, mosque, office… at a tapped spot, or nil when nothing is that close.
    static func landmark(at coordinate: CLLocationCoordinate2D, within meters: Double) async -> MKMapItem? {
        let request = MKLocalPointsOfInterestRequest(center: coordinate, radius: meters)
        let items = (try? await MKLocalSearch(request: request).start())?.mapItems ?? []
        let tapped = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        func distance(_ item: MKMapItem) -> Double {
            let c = item.placemark.coordinate
            return tapped.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude))
        }
        return items.filter { distance($0) <= meters }.min { distance($0) < distance($1) }
    }

    /// Where the phone is now, or nil when iOS can't say well enough within a
    /// few seconds. A rough or old position would save the wrong spot; `accuracy`
    /// can be looser when it only moves the map.
    static func currentLocation(accuracy: Double = 100) async -> CLLocation? {
        await withTaskGroup(of: CLLocation?.self) { group in
            group.addTask {
                do {
                    for try await update in CLLocationUpdate.liveUpdates() {
                        if let here = update.location,
                           (0...accuracy).contains(here.horizontalAccuracy),
                           here.timestamp.timeIntervalSinceNow > -60 { return here }
                    }
                } catch {}
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(8))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    static func address(at coordinate: CLLocationCoordinate2D) async -> String? {
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let placemark = (try? await CLGeocoder().reverseGeocodeLocation(location))?.first
        let parts = [placemark?.name, placemark?.locality].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}
