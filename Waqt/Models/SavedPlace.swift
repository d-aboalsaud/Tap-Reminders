import Foundation
import SwiftData
import CoreLocation

@Model
final class SavedPlace {
    @Attribute(.unique) var id: UUID
    var name: String
    var latitude: Double
    var longitude: Double
    var radius: Double
    /// Picked by the user. Nil means `icon` goes by the name. Optional, so
    /// places saved before 1.1.0 still open.
    var emoji: String?

    init(id: UUID = UUID(), name: String, latitude: Double, longitude: Double, radius: Double = 150, emoji: String? = nil) {
        self.id = id
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.radius = radius
        self.emoji = emoji
    }

    var icon: String { emoji ?? Self.suggestedEmoji(for: name) }

    /// There is no dumbbell emoji without a person, so this is Apple's symbol.
    /// Show icons with `PlaceIcon`, which draws both kinds.
    static let dumbbell = "dumbbell.fill"

    /// Things and animals only: no faces and no people.
    static let emojiChoices = [
        "🏠", "🏢", "🕌", "🏫", "🏥", "💊", "🛒", "🛍️",
        "☕", "🍔", "🍕", "🥖", "⛽", "🚗", "🚉", "✈️",
        "🏨", "🏦", "🏖️", "🌳", "🌴", "⛺", dumbbell, "🏆", "⚽",
        "📚", "🎮", "🎬", "✂️", "🐴", "🐱", "🐶", "🐪",
        "🦁", "🐦", "⭐", "❤️", "🎁", "🔑", "📦", "📍",
    ]

    /// First match wins, so general words like "shop" come last.
    private static let emojiWords: [(emoji: String, words: Set<String>)] = [
        ("🏠", ["home", "house", "apartment", "flat", "villa", "بيت", "منزل"]),
        ("🏢", ["work", "office", "job", "company", "عمل", "مكتب"]),
        ("🕌", ["mosque", "masjid", "masjed", "مسجد", "جامع"]),
        ("🏫", ["school", "university", "college", "campus", "class", "مدرسة", "جامعة"]),
        ("🏥", ["hospital", "clinic", "doctor", "dentist", "مستشفى"]),
        ("💊", ["pharmacy", "صيدلية"]),
        ("🛒", ["supermarket", "grocery", "groceries"]),
        ("🛍️", ["mall"]),
        ("☕", ["cafe", "café", "coffee", "starbucks", "مقهى"]),
        ("🍔", ["restaurant", "burger", "مطعم"]),
        ("🍕", ["pizza"]),
        ("🥖", ["bakery"]),
        ("⛽", ["gas", "petrol", "fuel"]),
        ("🚗", ["parking", "garage", "car"]),
        ("🚉", ["train", "metro", "station"]),
        ("✈️", ["airport"]),
        ("🏨", ["hotel"]),
        ("🏦", ["bank"]),
        ("🏖️", ["beach"]),
        ("🌳", ["park", "garden"]),
        (dumbbell, ["gym", "fitness"]),
        ("⚽", ["stadium", "football", "soccer"]),
        ("📚", ["library", "bookstore"]),
        ("🎬", ["cinema"]),
        ("✂️", ["barber", "salon"]),
        ("🛒", ["market", "store", "shop"]),
    ]

    static func suggestedEmoji(for name: String) -> String {
        let words = Set(name.lowercased().split { !$0.isLetter }.map { word in
            // Arabic "the" is part of the word: المسجد is مسجد.
            word.hasPrefix("ال") ? String(word.dropFirst(2)) : String(word)
        })
        return emojiWords.first { !$0.words.isDisjoint(with: words) }?.emoji ?? "📍"
    }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}
