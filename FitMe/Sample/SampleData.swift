import Foundation
import SwiftData

/// A sample user, for exploring the app without doing onboarding (and for tests).
/// Two gym days a week (lower body Monday, upper body today), four weeks of history,
/// goal: dumbbell shoulder press 20 kg × 10. No other sport is assumed; other
/// activities arrive from Apple Health.
@MainActor
enum SampleData {
    static func seedIfNeeded(_ context: ModelContext, now: Date = .now) {
        let count = (try? context.fetchCount(FetchDescriptor<Profile>())) ?? 0
        guard count == 0 else { return }
        seed(context, now: now)
        try? context.save()
    }

    static func seed(_ context: ModelContext, now: Date = .now) {
        let cal = JournalCalendar.calendar
        let today = cal.startOfDay(for: now)
        let catalog = ExerciseCatalog.ensure(in: context)

        context.insert(Profile(
            aboutYou: "\(Profile.samplePrefix) Trains twice a week for about 45 minutes at a full gym. Wants a stronger overhead press. Six months to two years of experience.",
            experienceLevel: "6 months to 2 years"
        ))
        context.insert(Schedule(gymDaysPerWeek: 2, preferredDays: [1, 3], sessionLengthMin: 45))
        context.insert(EquipmentProfile(
            name: "Gym",
            equipment: ["dumbbells", "cable", "barbell", "bench", "bodyweight"],
            loadSteps: [LoadStep(equipment: "dumbbells", stepKg: 2), LoadStep(equipment: "cable", stepKg: 2.5),
                        LoadStep(equipment: "barbell", stepKg: 2.5)]
        ))
        context.insert(Goal(
            statement: "Dumbbell shoulder press 20 kg × 10",
            exerciseKey: "db_shoulder_press", targetLoadKg: 20, targetReps: 10,
            startDate: cal.date(byAdding: .weekOfYear, value: -4, to: today)!,
            reviewDate: cal.date(byAdding: .weekOfYear, value: 6, to: today)!
        ))

        let thisWeek = JournalCalendar.weekStart(for: today)

        // Four weeks of history. Loads creep up; the last upper session fell short on press.
        for back in (1...4).reversed() {
            let start = cal.date(byAdding: .weekOfYear, value: -back, to: thisWeek)!
            let week = TrainingWeek(startDate: start, focus: "Build working weights at 2–3 reps in reserve.")
            context.insert(week)
            let step = Double(4 - back) // 0, 1, 2, 3
            let mon = cal.date(byAdding: .day, value: 0, to: start)!
            let wed = cal.date(byAdding: .day, value: 2, to: start)!
            let lower = gym(context, catalog, date: mon, title: "Lower body", plan: lowerPlan(step))
            let upper = gym(context, catalog, date: wed, title: "Upper body", plan: upperPlan(step))
            addExtras(context, catalog, to: lower, lower: true)
            addExtras(context, catalog, to: upper, lower: false)
            for s in [lower, upper] {
                s.week = week
                complete(s, shortOn: back == 1 ? "db_shoulder_press" : nil)
            }
        }

        // This week.
        let week = TrainingWeek(startDate: thisWeek, focus: "Repeat 16 kg on the press until all 10 reps are there, then add weight.")
        context.insert(week)
        let weekday = cal.component(.weekday, from: today) // 1 = Sunday … 7 = Saturday
        let isMonday = weekday == 2
        let lowerDate = isMonday ? cal.date(byAdding: .day, value: 3, to: today)! : thisWeek
        let lower = gym(context, catalog, date: lowerDate, title: "Lower body", plan: lowerPlan(4),
                        summary: "Squat and hinge strength. Keeps the legs moving without wrecking them for the week.")
        lower.week = week
        addExtras(context, catalog, to: lower, lower: true)
        if !isMonday { complete(lower, shortOn: nil) }

        let upper = gym(context, catalog, date: today, title: "Upper body strength", plan: upperPlan(4),
                        summary: isMonday
                            ? "Pressing and pulling strength to start the week. Legs come on Thursday."
                            : "Monday was legs, so today builds pressing and pulling strength toward your press goal.")
        upper.week = week
        addExtras(context, catalog, to: upper, lower: false)
    }

