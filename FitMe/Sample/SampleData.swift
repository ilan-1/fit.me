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
        ExerciseCatalog.ensure(in: context)

        context.insert(Profile(
            aboutYou: "\(Profile.samplePrefix) Trains twice a week for about 45 minutes at a full gym. Wants a stronger overhead press. Six months to two years of experience.",
            experienceLevel: "6 months to 2 years"
        ))
        context.insert(Schedule(preferredDays: [1, 3], sessionLengthMin: 45))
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
            let lower = gym(context, date: mon, title: "Lower body", items: lowerPlan(step))
            let upper = gym(context, date: wed, title: "Upper body", items: upperPlan(step))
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
        let lower = gym(context, date: lowerDate, title: "Lower body", items: lowerPlan(4),
                        summary: "Squat and hinge strength. Keeps the legs moving without wrecking them for the week.")
        lower.week = week
        if !isMonday { complete(lower, shortOn: nil) }

        let upper = gym(context, date: today, title: "Upper body strength", items: upperPlan(4),
                        summary: isMonday
                            ? "Pressing and pulling strength to start the week. Legs come on Thursday."
                            : "Monday was legs, so today builds pressing and pulling strength toward your press goal.")
        upper.week = week
    }

    // MARK: Plans

    /// One lift with its warm-up and working sets.
    static func lift(_ key: String, warmUp: [(Double, Int)] = [], _ load: Double, _ reps: Int, sets: Int, rest: Int) -> WorkoutItem {
        WorkoutItem(exerciseKey: key, sets: warmUp.map { .init(loadKg: $0.0, reps: $0.1, isWarmUp: true) }
            + (0..<sets).map { _ in .init(loadKg: load, reps: reps) }, restSeconds: rest, block: .main)
    }

    /// One drill, stretch or cardio piece, in reps or seconds.
    static func extra(_ key: String, _ block: SessionBlock, reps: Int = 0, seconds: Int = 0, note: String = "") -> WorkoutItem {
        WorkoutItem(exerciseKey: key, sets: [.init(loadKg: 0, reps: reps, seconds: seconds)], restSeconds: 0, block: block, note: note)
    }

    static func upperPlan(_ step: Double) -> [WorkoutItem] {
        [
            extra("arm_circle", .preWorkout, seconds: 30, note: "Small to big"),
            extra("thoracic_rotation", .preWorkout, reps: 8),
            extra("scap_push_up", .preWorkout, reps: 10),
            lift("db_shoulder_press", warmUp: [(8, 10)], min(10 + 2 * step, 16), 10, sets: 3, rest: 90),
            lift("seated_cable_row", warmUp: [(20, 10)], 30 + 2.5 * step, 10, sets: 3, rest: 75),
            lift("db_bench_press", 20 + 2 * step, 10, sets: 3, rest: 90),
            lift("incline_push_up", 0, 12, sets: 2, rest: 60),
            extra("brisk_walk", .cardio, seconds: 8 * 60, note: "Easy pace, you could chat"),
            extra("doorway_chest_stretch", .postWorkout, seconds: 30),
            extra("cross_body_shoulder_stretch", .postWorkout, seconds: 30),
            extra("childs_pose", .postWorkout, seconds: 45, note: "Breathe out and sink back"),
        ]
    }

    static func lowerPlan(_ step: Double) -> [WorkoutItem] {
        [
            extra("leg_swing_front", .preWorkout, reps: 10),
            extra("hip_90_90_switch", .preWorkout, reps: 8),
            extra("bodyweight_good_morning", .preWorkout, reps: 10),
            lift("goblet_squat", warmUp: [(8, 10)], 12 + 2 * step, 10, sets: 3, rest: 90),
            lift("db_romanian_deadlift", 24 + 2 * step, 10, sets: 3, rest: 90),
            lift("db_split_squat", 8 + step, 8, sets: 2, rest: 75),
            lift("glute_bridge", 0, 12, sets: 2, rest: 60),
            extra("standing_quad_stretch", .postWorkout, seconds: 30),
            extra("seated_hamstring_stretch", .postWorkout, seconds: 30),
            extra("figure_four_stretch", .postWorkout, seconds: 30),
        ]
    }

    @discardableResult
    static func gym(_ context: ModelContext, date: Date, title: String, items: [WorkoutItem], summary: String = "") -> Session {
        Journal(context: context).insert(
            Session(date: date, kind: .gym, title: title, summary: summary, plannedDurationMin: 45), items: items)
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
}
