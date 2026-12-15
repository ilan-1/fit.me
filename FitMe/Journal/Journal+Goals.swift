import Foundation
import SwiftData

/// Roadmap changes from proposals: setting a checkpoint (superseding the old one for that week)
/// and setting a new goal (the current one reached or replaced). Each writes a change record
/// with the reason and can be undone.
@MainActor
extension Journal {
    func fetchGoal(_ id: UUID) -> Goal? {
        try? context.fetch(FetchDescriptor<Goal>(predicate: #Predicate { $0.id == id })).first
    }

    func fetchCheckpoint(_ id: UUID) -> GoalCheckpoint? {
        try? context.fetch(FetchDescriptor<GoalCheckpoint>(predicate: #Predicate { $0.id == id })).first
    }

    func applyGoalChange(_ c: ProposedChange, proposalID: UUID) -> ChangeRecord? {
        switch c.op {
        case .setCheckpoint:
            guard let goal = fetchGoal(c.sessionID), goal.status == .active, let week = c.week, let metric = c.metric,
                  let target = c.target, let start = c.roadmapStart else { return nil }
            let goalID = goal.id
            let old = ((try? context.fetch(FetchDescriptor<GoalCheckpoint>(
                predicate: #Predicate { $0.goalID == goalID && $0.week == week && $0.statusRaw == "active" }))) ?? [])
            for o in old { o.statusRaw = "superseded" }
            let due = JournalCalendar.calendar.date(byAdding: .day, value: 7 * week, to: start)!
            let cp = GoalCheckpoint(goalID: goal.id, week: week, roadmapStart: start, dueDate: due, metric: metric,
                                    target: target, fromValue: c.fromValue ?? target, setAt: now(), reason: c.reason,
                                    proposalID: proposalID)
            context.insert(cp)
            var before: [String: String] = [:]
            if let o = old.first { before = ["checkpoint": o.id.uuidString, "target": Snapshot.num(o.target)] }
            return insertRecord(.coachSetCheckpoint, actor: .coach, targets: [cp.id, goal.id], session: nil,
                                before: before, after: ["week": String(week), "target": Snapshot.num(target), "metric": metric],
                                scope: .none, why: c.reason, proposalID: proposalID)

        case .setGoal:
            guard let spec = c.newGoal, fetchGoal(spec.id) == nil else { return nil }
            var before: [String: String] = [:]
            let active = activeGoals()
            var rank = (active.map(\.rank).max() ?? -1) + 1
            if let oldID = spec.replacesGoalID, let old = fetchGoal(oldID) {
                guard old.status == .active else { return nil }
                before = ["goal": old.id.uuidString, "status": old.statusRaw]
                old.status = (c.reachedCurrent ?? false) ? .reached : .replaced
                rank = old.rank
            } else if active.count >= Self.maxGoals {
                return nil   // full: the coach has to replace one
            }
            let cal = JournalCalendar.calendar
            let today = cal.startOfDay(for: now())
            let goal = Goal(id: spec.id, statement: spec.statement, exerciseKey: spec.exerciseKey, targetLoadKg: spec.targetLoadKg,
                            targetReps: spec.targetReps, startDate: today,
                            reviewDate: cal.date(byAdding: .day, value: 7 * spec.reviewWeeks, to: today)!)
            goal.kindRaw = spec.kind
            goal.bodyMetric = spec.bodyMetric
            goal.targetChange = spec.targetChange
            goal.targetWeeks = spec.targetWeeks
            goal.reason = c.reason.text
            goal.rank = rank
            context.insert(goal)
            return insertRecord(.coachSetGoal, actor: .coach, targets: [goal.id] + (spec.replacesGoalID.map { [$0] } ?? []),
                                session: nil, before: before, after: ["goal": goal.id.uuidString, "statement": spec.statement],
                                scope: .none, why: c.reason, proposalID: proposalID)
        default:
            return nil
        }
    }

    /// Undoes a checkpoint (the old one comes back) or a new goal (it goes, the old one is active again).
    func undoGoalChange(_ change: ChangeRecord) -> Bool {
        switch change.journalAction {
        case .coachSetCheckpoint:
            guard let id = change.targetIDs.first, let cp = fetchCheckpoint(id), cp.isActive else { return false }
            context.delete(cp)
            if let oldID = change.before["checkpoint"].flatMap(UUID.init(uuidString:)), let old = fetchCheckpoint(oldID) {
                old.statusRaw = "active"
            }
            return true
        case .coachSetGoal:
            guard let id = change.targetIDs.first, let goal = fetchGoal(id), goal.status == .active else { return false }
            let goalID = goal.id
            for cp in (try? context.fetch(FetchDescriptor<GoalCheckpoint>(predicate: #Predicate { $0.goalID == goalID }))) ?? [] {
                context.delete(cp)
            }
            context.delete(goal)
            if let oldID = change.before["goal"].flatMap(UUID.init(uuidString:)), let old = fetchGoal(oldID) {
                old.statusRaw = change.before["status"] ?? GoalStatus.active.rawValue
            }
            return true
        default:
            return false
        }
    }
}