    /// Pre-workout mobility, a short cardio finisher and post-workout stretches, as the coach plans them.
    static func addExtras(_ context: ModelContext, _ catalog: [String: Exercise], to session: Session, lower: Bool) {
        typealias A = PlanProposal.ActivityPart
        let pre: [A] = lower
            ? [.init(key: "leg_swing_front", rounds: 1, reps: 10, restSeconds: 0, note: ""),
               .init(key: "hip_90_90_switch", rounds: 1, reps: 8, restSeconds: 0, note: ""),
               .init(key: "bodyweight_good_morning", rounds: 1, reps: 10, restSeconds: 0, note: "")]
            : [.init(key: "arm_circle", rounds: 1, seconds: 30, restSeconds: 0, note: "Small to big"),
               .init(key: "thoracic_rotation", rounds: 1, reps: 8, restSeconds: 0, note: ""),
               .init(key: "scap_push_up", rounds: 1, reps: 10, restSeconds: 0, note: "")]
        let cardio: [A] = lower ? [] : [.init(key: "brisk_walk", rounds: 1, seconds: 8 * 60, restSeconds: 0,
                                              note: "Easy pace, you could chat")]
        let post: [A] = lower
            ? [.init(key: "standing_quad_stretch", rounds: 1, seconds: 30, restSeconds: 0, note: ""),
               .init(key: "seated_hamstring_stretch", rounds: 1, seconds: 30, restSeconds: 0, note: ""),
               .init(key: "figure_four_stretch", rounds: 1, seconds: 30, restSeconds: 0, note: "")]
            : [.init(key: "doorway_chest_stretch", rounds: 1, seconds: 30, restSeconds: 0, note: ""),
               .init(key: "cross_body_shoulder_stretch", rounds: 1, seconds: 30, restSeconds: 0, note: ""),
               .init(key: "childs_pose", rounds: 1, seconds: 45, restSeconds: 0, note: "Breathe out and sink back")]
        let journal = Journal(context: context)
        journal.addActivities(pre, block: .preWorkout, to: session, catalog: catalog)
        journal.addActivities(cardio, block: .cardio, to: session, catalog: catalog)
        journal.addActivities(post, block: .postWorkout, to: session, catalog: catalog)
    }

    // MARK: Plans

    struct PlannedExercise {
        var key: String
        var warmUps: [(Double, Int)]
        var working: [(Double, Int)]
        var rest: Int
    }

    static func upperPlan(_ step: Double) -> [PlannedExercise] {
        [
            PlannedExercise(key: "db_shoulder_press", warmUps: [(8, 10)], working: Array(repeating: (min(10 + 2 * step, 16), 10), count: 3), rest: 90),
            PlannedExercise(key: "seated_cable_row", warmUps: [(20, 10)], working: Array(repeating: (30 + 2.5 * step, 10), count: 3), rest: 75),
            PlannedExercise(key: "db_bench_press", warmUps: [], working: Array(repeating: (20 + 2 * step, 10), count: 3), rest: 90),
            PlannedExercise(key: "incline_push_up", warmUps: [], working: Array(repeating: (0, 12), count: 2), rest: 60),
        ]
    }

    static func lowerPlan(_ step: Double) -> [PlannedExercise] {
        [
            PlannedExercise(key: "goblet_squat", warmUps: [(8, 10)], working: Array(repeating: (12 + 2 * step, 10), count: 3), rest: 90),
            PlannedExercise(key: "db_romanian_deadlift", warmUps: [], working: Array(repeating: (24 + 2 * step, 10), count: 3), rest: 90),
            PlannedExercise(key: "db_split_squat", warmUps: [], working: Array(repeating: (8 + step, 8), count: 2), rest: 75),
            PlannedExercise(key: "glute_bridge", warmUps: [], working: Array(repeating: (0, 12), count: 2), rest: 60),
        ]
    }

    @discardableResult
    static func gym(_ context: ModelContext, _ catalog: [String: Exercise], date: Date, title: String,
                    plan: [PlannedExercise], summary: String = "") -> Session {
        let session = Session(date: date, kind: .gym, title: title, summary: summary, plannedDurationMin: 45)
        context.insert(session)
        for (i, p) in plan.enumerated() {
            guard let ex = catalog[p.key] else { continue }
            let entry = ExerciseEntry(order: i, exercise: ex, restSeconds: p.rest)
            context.insert(entry)
            entry.session = session
            for (j, w) in p.warmUps.enumerated() {
                let s = WorkoutSet(index: j + 1, type: .warmUp, plannedLoadKg: w.0, plannedReps: w.1)
                context.insert(s)
                s.entry = entry
            }
            for (j, w) in p.working.enumerated() {
                let s = WorkoutSet(index: j + 1, type: .working, plannedLoadKg: w.0, plannedReps: w.1)
                context.insert(s)
                s.entry = entry
            }
        }
        return session
    }

    /// Marks a past session as done, as if it had been logged set by set.
    static func complete(_ session: Session, shortOn key: String?) {
        let start = session.date.addingTimeInterval(18 * 3600)
        session.status = .done
        session.startedAt = start
        session.endedAt = start.addingTimeInterval(46 * 60)
        session.durationMin = 46
        session.effort = 7
        for entry in session.orderedEntries {
            let short = entry.performedExercise?.key == key
            for (i, set) in entry.orderedSets.enumerated() {
                set.status = .done
                set.actualLoadKg = set.targetLoadKg
                set.actualReps = short && set.setType == .working ? max(set.targetReps - i, 1) : set.targetReps
                if set.isTimed { set.actualSeconds = set.targetSeconds }
                set.repsInReserve = set.setType == .working && entry.isStrength ? (short ? 0 : 2) : nil
                set.loggedVia = .setCard
                set.loggedAt = start.addingTimeInterval(Double(i) * 180)
            }
        }
    }

    // MARK: Catalog

    /// A fresh, unsaved copy of the whole exercise catalog, keyed by exercise key.
    static func makeCatalog() -> [String: Exercise] { ExerciseCatalog.make() }
}
