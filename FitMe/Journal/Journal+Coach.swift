import Foundation
import SwiftData

/// Journal changes that come from a coach option the user tapped. Each one writes a
/// change record with actor coach and the request id of the Ask coach exchange.
@MainActor
extension Journal {
    /// Swap today's exercise. "Today and future" also changes upcoming planned sessions.
    @discardableResult
    func swap(_ entry: ExerciseEntry, to exercise: Exercise, loadKg: Double?, reps: Int?, scope: SwapScope,
              reason: String, coachRequestID: UUID?, why: CoachReason? = nil, proposalID: UUID? = nil) -> ChangeRecord {
        let old = entry.performedExercise
        let open = entry.workingSets.filter { $0.status == .toDo }
        var before: [String: String] = ["exercise": old?.key ?? "", "swapScope": entry.swapScopeRaw]
        var after: [String: String] = ["exercise": exercise.key, "swapScope": scope.rawValue]
        entry.performedExercise = exercise
        entry.swapScope = entry.plannedExercise?.key == exercise.key ? .none : scope
        for set in open {
            if let loadKg {
                before["\(set.id).targetLoadKg"] = Snapshot.num(set.targetLoadKg)
                set.targetLoadKg = loadKg
                after["\(set.id).targetLoadKg"] = Snapshot.num(loadKg)
            }
            if let reps {
                before["\(set.id).targetReps"] = String(set.targetReps)
                set.targetReps = reps
                after["\(set.id).targetReps"] = String(reps)
            }
        }
        // Warm-ups planned for the old exercise don't carry over.
        let warmUps = entry.orderedSets.filter { $0.setType == .warmUp && $0.status == .toDo }
        for set in warmUps {
            set.status = .skipped
            set.skipReason = .other
        }
        var targets = [entry.id] + open.map(\.id) + warmUps.map(\.id)
        if scope == .todayAndFuture, let oldKey = old?.key, let session = entry.session {
            let future = sessions(from: session.date.addingTimeInterval(86_400), to: .distantFuture)
                .filter { $0.status == .planned }
                .flatMap(\.entries)
                .filter { $0.plannedExercise?.key == oldKey }
            for e in future {
                e.plannedExercise = exercise
                e.performedExercise = exercise
            }
            targets += future.map(\.id)
            after["futureEntries"] = String(future.count)
        }
        return insertRecord(.swapExercise, actor: .coach, targets: targets, session: entry.session,
                            before: before, after: after, scope: scope == .todayAndFuture ? .todayAndFuture : .today,
                            reason: reason, coachRequestID: coachRequestID, why: why, proposalID: proposalID)
    }

    func extendRest(_ entry: ExerciseEntry, by seconds: Int, coachRequestID: UUID?) {
        let before = entry.restSeconds
        entry.restSeconds += seconds
        record(.extendRest, actor: .coach, targets: [entry.id], session: entry.session,
               before: ["restSeconds": String(before)], after: ["restSeconds": String(entry.restSeconds)],
               scope: .today, reason: "Rest \(seconds) seconds longer", coachRequestID: coachRequestID)
    }

    /// Pain: skip what's left of the exercise and add a restriction that blocks loading it
    /// until the user says it's fine.
    func stopExercise(_ entry: ExerciseEntry, reason: String, coachRequestID: UUID?) {
        let open = entry.orderedSets.filter { $0.status == .toDo }
        for set in open {
            set.status = .skipped
            set.skipReason = .pain
        }
        var after = ["skippedSets": String(open.count)]
        if let key = entry.performedExercise?.key {
            let active = ((try? context.fetch(FetchDescriptor<Restriction>())) ?? [])
                .contains { $0.exerciseKey == key && $0.isActive }
            if !active {
                context.insert(Restriction(exerciseKey: key, reason: "pain", startDate: now()))
                after["restriction"] = key
            }
        }
        record(.stopExercise, actor: .coach, targets: [entry.id] + open.map(\.id), session: entry.session,
               after: after, scope: .todayAndFuture, reason: reason, coachRequestID: coachRequestID)
    }

    /// Moves a planned session (a missed one too) to today or later, keeping its time of day. Done and
    /// in-progress sessions stay where they happened. Nil when it can't move.
    @discardableResult
    func moveSession(_ session: Session, to day: Date, actor: ChangeActor, reason: String = "",
                     why: CoachReason? = nil, proposalID: UUID? = nil) -> ChangeRecord? {
        let cal = JournalCalendar.calendar
        let target = cal.startOfDay(for: day)
        guard session.status == .planned, target >= cal.startOfDay(for: now()) else { return nil }
        let offset = session.date.timeIntervalSince(cal.startOfDay(for: session.date))
        let before = ISO8601DateFormatter().string(from: session.date)
        session.date = target.addingTimeInterval(offset)
        return insertRecord(.moveSession, actor: actor, targets: [session.id], session: session,
                            before: ["date": before], after: ["date": ISO8601DateFormatter().string(from: session.date)],
                            scope: .none, reason: reason, why: why, proposalID: proposalID)
    }
}
