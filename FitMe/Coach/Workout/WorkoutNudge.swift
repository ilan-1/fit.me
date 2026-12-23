import Foundation
import SwiftData

/// The in-workout coach that needs no network: the coach line under the current exercise and
/// nudge cards after a set that clearly beat or missed its target. Pure rules over the journal,
/// so they work with no signal and cost nothing; the model is only called when the user asks.
enum WorkoutCoachLine {
    /// "Next: set 2 · 62.5 kg × 8, leave 1–2 in the tank. Up 2.5 kg from last time."
    @MainActor
    static func text(for entry: ExerciseEntry, journal: Journal, changeReason: String? = nil) -> String? {
        guard let next = entry.nextSet else { return nil }
        if next.isTimed {
            let what = entry.block == .cardio ? "Next: \(Load.duration(next.targetSeconds))" : "Next: hold \(Load.duration(next.targetSeconds))"
            return what + "."
        }
        if next.setType == .warmUp {
            return "Next: warm-up \(next.label) · \(Load.set(next.targetLoadKg, next.targetReps)), easy and quick."
        }
        guard entry.isStrength else { return "Next: \(Load.set(next.targetLoadKg, next.targetReps))." }
        var line = "Next: set \(next.label) · \(Load.set(next.targetLoadKg, next.targetReps)), leave 1–2 reps in the tank."
        if let changeReason, !changeReason.isEmpty {
            line += " Changed today: \(changeReason)"
            if !changeReason.hasSuffix(".") { line += "." }
            return line
        }
        guard let ex = entry.performedExercise, let session = entry.session,
              let last = journal.history(exerciseKey: ex.key, before: session.date, sessions: 1).first,
              let lastTop = last.filter({ $0.setType == .working && $0.status == .done }).compactMap(\.actualLoadKg).max() else {
            return line + " First time: note how many reps you had left."
        }
        let diff = next.targetLoadKg - lastTop
        if abs(diff) < 0.001 {
            line += " Same load as last time."
        } else if diff > 0 {
            line += " Up \(Load.kg(diff)) from last time."
        } else {
            line += " \(Load.kg(-diff)) lighter than last time."
        }
        return line
    }
}

/// A suggestion the app makes on its own after a set, from the progression rules.
struct WorkoutNudge: Equatable, Identifiable {
    var id: UUID { entryID }
    var entryID: UUID
    var setIDs: [UUID]
    var loadKg: Double
    var reps: Int
    var direction: Progression.Direction
    /// "Set 1 felt easy (3 in reserve). Remaining sets to 65 kg?"
    var text: String
    /// Saved with the change when applied.
    var reason: String

    /// Rules, after a working set of a strength lift is logged or checked in:
    /// - beat or hit the target with 3 or more reps in reserve (or "too easy"): remaining sets one
    ///   load step up (bodyweight without added weight: 2 more reps), unless a pain restriction or poor readiness holds it;
    /// - 2 or more reps short of the target, or "too heavy" with reps short: remaining sets one step down;
    /// - otherwise nothing: normal sets get no chatter.
    /// Only sets still to do at the same target as the logged set change.
    static func evaluate(after set: WorkoutSet, step: Double, holdIncrease: Bool, tooHeavy: Bool = false) -> WorkoutNudge? {
        guard let entry = set.entry, entry.isStrength, !set.isTimed, set.setType == .working, set.status == .done,
              let reps = set.actualReps, let ex = entry.performedExercise else { return nil }
        let load = set.actualLoadKg ?? set.targetLoadKg
        // With added weight, a body weight exercise changes in kg like any loaded lift.
        let isUnloaded = ex.isBodyweight && load == 0
        let open = entry.workingSets.filter { $0.status == .toDo }
        guard !open.isEmpty else { return nil }
        let rir = set.repsInReserve
        let shortBy = set.targetReps - reps
        let n = open.count
        let rest = n == 1 ? "last set" : "remaining \(n) sets"

        if shortBy >= 2 || (tooHeavy && shortBy >= 1) {
            if isUnloaded {
                let newReps = max(1, reps)
                guard newReps < (open.first?.targetReps ?? 0) else { return nil }
                return WorkoutNudge(entryID: entry.id, setIDs: open.map(\.id), loadKg: 0, reps: newReps, direction: .down,
                                    text: "\(shortBy) short on set \(set.label). Aim for \(newReps) reps on the \(rest)?",
                                    reason: "Set \(set.label) was \(shortBy) reps short")
            }
            let newLoad = max(0, ((load - step) / step).rounded() * step)
            guard newLoad < (open.first?.targetLoadKg ?? 0) - 0.001, newLoad > 0 || ex.isBodyweight else { return nil }
            return WorkoutNudge(entryID: entry.id, setIDs: open.map(\.id), loadKg: newLoad, reps: set.targetReps, direction: .down,
                                text: "\(shortBy) short on set \(set.label). \(Load.set(newLoad, set.targetReps)) for the \(rest) keeps you near 1 in reserve?",
                                reason: "Set \(set.label) was \(shortBy) reps short at \(Load.kg(load))")
        }
        if tooHeavy, rir == nil || rir == 0 {
            // Hit the reps but it was a grind: hold, no nudge (the engine repeats next time).
            return nil
        }
        if shortBy <= 0, let rir, rir >= 3, !holdIncrease {
            if isUnloaded {
                let newReps = set.targetReps + 2
                return WorkoutNudge(entryID: entry.id, setIDs: open.map(\.id), loadKg: 0, reps: newReps, direction: .up,
                                    text: "Set \(set.label) felt easy (\(rir) in reserve). Go for \(newReps) reps on the \(rest)?",
                                    reason: "Set \(set.label) hit \(reps) with \(rir) reps in reserve")
            }
            let newLoad = ((load + step) / step).rounded() * step
            guard newLoad > (open.first?.targetLoadKg ?? 0) + 0.001 else { return nil }
            return WorkoutNudge(entryID: entry.id, setIDs: open.map(\.id), loadKg: newLoad, reps: set.targetReps, direction: .up,
                                text: "Set \(set.label) felt easy (\(rir) in reserve). \(Load.kg(newLoad)) for the \(rest)?",
                                reason: "Set \(set.label) hit \(reps) at \(Load.kg(load)) with \(rir) reps in reserve")
        }
        return nil
    }

    /// The nudge for a just-logged set, with the equipment step and readiness from the journal.
    @MainActor
    static func evaluate(after set: WorkoutSet, context: ModelContext, recovery: RecoverySnapshot?, tooHeavy: Bool = false) -> WorkoutNudge? {
        guard let entry = set.entry, let ex = entry.performedExercise else { return nil }
        let step = ((try? context.fetch(FetchDescriptor<EquipmentProfile>())) ?? []).first?.step(for: ex.equipment) ?? 2.5
        let key = ex.key
        let pain = ((try? context.fetch(FetchDescriptor<Restriction>(predicate: #Predicate { $0.exerciseKey == key }))) ?? [])
            .contains(where: \.isActive)
        let poorReadiness = (recovery?.flags.count ?? 0) >= 2
        return evaluate(after: set, step: step, holdIncrease: pain || poorReadiness, tooHeavy: tooHeavy)
    }
}
