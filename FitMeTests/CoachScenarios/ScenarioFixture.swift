import Foundation
import SwiftData
@testable import FitMe

/// Builds journals for coach scenarios: a profile, goal, schedule and equipment, then
/// sessions with exact sets, so every number the coach should quote is known.
@MainActor
struct ScenarioFixture {
    let context: ModelContext
    let now: Date
    let catalog: [String: Exercise]
    let cal = JournalCalendar.calendar

    init(context: ModelContext, now: Date = .now) {
        self.context = context
        self.now = now
        self.catalog = ExerciseCatalog.ensure(in: context)
    }

    var today: Date { cal.startOfDay(for: now) }
    var thisWeek: Date { JournalCalendar.weekStart(for: now) }

    func daysAgo(_ n: Int) -> Date { cal.date(byAdding: .day, value: -n, to: today)! }

    /// Monday (+ weekday offset 0…6) of the week `weeksAgo` weeks back.
    func day(weeksAgo: Int, weekday: Int) -> Date {
        cal.date(byAdding: .day, value: weekday, to: cal.date(byAdding: .weekOfYear, value: -weeksAgo, to: thisWeek)!)!
    }

    func base(about: String = "Trains three times a week at a full gym. Wants to get stronger.",
              experience: String = "6 months to 2 years", gymDays: Int = 3, preferred: [Int] = [1, 3, 5],
              goal: Goal? = nil, joinedWeeksAgo: Int = 12) {
        let profile = Profile(aboutYou: about, experienceLevel: experience,
                              createdAt: cal.date(byAdding: .weekOfYear, value: -joinedWeeksAgo, to: today)!)
        context.insert(profile)
        context.insert(Schedule(gymDaysPerWeek: gymDays, preferredDays: preferred, sessionLengthMin: 60))
        context.insert(EquipmentProfile(
            name: "Gym", equipment: ["dumbbells", "cable", "barbell", "bench", "rack", "machines", "bodyweight"],
            loadSteps: [LoadStep(equipment: "barbell", stepKg: 2.5), LoadStep(equipment: "dumbbells", stepKg: 2),
                        LoadStep(equipment: "cable", stepKg: 2.5)]
        ))
        let record = OnboardingRecord(startedAt: profile.createdAt)
        record.completedAt = profile.createdAt
        context.insert(record)
        if let goal { context.insert(goal) }
    }

    func goal(_ statement: String, key: String, load: Double, reps: Int, startedWeeksAgo: Int = 8, reviewInWeeks: Int = 4) -> Goal {
        Goal(statement: statement, exerciseKey: key, targetLoadKg: load, targetReps: reps,
             startDate: cal.date(byAdding: .weekOfYear, value: -startedWeeksAgo, to: today)!,
             reviewDate: cal.date(byAdding: .weekOfYear, value: reviewInWeeks, to: today)!)
    }

    struct Lift {
        var key: String
        /// Working sets: load, target reps, actual reps (nil = not done), RIR.
        var sets: [(load: Double, target: Int, actual: Int?, rir: Int?)]
        var warmUp: (Double, Int)? = nil
    }

    static func sets(_ load: Double, _ reps: [Int], target: Int, rir: Int? = 2) -> [(load: Double, target: Int, actual: Int?, rir: Int?)] {
        reps.map { (load, target, $0, $0 >= target ? rir : 0) }
    }

    /// A gym session. `status` done marks sets as logged; planned and missed leave them to do.
    @discardableResult
    func session(_ date: Date, _ title: String, _ lifts: [Lift], status: SessionStatus = .done, effort: Int = 7,
                 minutes: Int = 55) -> Session {
        let s = Session(date: date, kind: .gym, title: title, plannedDurationMin: 60)
        context.insert(s)
        for (i, lift) in lifts.enumerated() {
            guard let ex = catalog[lift.key] else { fatalError("Unknown exercise \(lift.key)") }
            let entry = ExerciseEntry(order: i, exercise: ex, restSeconds: 120)
            context.insert(entry)
            entry.session = s
            if let w = lift.warmUp {
                let set = WorkoutSet(index: 1, type: .warmUp, plannedLoadKg: w.0, plannedReps: w.1)
                context.insert(set)
                set.entry = entry
                if status.isFinished { set.status = .done; set.actualLoadKg = w.0; set.actualReps = w.1 }
            }
            for (j, w) in lift.sets.enumerated() {
                let set = WorkoutSet(index: j + 1, type: .working, plannedLoadKg: w.load, plannedReps: w.target)
                context.insert(set)
                set.entry = entry
                if status.isFinished, let reps = w.actual {
                    set.status = .done
                    set.actualLoadKg = w.load
                    set.actualReps = reps
                    set.repsInReserve = w.rir
                    set.loggedAt = date.addingTimeInterval(18 * 3600 + Double(j) * 180)
                }
            }
        }
        s.status = status
        if status.isFinished {
            s.startedAt = date.addingTimeInterval(18 * 3600)
            s.endedAt = s.startedAt?.addingTimeInterval(Double(minutes) * 60)
            s.durationMin = minutes
            s.effort = effort
        }
        return s
    }

    /// Another sport, as Apple Health imports it.
    @discardableResult
    func activity(_ date: Date, _ name: String, minutes: Int, effort: Int, avgHR: Double? = nil) -> Session {
        let s = Session(date: date, kind: .activity, title: name, activityType: name, status: .done, source: .appleHealth,
                        plannedDurationMin: minutes)
        s.durationMin = minutes
        s.effort = effort
        s.avgHeartRate = avgHR
        context.insert(s)
        return s
    }

    func save() { try? context.save() }
}

/// Apple Health stand-in for scenarios.
@MainActor
struct FixedHealth: CoachHealthSource {
    var recovery: RecoverySnapshot
    var days: [DayRecovery] = []
    func dailyRecovery(days count: Int, now: Date) async -> [DayRecovery] { Array(days.suffix(count)) }
}
