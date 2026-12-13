import Foundation

/// Shared checks from the first in-workout coach (retired in step 8): swap alternatives within
/// the user's equipment, and plan dates.
enum CoachValidator {
    /// Valid swaps: the catalog alternatives of the planned and performed exercise,
    /// filtered by the equipment profile. Never the exercise already being done.
    static func alternatives(for entry: ExerciseEntry, catalog: [String: Exercise], equipment: EquipmentProfile?) -> [Exercise] {
        var keys: [String] = []
        for ex in [entry.plannedExercise, entry.performedExercise].compactMap({ $0 }) {
            keys.append(ex.key)
            keys.append(contentsOf: ex.alternativeKeys)
        }
        var seen = Set<String>()
        let available = Set(equipment?.equipment ?? [])
        return keys.compactMap { key -> Exercise? in
            guard seen.insert(key).inserted, key != entry.performedExercise?.key, let ex = catalog[key] else { return nil }
            if equipment != nil, !Set(ex.equipment).isSubset(of: available) { return nil }
            return ex
        }
    }

    static func parseDay(_ s: String) -> Date? {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .iso8601)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: String(s.prefix(10)))
    }
}
