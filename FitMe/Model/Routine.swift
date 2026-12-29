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
    /// When its exercises were last saved: their weights hold until a lift is done after this.
    var savedAt: Date?
    /// The exercises in order, as `[WorkoutItem]` JSON.
    var itemsData: Data

    init(id: UUID = UUID(), name: String, items: [WorkoutItem], minutes: Int = 45, madeBy: String = "you",
         createdAt: Date = .now) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.madeByRaw = madeBy
        self.plannedMinutes = minutes
        self.itemsData = (try? JSONEncoder().encode(items)) ?? Data("[]".utf8)
    }

    var items: [WorkoutItem] {
        get { (try? JSONDecoder().decode([WorkoutItem].self, from: itemsData)) ?? [] }
        set { itemsData = (try? JSONEncoder().encode(newValue)) ?? Data("[]".utf8) }
    }

    /// "3 lifts · 9 sets · 60 min", counted like the coach's card: working sets of the lifts.
    func countLine(_ placed: [WorkoutItem]) -> String {
        let lifts = placed.filter { $0.block == .main }
        guard !lifts.isEmpty else { return "\(plannedMinutes) min" }
        let sets = lifts.reduce(0) { $0 + $1.working.count }
        return "\(lifts.count) lift\(lifts.count == 1 ? "" : "s") · \(sets) set\(sets == 1 ? "" : "s") · \(plannedMinutes) min"
    }

    var setCount: Int { items.reduce(0) { $0 + $1.working.count } }
}
