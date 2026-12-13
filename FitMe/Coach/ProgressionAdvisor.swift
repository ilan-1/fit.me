import Foundation
import SwiftData

/// Reads the journal into `Progression`'s plain inputs: an exercise's recent exposures, missed
/// sessions, pain restrictions, load step, readiness and recent hard activities.
@MainActor
struct ProgressionAdvisor {
    let context: ModelContext
    var now: Date = AppClock.now
    var recovery: RecoverySnapshot?
    /// How many past exposures the rules look at.
    var depth = 8

    private var cal: Calendar { JournalCalendar.calendar }
    private var journal: Journal { Journal(context: context, now: { now }) }

    static let lowerBody: Set<MuscleGroup> = [.quads, .hamstrings, .glutes, .calves]
    static let lowerPatterns: Set<String> = ["squat", "hinge", "lunge"]

    /// The suggestion for an upcoming strength entry, or nil for stretches, cardio and timed work.
    func suggestion(for entry: ExerciseEntry) -> Progression.Suggestion? {
        guard entry.isStrength, !entry.isTimed, let ex = entry.performedExercise ?? entry.plannedExercise else { return nil }
        let working = entry.workingSets
        let planned = working.isEmpty ? nil : Progression.Planned(
            loadKg: working.map(\.targetLoadKg).max() ?? 0,
            reps: working.map(\.targetReps).max() ?? 8,
            sets: working.count)
        return suggestion(for: ex, planned: planned, excluding: entry.session)
    }

    func suggestion(for ex: Exercise, planned: Progression.Planned?, excluding session: Session? = nil) -> Progression.Suggestion {
        let history = exposures(of: ex.key, excluding: session)
        return Progression.next(history: history, context: inputs(for: ex, planned: planned, lastDone: history.first?.date))
    }

    // MARK: Inputs

    func exposures(of key: String, excluding session: Session? = nil) -> [Progression.Exposure] {
        let sessions = journal.allSessions()
            .filter { $0.kind == .gym && $0.status.isFinished && !$0.isHidden && $0.id != session?.id && $0.date <= now }
            .sorted { $0.date > $1.date }
        var out: [Progression.Exposure] = []
        for s in sessions {
            let entries = s.orderedEntries.filter { $0.isStrength && !$0.isTimed && $0.performedExercise?.key == key }
            let sets = entries.flatMap(\.workingSets).map { w in
                Progression.SetResult(loadKg: w.actualLoadKg ?? w.targetLoadKg, targetReps: w.targetReps,
                                      reps: w.status == .done ? (w.actualReps ?? 0) : nil, rir: w.repsInReserve)
            }
            guard !sets.isEmpty else { continue }
            out.append(Progression.Exposure(date: s.date, ref: "h:\(key):\(CoachReadTools.ymd.string(from: s.date))", sets: sets))
            if out.count >= depth { break }
        }
        return out
    }

    func inputs(for ex: Exercise, planned: Progression.Planned?, lastDone: Date?) -> Progression.Context {
        let today = cal.startOfDay(for: now)
        let all = journal.allSessions().filter { !$0.isHidden }
        let missed = all.filter { s in
            s.kind == .gym && s.date < today && (lastDone.map { s.date > $0 } ?? true)
                && (s.status == .missed || (s.status == .planned && s.date < today))
                && s.orderedEntries.contains { ($0.plannedExercise ?? $0.performedExercise)?.key == ex.key }
        }.count
        let key = ex.key
        let pain = ((try? context.fetch(FetchDescriptor<Restriction>(predicate: #Predicate { $0.exerciseKey == key }))) ?? [])
            .contains(where: \.isActive)
        let step = ((try? context.fetch(FetchDescriptor<EquipmentProfile>())) ?? []).first?.step(for: ex.equipment) ?? 2.5
        // Yesterday or today, by calendar day: a session's date can be its day, and an evening run
        // still matters the next afternoon.
        let since = cal.date(byAdding: .day, value: -1, to: today)!
        let hard = all.filter { s in
            s.kind == .activity && s.status.isFinished && (s.endedAt ?? s.date) >= since && (s.endedAt ?? s.date) <= now
                && (s.effort ?? 0) >= 7 && (s.durationMin ?? 0) >= 30
        }.max { ($0.effort ?? 0) < ($1.effort ?? 0) }
        let flags = recovery?.flags ?? []
        return Progression.Context(
            exerciseKey: ex.key, exerciseName: ex.name, stepKg: step, isBodyweight: ex.isBodyweight,
            isLowerBody: Self.lowerBody.contains(ex.muscleGroup) || Self.lowerPatterns.contains(ex.movementPattern),
            planned: planned, now: now, recoveryFlags: flags,
            recoveryRef: flags.isEmpty ? nil : "r:" + CoachReadTools.ymd.string(from: today),
            recentHardActivity: hard.map { "\($0.activityType ?? $0.title), \($0.durationMin ?? 0) min, effort \($0.effort ?? 0)" },
            recentHardActivityRef: hard.map { "s:" + CoachReadTools.ymd.string(from: $0.date) },
            missedSince: missed, painRestriction: pain)
    }
}
