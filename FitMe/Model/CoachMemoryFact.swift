import Foundation
import SwiftData

/// A lasting fact the coach remembers about the user ("left shoulder dislikes overhead pressing",
/// "trains at home on Fridays"). Written by the coach's remember tool, listed in Settings, where
/// the user can delete any of them. Forgotten facts are kept but no longer sent.
@Model
final class CoachMemoryFact {
    @Attribute(.unique) var id: UUID
    var text: String
    /// "injury", "preference", "schedule", "equipment", "life" or "other".
    var category: String
    var createdAt: Date
    var turnID: UUID?
    var isActive: Bool
    var forgottenAt: Date?
    /// The last day a passing fact is true ("away until 10 January"); nil for a lasting one.
    var until: Date?

    init(id: UUID = UUID(), text: String, category: String, createdAt: Date = AppClock.now, turnID: UUID? = nil, until: Date? = nil) {
        self.id = id
        self.text = text
        self.category = category
        self.createdAt = createdAt
        self.turnID = turnID
        self.isActive = true
        self.until = until
    }

    /// Short ref the model uses: "m:" and the first 6 characters of the id.
    var ref: String { "m:" + String(id.uuidString.prefix(6)).lowercased() }

    static let categories = ["injury", "preference", "schedule", "equipment", "life", "other"]
}
