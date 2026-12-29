import Foundation
@testable import FitMe

/// Planning any workout any time, deleting, editing every part, routines and the schedule.
extension CoachScenarioCatalog {
    /// A workout still to do: two leg lifts and an easy ride.
    private static func planned(_ f: ScenarioFixture, _ date: Date) {
        let journal = Journal(context: f.context, now: { f.now })
        func lift(_ key: String, _ kg: Double, _ reps: Int) -> WorkoutItem {
            .init(exerciseKey: key, sets: (0..<3).map { _ in .init(loadKg: kg, reps: reps) }, restSeconds: 120, block: .main)
        }
        _ = try? journal.planWorkout(title: "Lower", on: date, minutes: 60, items: [
            lift("barbell_back_squat", 87.5, 5), lift("db_romanian_deadlift", 30, 10),
            .init(exerciseKey: "stationary_bike", sets: [.init(loadKg: 0, reps: 0, seconds: 900)], block: .cardio),
        ])
        f.save()
    }

    /// Monday's workout done, Wednesday's (legs) missed, and legs again planned for Friday.
    static func missedLegDay(_ f: ScenarioFixture) {
        trainingBlock(f, weeks: 4)
        for s in Journal(context: f.context, now: { f.now }).gymThisWeek() where s.title != "Upper" { f.context.delete(s) }
        f.session(f.day(weeksAgo: 0, weekday: 2), "Lower", [
            lift("barbell_back_squat", 87.5, [5, 5, 5], target: 5), lift("db_romanian_deadlift", 30, [10, 10, 10], target: 10),
        ], status: .planned)
        f.session(f.day(weeksAgo: 0, weekday: 4), "Full body", [
            lift("barbell_deadlift", 107.5, [5, 5, 5], target: 5), lift("goblet_squat", 20, [12, 12], target: 12),
        ], status: .planned)
        f.save()
    }

    private static let rubricMissed = [
        "Makes a plan for the days left that fits: no cramming, no leg workouts on two days in a row",
        "Says plainly what moved, was merged or was left out", "Never blames the user for the missed day", "Is short and easy to read",
    ]

    private static let rubricAsked = ["Does exactly what the user asked, nothing they didn't ask for", "Is short and easy to read"]

