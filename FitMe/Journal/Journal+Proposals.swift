import Foundation
import SwiftData

/// Coach changes from proposals. Each writes one change record with actor coach, the reason
/// (code, sentence, evidence, principle) and the proposal id, and each can be undone.
@MainActor
extension Journal {
    /// Applies one validated change. Returns the change record, or nil when the journal moved
    /// on (the session started, the sets were done) and the change no longer fits.
    @discardableResult
    func applyCoachChange(_ c: ProposedChange, proposalID: UUID) -> ChangeRecord? {
        if c.op == .setCheckpoint || c.op == .setGoal { return applyGoalChange(c, proposalID: proposalID) }
        if c.op == .planSession { return applyWeekSession(c, proposalID: proposalID) }
        guard let session = fetchSession(c.sessionID) else { return nil }
        let entry = c.entryID.flatMap { id in session.orderedEntries.first { $0.id == id } }
        switch c.op {
        case .setTargets:
            guard let entry else { return nil }
            let open = entry.workingSets.filter { $0.status == .toDo && (c.setIDs.isEmpty || c.setIDs.contains($0.id)) }
            guard !open.isEmpty else { return nil }
            var before: [String: String] = [:]
            var after: [String: String] = [:]
            for set in open {
                before["\(set.id).targetLoadKg"] = Snapshot.num(set.targetLoadKg)
                before["\(set.id).targetReps"] = String(set.targetReps)
                if let load = c.loadKg { set.targetLoadKg = load }
                if let reps = c.reps { set.targetReps = reps }
                after["\(set.id).targetLoadKg"] = Snapshot.num(set.targetLoadKg)
                after["\(set.id).targetReps"] = String(set.targetReps)
            }
            return insertRecord(.reviseTargets, actor: .coach, targets: open.map(\.id), session: session,
                                before: before, after: after, scope: .today, why: c.reason, proposalID: proposalID)

        case .addSets:
            guard let entry, let count = c.addCount, count > 0 else { return nil }
            let template = entry.workingSets.last
            var made: [WorkoutSet] = []
            for i in 0..<count {
                let set = WorkoutSet(index: (entry.workingSets.map(\.index).max() ?? 0) + 1 + i, type: .working,
                                     plannedLoadKg: template?.targetLoadKg ?? 0, plannedReps: template?.targetReps ?? 8,
                                     plannedSeconds: template?.targetSeconds ?? 0)
                if let load = c.loadKg { set.targetLoadKg = load }
                if let reps = c.reps { set.targetReps = reps }
                context.insert(set)
                set.entry = entry
                made.append(set)
            }
            return insertRecord(.coachAddSets, actor: .coach, targets: made.map(\.id) + [entry.id], session: session,
                                after: ["sets": String(count), "target": made.first.map { Load.set($0.targetLoadKg, $0.targetReps) } ?? ""],
                                scope: .today, why: c.reason, proposalID: proposalID)

        case .removeSets:
            guard let entry else { return nil }
            let remove = entry.workingSets.filter { $0.status == .toDo && c.setIDs.contains($0.id) }
            guard !remove.isEmpty else { return nil }
            // During a workout the sets are skipped as short on time, not deleted, so the recap
            // still shows them; a whole exercise not started takes its warm-ups with it.
            if session.status == .inProgress {
                var skip = remove
                if remove.count == entry.workingSets.count {
                    guard !entry.orderedSets.contains(where: { $0.status == .done }) else { return nil }
                    skip += entry.orderedSets.filter { $0.setType == .warmUp && $0.status == .toDo }
                }
                for set in skip {
                    set.status = .skipped
                    set.skipReason = .shortOnTime
                }
                return insertRecord(.coachRemoveSets, actor: .coach, targets: skip.map(\.id) + [entry.id], session: session,
                                    before: ["entry": entry.id.uuidString, "mode": "skip"],
                                    after: ["sets": String(remove.count)], scope: .today, why: c.reason, proposalID: proposalID)
            }
            guard entry.workingSets.count - remove.count >= 1 else { return nil }
            var before: [String: String] = ["entry": entry.id.uuidString]
            for set in remove {
                before["\(set.id).index"] = String(set.index)
                before["\(set.id).plannedLoadKg"] = Snapshot.num(set.plannedLoadKg)
                before["\(set.id).plannedReps"] = String(set.plannedReps)
                before["\(set.id).targetLoadKg"] = Snapshot.num(set.targetLoadKg)
                before["\(set.id).targetReps"] = String(set.targetReps)
                before["\(set.id).plannedSeconds"] = String(set.plannedSeconds)
            }
            let ids = remove.map(\.id)
            for set in remove { context.delete(set) }
            return insertRecord(.coachRemoveSets, actor: .coach, targets: ids + [entry.id], session: session,
                                before: before, after: ["sets": String(ids.count)], scope: .today, why: c.reason, proposalID: proposalID)

        case .swapExercise:
            guard let entry, let key = c.newExerciseKey, let ex = exercise(key: key) else { return nil }
            return swap(entry, to: ex, loadKg: c.loadKg, reps: c.reps, scope: .today, reason: c.reason.text,
                        coachRequestID: nil, why: c.reason, proposalID: proposalID)

        case .setCheckpoint, .setGoal, .planSession:
            return nil
        case .moveSession:
            guard let day = c.newDate, session.status == .planned else { return nil }
            let cal = JournalCalendar.calendar
            guard cal.startOfDay(for: day) >= cal.startOfDay(for: now()) else { return nil }
            let offset = session.date.timeIntervalSince(cal.startOfDay(for: session.date))
            let before = ISO8601DateFormatter().string(from: session.date)
            session.date = cal.startOfDay(for: day).addingTimeInterval(offset)
            return insertRecord(.moveSession, actor: .coach, targets: [session.id], session: session,
                                before: ["date": before], after: ["date": ISO8601DateFormatter().string(from: session.date)],
                                scope: .none, why: c.reason, proposalID: proposalID)
        }
    }

