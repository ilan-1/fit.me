import Foundation
import SwiftData

/// A body weight or body fat reading the user logged in fit.me. Apple Health readings are read
/// live from Health, not copied here.
@Model
final class BodyMeasurement {
    @Attribute(.unique) var id: UUID
    var date: Date
    var weightKg: Double?
    var bodyFatPercent: Double?

    init(id: UUID = UUID(), date: Date, weightKg: Double? = nil, bodyFatPercent: Double? = nil) {
        self.id = id
        self.date = date
        self.weightKg = weightKg
        self.bodyFatPercent = bodyFatPercent
    }
}
