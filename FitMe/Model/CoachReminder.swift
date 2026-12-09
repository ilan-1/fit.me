import Foundation
import SwiftData

/// A note the coach was asked to keep for a later day ("Remind me Friday").
@Model
final class CoachReminder {
    @Attribute(.unique) var id: UUID
    /// Start of the local day it is for.
    var day: Date
    var text: String
    var createdAt: Date
    var isDone: Bool

    init(id: UUID = UUID(), day: Date, text: String, createdAt: Date = .now) {
        self.id = id
        self.day = Calendar.current.startOfDay(for: day)
        self.text = text
        self.createdAt = createdAt
        self.isDone = false
    }
}
