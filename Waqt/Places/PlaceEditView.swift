import SwiftUI
import SwiftData

/// Adds a saved place, or edits an existing one, on the full-screen map.
struct PlaceEditView: View {
    @Environment(\.modelContext) private var context

    let place: SavedPlace?
    /// Starting point for a new place, from a "you stayed here" suggestion.
    var suggestion: PickedSpot? = nil

    var body: some View {
        PlacePickerScreen(
            start: place.map { PickedSpot(name: $0.name, coordinate: $0.coordinate, radius: $0.radius, emoji: $0.emoji) } ?? suggestion,
            nameRequired: true,
            onSave: save
        )
    }

    private func save(_ spot: PickedSpot) {
        if let place {
            place.name = spot.name
            place.latitude = spot.coordinate.latitude
            place.longitude = spot.coordinate.longitude
            place.radius = spot.radius
            place.emoji = spot.emoji
        } else {
            context.insert(SavedPlace(
                name: spot.name,
                latitude: spot.coordinate.latitude,
                longitude: spot.coordinate.longitude,
                radius: spot.radius,
                emoji: spot.emoji
            ))
        }
        try? context.save()
    }
}
