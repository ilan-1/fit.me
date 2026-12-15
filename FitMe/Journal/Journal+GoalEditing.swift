import Foundation
import SwiftData

/// Goals the user sets by hand, like routines they build themselves. The coach sets goals through
/// proposals (Journal+Goals); both end up as the one active Goal.
@MainActor
extension Journal {
    /// What a hand-set goal aims at.
    enum GoalTarget: Equatable {
        /// Do `reps` at `loadKg` on the exercise.
        case lift(exerciseKey: String, loadKg: Double, reps: Int)
        /// Reach this body weight (kg).
        case bodyWeight(targetKg: Double)
        /// Reach this body fat (%).
        case bodyFat(targetPercent: Double)
        /// Train the schedule's days for this many weeks in a row.
        case consistency(weeksInARow: Int)
    }

    struct GoalInputError: Error, Equatable { let message: String }

    /// The latest body weight or body fat: a value logged in fit.me, else the profile's weight.
    func latestBody(fat: Bool) -> Double? {
        var d = FetchDescriptor<BodyMeasurement>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        d.fetchLimit = 60
        let rows = (try? context.fetch(d)) ?? []
        if fat { return rows.lazy.compactMap(\.bodyFatPercent).first }
        return rows.lazy.compactMap(\.weightKg).first ?? (try? context.fetch(FetchDescriptor<Profile>()).first)?.bodyMassKg
    }

    /// Adds a goal from the user's own choice (up to five), or puts it in place of `replacing`, which is
    /// kept in history as replaced. Body goals need a current value (log one first); `currentBody`
    /// gives it, and is logged.
    @discardableResult
    func setGoal(_ target: GoalTarget, weeks: Int, statement: String? = nil, currentBody: Double? = nil,
                 replacing: Goal? = nil) throws -> Goal {
        guard (2...52).contains(weeks) else { throw GoalInputError(message: "Pick 2 to 52 weeks.") }
        let active = activeGoals()
        if replacing == nil, active.count >= Self.maxGoals {
            throw GoalInputError(message: "You have \(Self.maxGoals) goals. Remove or change one first.")
        }
        let cal = JournalCalendar.calendar
        let today = cal.startOfDay(for: now())
        let goal = Goal(statement: "", startDate: today, reviewDate: cal.date(byAdding: .day, value: 7 * weeks, to: today)!)
        var text: String
        switch target {
        case let .lift(key, load, reps):
            guard let ex = exercise(key: key) else { throw GoalInputError(message: "Pick an exercise.") }
            guard load >= 0, (1...50).contains(reps) else { throw GoalInputError(message: "Pick a load and 1 to 50 reps.") }
            goal.kind = .lift
            goal.exerciseKey = key
            goal.targetLoadKg = load
            goal.targetReps = reps
            text = load > 0 ? "\(ex.name) \(Load.kg(load)) × \(reps)" : "\(ex.name) × \(reps)"
        case let .bodyWeight(targetKg), let .bodyFat(targetKg):
            let fat: Bool
            if case .bodyFat = target { fat = true } else { fat = false }
            guard let current = currentBody ?? latestBody(fat: fat) else {
                throw GoalInputError(message: fat ? "Log your body fat first." : "Log your weight first.")
            }
            let change = ((targetKg - current) * 10).rounded() / 10
            guard change != 0 else { throw GoalInputError(message: "The target is where you are now.") }
            if let currentBody { logBody(weightKg: fat ? nil : currentBody, bodyFatPercent: fat ? currentBody : nil) }
            goal.kind = .body
            goal.bodyMetric = fat ? "body_fat" : "body_mass"
            goal.targetChange = change
            text = fat ? "Body fat to \(Load.number(targetKg)) %" : "Body weight to \(Load.kg(targetKg))"
        case let .consistency(weeksInARow):
            guard (1...52).contains(weeksInARow) else { throw GoalInputError(message: "Pick 1 to 52 weeks.") }
            goal.kind = .consistency
            goal.targetWeeks = weeksInARow
            let days = schedule()?.gymDaysPerWeek ?? 3
            text = "Train \(days) days a week, \(weeksInARow) weeks in a row"
        }
        if let s = statement?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { text = s }
        goal.statement = text
        goal.userWords = text
        goal.reason = "Set by you."

        var before: [String: String] = [:]
        if let old = replacing, old.status == .active {
            before = ["goal": old.id.uuidString, "status": old.statusRaw]
            old.status = .replaced
            goal.rank = old.rank
        } else {
            goal.rank = (active.map(\.rank).max() ?? -1) + 1
        }
        context.insert(goal)
        record(.setGoal, actor: .user, targets: [goal.id], session: nil, before: before,
               after: ["goal": goal.id.uuidString, "statement": text], scope: .todayAndFuture, reason: "Set a goal")
        return goal
    }

    /// Takes a goal off the list; it stays in history.
    func removeGoal(_ goal: Goal) {
        guard goal.status == .active else { return }
        goal.status = .removed
        record(.removeGoal, actor: .user, targets: [goal.id], session: nil, before: ["status": GoalStatus.active.rawValue],
               after: ["status": GoalStatus.removed.rawValue, "statement": goal.statement], scope: .todayAndFuture,
               reason: "Removed a goal")
    }

    /// Makes a goal the main one: first on Home, and the one the roadmap and weekly plans follow.
    func makeMainGoal(_ goal: Goal) {
        let active = activeGoals()
        guard goal.status == .active, active.first?.id != goal.id else { return }
        goal.rank = (active.map(\.rank).min() ?? 0) - 1
        record(.mainGoal, actor: .user, targets: [goal.id], session: nil, after: ["statement": goal.statement],
               scope: .todayAndFuture, reason: "Made it the main goal")
    }
}
