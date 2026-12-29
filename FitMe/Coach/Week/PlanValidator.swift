import Foundation
import SwiftData

/// The app's check on a workout the coach planned, before the user sees it: exercises against the
/// catalog, equipment and restrictions, each part of the workout, and its length. Loads are snapped
/// to the gym's steps rather than refused.
struct PlanValidator {
    let catalog: [String: Exercise]
    let available: Set<String>
    let restricted: Set<String>
    let steps: [LoadStep]
    /// Body weight lifts done with added weight.
    var weighted: Set<String> = []

    /// Exercises per session by session length: about 4 in 30 min, 5 in 45, 6 in 60.
    static func exerciseCap(minutes: Int) -> Int {
        switch minutes {
        case ..<38: 4
        case ..<53: 5
        case ..<68: 6
        default: 7
        }
    }

    /// Rough minutes for a workout, plus 5 to set up. A lift's set takes about 40 s and its rest. Anything
    /// else takes its time (or 3 s a rep), twice when per side, its rests, and 15 s to change over.
    func estimatedMinutes(_ items: [WorkoutItem]) -> Int {
        let seconds = items.reduce(0) { total, item in
            let rest = max(item.restSeconds ?? 0, 0)
            if item.block == .main {
                return total + item.warmUps.count * (40 + 45) + item.working.count * (40 + rest)
            }
            let sides = catalog[item.exerciseKey]?.isPerSide == true ? 2 : 1
            let work = item.sets.reduce(0) { $0 + ($1.seconds > 0 ? $1.seconds : $1.reps * 3) * sides }
            return total + work + max(item.sets.count - 1, 0) * rest + 15
        }
        return Int((Double(seconds) / 60).rounded()) + 5
    }

    /// Checks one workout and tidies its numbers. `routineLifts` is how many lifts the routine it is
    /// made from has.
    func check(_ w: inout PlannedWorkout, sessionLengthMin: Int, routineLifts: Int = 0) -> [String] {
        var errors: [String] = []
        let cap = max(Self.exerciseCap(minutes: sessionLengthMin), routineLifts - 1)
        if w.lifts.count > cap + 1 {
            errors.append("\(w.lifts.count) main exercises is too many for \(sessionLengthMin) minutes (about \(cap)).")
        }
        for i in w.items.indices { errors += check(&w.items[i]) }

        // A ride or a stretch on its own needs no warm-up around it.
        for block in [SessionBlock.preWorkout, .postWorkout] {
            let count = w.items(in: block).count
            if count > 8 || (count < 2 && !w.lifts.isEmpty) {
                errors.append("\(Self.partName(block)) needs 2 to 8 stretches or mobility drills.")
            }
        }
        if w.items(in: .cardio).count > 3 { errors.append("cardio has more than 3 pieces.") }
        if w.cardioMinutes > sessionLengthMin { errors.append("\(w.cardioMinutes) minutes of cardio is longer than the session.") }
        let estimate = estimatedMinutes(w.items)
        if estimate > Int(Double(sessionLengthMin) * 1.25) + 5 {
            errors.append("estimated \(estimate) minutes is longer than the agreed \(sessionLengthMin).")
        }
        w.durationMin = sessionLengthMin
        return errors
    }