    /// Undoes a coach change. Returns false if it can't be undone any more.
    @discardableResult
    func undoCoachChange(_ change: ChangeRecord) -> Bool {
        guard !isUndone(change), let action = change.journalAction else { return false }
        let session = change.sessionID.flatMap(fetchSession)
        switch action {
        case .reviseTargets:
            return undo(change)
        case .coachAddSets:
            let ids = change.targetIDs
            let sets = (try? context.fetch(FetchDescriptor<WorkoutSet>(predicate: #Predicate { ids.contains($0.id) }))) ?? []
            guard sets.allSatisfy({ $0.status == .toDo }) else { return false }
            for set in sets { context.delete(set) }
        case .coachRemoveSets:
            guard let entryID = change.before["entry"].flatMap(UUID.init(uuidString:)),
                  let entry = session?.orderedEntries.first(where: { $0.id == entryID }) else { return false }
            if change.before["mode"] == "skip" {
                let ids = Set(change.targetIDs)
                for set in entry.orderedSets where ids.contains(set.id) && set.status == .skipped {
                    set.status = .toDo
                    set.skipReasonRaw = nil
                }
                break
            }
            for id in change.targetIDs where id != entryID {
                let p = "\(id)."
                let set = WorkoutSet(id: id, index: Int(change.before[p + "index"] ?? "") ?? 1, type: .working,
                                     plannedLoadKg: Double(change.before[p + "plannedLoadKg"] ?? "") ?? 0,
                                     plannedReps: Int(change.before[p + "plannedReps"] ?? "") ?? 0,
                                     plannedSeconds: Int(change.before[p + "plannedSeconds"] ?? "") ?? 0)
                set.targetLoadKg = Double(change.before[p + "targetLoadKg"] ?? "") ?? set.plannedLoadKg
                set.targetReps = Int(change.before[p + "targetReps"] ?? "") ?? set.plannedReps
                context.insert(set)
                set.entry = entry
            }
        case .swapExercise:
            guard let entry = session?.orderedEntries.first(where: { $0.id == change.targetIDs.first }), entry.isSwapped,
                  entry.workingSets.allSatisfy({ $0.status == .toDo }) else { return false }
            entry.performedExercise = entry.plannedExercise
            entry.swapScope = .none
            for set in entry.workingSets {
                set.targetLoadKg = set.plannedLoadKg
                set.targetReps = set.plannedReps
            }
            for set in entry.orderedSets where set.setType == .warmUp && set.status == .skipped {
                set.status = .toDo
                set.skipReasonRaw = nil
            }
        case .moveSession:
            guard let session, session.status == .planned,
                  let was = change.before["date"].flatMap({ ISO8601DateFormatter().date(from: $0) }) else { return false }
            session.date = was
        case .coachSetCheckpoint, .coachSetGoal:
            guard undoGoalChange(change) else { return false }
        case .coachPlanSession:
            guard undoWeekSession(change) else { return false }
        default:
            return false
        }
        record(.undo, actor: .user, targets: change.targetIDs, session: action == .coachPlanSession ? nil : session, before: change.after, after: change.before,
               scope: change.scope, reason: "Undo", reverts: change.id)
        return true
    }

    func isUndone(_ change: ChangeRecord) -> Bool {
        let id: UUID? = change.id
        let d = FetchDescriptor<ChangeRecord>(predicate: #Predicate { $0.reverts == id })
        return ((try? context.fetchCount(d)) ?? 0) > 0
    }

    /// Coach changes with a reason that still stand, newest last.
    func coachChanges(for session: Session) -> [ChangeRecord] {
        let all = changes(for: session)
        let reverted = Set(all.compactMap(\.reverts))
        return all.filter { $0.reasonCode != nil && !reverted.contains($0.id) }
    }

    func fetchSession(_ id: UUID) -> Session? {
        try? context.fetch(FetchDescriptor<Session>(predicate: #Predicate { $0.id == id })).first
    }

    func exercise(key: String) -> Exercise? {
        try? context.fetch(FetchDescriptor<Exercise>(predicate: #Predicate { $0.key == key })).first
    }
}
