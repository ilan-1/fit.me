import Foundation

/// Where the user is in the workout under way: the exercise on screen and any running timer. Kept
/// on the phone, so leaving the workout, or iOS closing the app, loses neither.
struct WorkoutPlace: Codable, Equatable {
    var sessionID: UUID
    var entryID: UUID?
    var restEnd: Date?
    var restLength: TimeInterval = 90
    /// A running hold or cardio countdown, and its full length.
    var holdEnd: Date?
    var holdSeconds: Int?

    private static let key = "workout.place"

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }

    /// The place kept for this workout; timers that ran out meanwhile are dropped.
    static func load(for sessionID: UUID, now: Date = .now, from defaults: UserDefaults = .standard) -> WorkoutPlace? {
        guard let data = defaults.data(forKey: key), var place = try? JSONDecoder().decode(WorkoutPlace.self, from: data),
              place.sessionID == sessionID else { return nil }
        if let end = place.restEnd, end <= now { place.restEnd = nil }
        if let end = place.holdEnd, end <= now { place.holdEnd = nil }
        return place
    }

    /// Forgets the place and any rest alert once this workout is finished, put back or deleted.
    @MainActor
    static func clear(for sessionID: UUID, in defaults: UserDefaults = .standard) {
        guard load(for: sessionID, from: defaults) != nil else { return }
        defaults.removeObject(forKey: key)
        RestAlert.shared.cancel()
    }
}