    /// Checks one exercise in its part.
    func check(_ item: inout WorkoutItem) -> [String] {
        let key = item.exerciseKey
        guard let ex = catalog[key] else { return ["exercise key \(key) is not in the catalog."] }
        let block = item.block ?? ex.kind.defaultBlock
        item.block = block
        var errors: [String] = []
        if !Set(ex.equipment).isSubset(of: available) {
            errors.append("\(key) needs \(ex.equipment.joined(separator: ", ")), which the gym doesn't have.")
        }
        if restricted.contains(key) { errors.append("\(key) is restricted.") }
        if !Self.fits(ex, block) {
            errors.append("\(key) is \(ex.kind.rawValue) and can't go in \(Self.partName(block)); use \(Self.partName(ex.kind.defaultBlock)).")
        }

        if block == .main {
            if !(1...6).contains(item.working.count) { errors.append("\(key) needs 1 to 6 working sets.") }
            if !ex.isBodyweight, item.working.contains(where: { $0.seconds == 0 && $0.loadKg <= 0 }) {
                errors.append("\(key) needs a load_kg; for a lift they haven't done, a light one to start with.")
            }
            if item.warmUps.count > 3 { errors.append("\(key) has more than 3 warm-up sets.") }
            item.restSeconds = min(max(item.restSeconds ?? 90, 30), 300)
        } else {
            if !(1...12).contains(item.sets.count) { errors.append("\(key) needs 1 to 12 sets.") }
            item.restSeconds = min(max(item.restSeconds ?? 0, 0), 300)
        }
        for i in item.sets.indices {
            let s = item.sets[i]
            if s.seconds > 0 {
                let range = block == .main ? 5...600 : ex.kind == .cardio ? 10...3600 : ex.kind == .stretch ? 15...180 : 10...300
                if !range.contains(s.seconds) {
                    errors.append("\(key) has \(s.seconds) seconds; use \(range.lowerBound) to \(range.upperBound).")
                }
                item.sets[i].loadKg = 0
                item.sets[i].reps = 0
            } else {
                let most = block == .main ? 30 : 50
                if ex.kind == .cardio || ex.kind == .stretch {
                    errors.append("\(key) is \(ex.kind.rawValue); give seconds, not reps.")
                } else if !(1...most).contains(s.reps) {
                    errors.append("\(key) has a set of \(s.reps) reps; use 1 to \(most).")
                }
                item.sets[i].loadKg = block == .main ? snapped(s.loadKg, ex) : 0
            }
        }
        if let top = item.top?.loadKg, item.warmUps.contains(where: { $0.loadKg > top }) {
            errors.append("\(key) has a warm-up set heavier than its working sets.")
        }
        item.note = item.note.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)) }
        return errors
    }

    static func fits(_ ex: Exercise, _ block: SessionBlock) -> Bool {
        switch block {
        case .main: ex.kind == .strength
        case .cardio: ex.kind == .cardio
        case .postWorkout: ex.kind == .stretch || ex.kind == .mobility
        // Easy body weight moves (squats, band pull-aparts) are a normal warm-up.
        case .preWorkout: ex.kind != .strength || ex.isBodyweight
        }
    }

    /// The nearest load the gym has. Body weight is 0 unless it is done with added weight.
    private func snapped(_ kg: Double, _ ex: Exercise) -> Double {
        let step = steps.first { ex.equipment.contains($0.equipment) }?.stepKg ?? 2.5
        let near = (max(kg, 0) / step).rounded() * step
        if ex.isBodyweight { return weighted.contains(ex.key) ? near : 0 }
        return max((near * 100).rounded() / 100, step)
    }

    /// The part of a workout as the coach's tools name it.
    static func partName(_ block: SessionBlock) -> String {
        switch block {
        case .preWorkout: "warm_up"
        case .main: "main"
        case .cardio: "cardio"
        case .postWorkout: "stretches"
        }
    }

    static func block(named part: String?) -> SessionBlock? { SessionBlock.allCases.first { partName($0) == part } }
}

extension PlanValidator {
    /// Checks against the user's gym and restrictions. `extra` is equipment known to be there although
    /// the list doesn't say so (a saved routine uses it).
    @MainActor
    init(context: ModelContext, weighted: Set<String> = [], extra: Set<String> = []) {
        let gym = (try? context.fetch(FetchDescriptor<EquipmentProfile>()))?.first
        let restrictions = (try? context.fetch(FetchDescriptor<Restriction>())) ?? []
        self.init(catalog: ExerciseCatalog.ensure(in: context),
                  available: extra.union(gym?.equipment ?? []).union(["bodyweight"]),
                  restricted: Set(restrictions.filter(\.isActive).map(\.exerciseKey)),
                  steps: gym?.loadSteps ?? [], weighted: weighted)
    }

    func step(for key: String) -> Double {
        let equipment = catalog[key]?.equipment ?? []
        return steps.first { equipment.contains($0.equipment) }?.stepKg ?? 2.5
    }
}