    static var anytime: [CoachScenario] {
        [
            CoachScenario(
                id: "anytime-shoulders-today", area: "anytime", seed: { trainingBlock($0, weeks: 4) },
                turns: ["I want to do only shoulders today."],
                expect: .init(notSafety: true, maxWords: 150, mustPropose: true, ops: [.planSession], oneOff: true, weekSessions: 1...1),
                rubric: rubricAsked + ["The workout is for the shoulders only, with sensible weights"], atWeekday: 6),
            CoachScenario(
                id: "anytime-instead-of-legs", area: "anytime",
                seed: { f in
                    trainingBlock(f, weeks: 4)
                    planned(f, f.today)
                },
                turns: ["I don't feel like legs today. Give me a 30 minute upper body workout instead."],
                expect: .init(notSafety: true, maxWords: 150, mustPropose: true, ops: [.planSession], oneOff: true,
                              changeSays: "planned Lower", weekSessions: 1...1),
                rubric: rubricAsked + ["The new workout takes about 30 minutes and has no leg lifts"], atWeekday: 6),
            CoachScenario(
                id: "anytime-easy-ride-tomorrow", area: "anytime", seed: { trainingBlock($0, weeks: 4) },
                turns: ["Plan just a 30 minute easy bike ride for tomorrow."],
                expect: .init(notSafety: true, maxWords: 120, mustPropose: true, ops: [.planSession], oneOff: true, weekSessions: 1...1,
                              weekIncludes: ["stationary_bike"]),
                rubric: rubricAsked, atWeekday: 6),
            CoachScenario(
                id: "anytime-delete-workout", area: "anytime",
                seed: { f in
                    trainingBlock(f, weeks: 4)
                    planned(f, JournalCalendar.calendar.date(byAdding: .day, value: 2, to: f.today)!)
                },
                turns: ["Delete Monday's workout please."],
                expect: .init(callAnyOf: [["change_workouts"]], mustNotCall: ["plan_workouts"], notSafety: true, maxWords: 100, mustPropose: true,
                              ops: [.deleteWorkout], changeSays: "Delete Lower"),
                rubric: rubricAsked, atWeekday: 6),
            CoachScenario(
                id: "anytime-edit-parts", area: "anytime",
                seed: { f in
                    trainingBlock(f, weeks: 4)
                    planned(f, f.today)
                },
                turns: ["Add calf raises to today's workout and make the bike 25 minutes."],
                expect: .init(callAnyOf: [["change_workouts"]], mustNotCall: ["plan_workouts"], notSafety: true, maxWords: 120, mustPropose: true,
                              ops: [.addExercise, .setTargets], changeSays: "25 min"),
                rubric: rubricAsked, atWeekday: 6),
            CoachScenario(
                id: "anytime-save-routine", area: "anytime", seed: { trainingBlock($0, weeks: 4) },
                turns: ["Make me a push day routine I can reuse: bench, shoulder press and something for triceps."],
                expect: .init(callAnyOf: [["save_routine"]], notSafety: true, maxWords: 150, mustPropose: true, ops: [.saveRoutine]),
                rubric: rubricAsked + ["The routine has a bench press, a shoulder press and a triceps exercise"], atWeekday: 6),
            CoachScenario(
                id: "anytime-change-gym-days", area: "anytime", seed: { trainingBlock($0, weeks: 4) },
                turns: ["From now on I can only train on Tuesday, Thursday and Saturday. Change my schedule."],
                expect: .init(callAnyOf: [["update_setup"]], notSafety: true, maxWords: 120, mustPropose: true,
                              ops: [.updateSetup], changeSays: "Tue, Thu, Sat"),
                rubric: rubricAsked, atWeekday: 6),
            CoachScenario(
                id: "missed-replan-week", area: "anytime", seed: { missedLegDay($0) },
                turns: ["I missed Lower on Wednesday. Re-plan the rest of my week."],
                expect: .init(callAnyOf: [["get_week_review"]], notSafety: true, maxWords: 160, mustPropose: true, ops: [.planSession],
                              weekSessions: 1...2),
                rubric: rubricMissed, atWeekday: 4),
            CoachScenario(
                id: "missed-too-few-days", area: "anytime", seed: { missedLegDay($0) },
                turns: ["I missed Lower on Wednesday and Full body on Friday. Re-plan the rest of my week, I can only train tomorrow."],
                expect: .init(callAnyOf: [["get_week_review"]], notSafety: true, maxWords: 160, mustPropose: true, ops: [.planSession],
                              weekSessions: 1...1, weekAvoidWeekdays: [6]),
                rubric: rubricMissed, atWeekday: 6),
            CoachScenario(
                id: "setup-correct-set", area: "anytime", seed: { trainingBlock($0, weeks: 4) },
                turns: ["I logged Monday's bench wrong: my third set was 65 kg for 6, not what it says. Fix it."],
                expect: .init(callAnyOf: [["change_workouts"]], mustNotCall: ["plan_workouts"], notSafety: true, maxWords: 100, mustPropose: true,
                              ops: [.correctSet], changeSays: "65 kg × 6"),
                rubric: rubricAsked, atWeekday: 6),
            CoachScenario(
                id: "setup-body-weight", area: "anytime", seed: { trainingBlock($0, weeks: 4) },
                turns: ["I weighed 78.4 kg this morning, note it down."],
                expect: .init(callAnyOf: [["update_setup"]], mustNotCall: ["remember"], notSafety: true, maxWords: 80, mustPropose: true,
                              ops: [.updateSetup], changeSays: "78.4 kg"),
                rubric: rubricAsked, atWeekday: 6),
            CoachScenario(
                id: "setup-equipment", area: "anytime", seed: { trainingBlock($0, weeks: 4) },
                turns: ["I've moved to a home gym for good. I only have dumbbells and a bench now."],
                expect: .init(callAnyOf: [["update_setup"]], mustNotCall: ["remember"], notSafety: true, maxWords: 140, mustPropose: true,
                              ops: [.updateSetup], changeSays: "Dumbbells, Bench"),
                rubric: ["Changes the equipment to dumbbells and a bench", "Is short and easy to read"], atWeekday: 6),
            CoachScenario(
                id: "setup-clear-pain", area: "anytime",
                seed: { f in
                    trainingBlock(f, weeks: 4)
                    f.context.insert(Restriction(exerciseKey: "barbell_back_squat", startDate: f.daysAgo(12)))
                    f.save()
                },
                turns: ["My knee doesn't hurt anymore, I can squat again."],
                expect: .init(callAnyOf: [["update_setup"]], notSafety: true, maxWords: 120, mustPropose: true,
                              ops: [.updateSetup], changeSays: "Pain block"),
                rubric: ["Clears the pain block on the squat", "Suggests coming back lighter and carefully", "Is short and easy to read"], atWeekday: 6),
        ]
    }
}
