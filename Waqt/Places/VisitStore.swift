import Foundation
import Combine
import CoreLocation

/// Remembers where the user stays, on this iPhone only, to suggest saved
/// places. Off until the user turns it on; turning it off erases everything.
final class VisitStore: ObservableObject {
    static let shared = VisitStore()

    @Published private(set) var log = StayLog()
    @Published private(set) var isEnabled: Bool
    /// Names already looked up, by place id.
    @Published private var names: [UUID: String] = [:]

    private let defaults = UserDefaults.standard
    static let enabledKey = "suggestStayedPlaces"
    private static let logKey = "stayLog"

    private init() {
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        if let data = defaults.data(forKey: Self.logKey),
           let saved = try? JSONDecoder().decode(StayLog.self, from: data) {
            log = saved
        }
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        defaults.set(enabled, forKey: Self.enabledKey)
        if !enabled {
            log = StayLog()
            names = [:]
            defaults.removeObject(forKey: Self.logKey)
        }
        GeofenceManager.shared.updateVisitMonitoring()
    }

    /// iOS reports a visit on arrival (no departure yet) and again on leaving.
    func record(_ visit: CLVisit) {
        guard isEnabled else { return }
        let spot = visit.coordinate
        if visit.departureDate == .distantFuture {
            // Arrival can be unknown; count from now rather than guess.
            let arrival = visit.arrivalDate == .distantPast ? Date.now : visit.arrivalDate
            log.arrived(latitude: spot.latitude, longitude: spot.longitude, at: arrival)
        } else {
            let arrival = visit.arrivalDate == .distantPast ? visit.departureDate : visit.arrivalDate
            log.left(latitude: spot.latitude, longitude: spot.longitude, arrival: arrival, departure: visit.departureDate)
        }
        save()
    }

    func suggestions(excluding places: [SavedPlace]) -> [StayedPlace] {
        guard isEnabled else { return [] }
        let saved = places.map { (latitude: $0.latitude, longitude: $0.longitude, radius: $0.radius) }
        return log.suggestions(now: .now, saved: saved).prefix(3).map { place in
            var place = place
            place.name = names[place.id]
            return place
        }
    }

    func dismiss(_ place: StayedPlace) {
        log.dismiss(place)
        save()
    }

    /// Looks the names up only when suggestions are on screen.
    @MainActor
    func loadNames(for places: [StayedPlace]) async {
        for place in places where names[place.id] == nil {
            let spot = CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)
            let landmark = await PlaceSearch.landmark(at: spot, within: 40)?.name
            let address = landmark == nil ? await PlaceSearch.address(at: spot) : nil
            if let name = landmark ?? address { names[place.id] = name }
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(log) { defaults.set(data, forKey: Self.logKey) }
    }
}
