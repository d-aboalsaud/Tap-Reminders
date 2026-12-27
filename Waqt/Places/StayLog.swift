import Foundation

/// Somewhere the user stayed for a while.
struct StayedPlace: Codable, Identifiable, Equatable {
    var id = UUID()
    var latitude: Double
    var longitude: Double
    /// Shop name or address, looked up when the suggestion is shown.
    var name: String?
    var longestStay: TimeInterval
    var totalStay: TimeInterval
    var lastSeen: Date
    /// The user said no: never suggest it again.
    var dismissed = false

    /// "You stayed here for 4 hours"
    var stayText: String {
        let hours = max(1, Int(longestStay / 3600))
        return "You stayed here for \(hours) hour\(hours == 1 ? "" : "s")"
    }
}

/// Which stays are worth suggesting as saved places. Plain data, no location
/// services, so the rules can be tested.
struct StayLog: Codable {
    static let minimumStay: TimeInterval = 3 * 3600
    /// Stays closer together than this are the same place.
    static let samePlaceMeters: Double = 150
    private static let keepFor: TimeInterval = 60 * 86400
    private static let limit = 30

    private(set) var places: [StayedPlace] = []
    /// Where the user is now, until iOS reports that they left.
    private(set) var current: StayedPlace?
    private(set) var currentSince: Date?

    mutating func arrived(latitude: Double, longitude: Double, at date: Date) {
        current = StayedPlace(
            latitude: latitude, longitude: longitude, longestStay: 0, totalStay: 0, lastSeen: date
        )
        currentSince = date
    }

    mutating func left(latitude: Double, longitude: Double, arrival: Date, departure: Date) {
        current = nil
        currentSince = nil
        let stay = departure.timeIntervalSince(arrival)
        guard stay >= Self.minimumStay else { return }
        add(latitude: latitude, longitude: longitude, stay: stay, at: departure)
    }

    /// Longest-stayed places first, leaving out places already saved or dismissed.
    func suggestions(
        now: Date, saved: [(latitude: Double, longitude: Double, radius: Double)]
    ) -> [StayedPlace] {
        var log = self
        if let current, let since = currentSince {
            let stay = now.timeIntervalSince(since)
            if stay >= Self.minimumStay {
                log.add(latitude: current.latitude, longitude: current.longitude, stay: stay, at: now, id: current.id)
            }
        }
        return log.places
            .filter { place in
                !place.dismissed && !saved.contains {
                    Self.meters(place.latitude, place.longitude, $0.latitude, $0.longitude)
                        <= max($0.radius, Self.samePlaceMeters)
                }
            }
            .sorted { $0.totalStay > $1.totalStay }
    }

    mutating func dismiss(_ place: StayedPlace) {
        if let index = index(near: place.latitude, place.longitude) {
            places[index].dismissed = true
        } else {
            var place = place
            place.dismissed = true
            places.append(place)
        }
    }

    private mutating func add(latitude: Double, longitude: Double, stay: TimeInterval, at date: Date, id: UUID = UUID()) {
        if let index = index(near: latitude, longitude) {
            places[index].longestStay = max(places[index].longestStay, stay)
            places[index].totalStay += stay
            places[index].lastSeen = date
        } else {
            places.append(StayedPlace(
                id: id, latitude: latitude, longitude: longitude,
                longestStay: stay, totalStay: stay, lastSeen: date
            ))
        }
        // Forget old stays, but remember every "no".
        places.removeAll { !$0.dismissed && date.timeIntervalSince($0.lastSeen) > Self.keepFor }
        if places.count > Self.limit,
           let oldest = places.indices.filter({ !places[$0].dismissed })
               .min(by: { places[$0].lastSeen < places[$1].lastSeen }) {
            places.remove(at: oldest)
        }
    }

    private func index(near latitude: Double, _ longitude: Double) -> Int? {
        places.firstIndex { Self.meters($0.latitude, $0.longitude, latitude, longitude) <= Self.samePlaceMeters }
    }

    static func meters(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let rad = Double.pi / 180
        let a = pow(sin((lat2 - lat1) * rad / 2), 2)
            + cos(lat1 * rad) * cos(lat2 * rad) * pow(sin((lon2 - lon1) * rad / 2), 2)
        return 2 * 6_371_000 * asin(min(1, sqrt(a)))
    }
}
