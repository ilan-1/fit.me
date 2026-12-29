import Foundation

/// One exercise of a workout to do: its sets, rest and the part of the workout it belongs to.
/// Routines, workouts built by hand, the coach's plans and imported history all use it.
struct WorkoutItem: Identifiable, Equatable, Codable {
    struct Set: Identifiable, Equatable, Codable {
        var id = UUID()
        var loadKg: Double
        var reps: Int
        /// Timed (stretch hold, cardio) when above 0; then load and reps are ignored.
        var seconds: Int = 0
        var isWarmUp = false

        var text: String { seconds > 0 ? Load.duration(seconds) : Load.set(loadKg, reps) }
    }

    var id = UUID()
    var exerciseKey: String
    var sets: [Set]
    /// Rest after each set; nil is the default for the exercise kind (90 s for strength, none otherwise).
    var restSeconds: Int?
    /// The part of the workout it belongs to, so a warm-up stays a warm-up. nil (items added by
    /// hand or imported) is filed by kind, and in a routine by order too (`Journal.placed`).
    var block: SessionBlock?
    /// How to do it: "Easy pace, you can talk".
    var note: String?

    var warmUps: [Set] { sets.filter(\.isWarmUp) }
    var working: [Set] { sets.filter { !$0.isWarmUp } }
    /// The heaviest working set.
    var top: Set? { working.max { $0.loadKg < $1.loadKg } }
    var seconds: Int { sets.reduce(0) { $0 + $1.seconds } }
}

/// A workout the coach planned, as its card keeps it until the user applies it.
struct PlannedWorkout: Codable, Equatable {
    /// yyyy-MM-dd
    var date: String
    var title: String
    var summary: String
    var durationMin: Int
    var items: [WorkoutItem]

    func items(in block: SessionBlock) -> [WorkoutItem] { items.filter { $0.block == block } }
    var lifts: [WorkoutItem] { items(in: .main) }
    var cardioMinutes: Int { items(in: .cardio).reduce(0) { $0 + $1.seconds } / 60 }
}

extension PlannedWorkout {
    /// Cards saved before every part became a `WorkoutItem` kept each part in its own list.
    private struct Old: Decodable {
        struct OldSet: Decodable { var load_kg: Double; var reps: Int; var seconds: Int? }
        struct Lift: Decodable { var key: String; var rest_seconds: Int; var warm_up: [OldSet]; var working: [OldSet] }
        struct Activity: Decodable { var key: String; var rounds: Int; var reps: Int?; var seconds: Int?; var rest_seconds: Int; var note: String }
        var duration_min: Int
        var pre_workout: [Activity]?
        var exercises: [Lift]?
        var cardio: [Activity]?
        var post_workout: [Activity]?

        var items: [WorkoutItem] {
            func activities(_ list: [Activity]?, _ block: SessionBlock) -> [WorkoutItem] {
                (list ?? []).map { a in
                    WorkoutItem(exerciseKey: a.key, sets: (0..<max(a.rounds, 1)).map { _ in
                        .init(loadKg: 0, reps: a.reps ?? 0, seconds: a.seconds ?? 0)
                    }, restSeconds: a.rest_seconds, block: block, note: a.note)
                }
            }
            let lifts = (exercises ?? []).map { l in
                WorkoutItem(exerciseKey: l.key, sets: l.warm_up.map { .init(loadKg: $0.load_kg, reps: $0.reps, isWarmUp: true) }
                    + l.working.map { .init(loadKg: $0.load_kg, reps: $0.reps, seconds: $0.seconds ?? 0) },
                    restSeconds: l.rest_seconds, block: .main)
            }
            return activities(pre_workout, .preWorkout) + lifts + activities(cardio, .cardio) + activities(post_workout, .postWorkout)
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decode(String.self, forKey: .date)
        title = try c.decode(String.self, forKey: .title)
        summary = try c.decode(String.self, forKey: .summary)
        if let items = try c.decodeIfPresent([WorkoutItem].self, forKey: .items) {
            self.items = items
            durationMin = try c.decode(Int.self, forKey: .durationMin)
        } else {
            let old = try Old(from: decoder)
            items = old.items
            durationMin = old.duration_min
        }
    }
}
