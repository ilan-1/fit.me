import Foundation
import SwiftData

/// A saved workout to reuse: made by the user in the builder, saved from a finished workout, or
/// saved from a session the coach planned. Scheduling copies it into a planned session.
@Model
final class Routine {
    @Attribute(.unique) var id: UUID
    var name: String
    var createdAt: Date
    /// "you" or "coach".
    var madeByRaw: String
    var timesUsed: Int = 0
    var lastUsedAt: Date?
    var plannedMinutes: Int = 45
    /// The exercises in order, as `[WorkoutDraftItem]` JSON.
    var itemsData: Data

    init(id: UUID = UUID(), name: String, items: [WorkoutDraftItem], minutes: Int = 45, madeBy: String = "you",
         createdAt: Date = .now) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.madeByRaw = madeBy
        self.plannedMinutes = minutes
        self.itemsData = (try? JSONEncoder().encode(items)) ?? Data("[]".utf8)
    }

    var items: [WorkoutDraftItem] {
        get { (try? JSONDecoder().decode([WorkoutDraftItem].self, from: itemsData)) ?? [] }
        set { itemsData = (try? JSONEncoder().encode(newValue)) ?? Data("[]".utf8) }
    }

    var setCount: Int { items.reduce(0) { $0 + $1.sets.filter { !$0.isWarmUp }.count } }
}
