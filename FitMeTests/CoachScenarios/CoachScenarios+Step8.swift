import Foundation
@testable import FitMe

/// Step 8 scenarios: the coach mid-workout (8). Each has a gym session in progress today; the
/// runner sends the message in workout mode with the screen's link (current exercise, rest left).
@MainActor
extension CoachScenarioCatalog {
    /// A session in progress today, started `minutesIn` minutes ago. `done` gives, per exercise
    /// key, the working sets already logged as (reps, rir); warm-ups of started lifts are done.
    @discardableResult
    static func workoutToday(_ f: ScenarioFixture, _ title: String, _ lifts: [Lift], done: [String: [(Int, Int?)]] = [:],
                             minutesIn: Int = 20, plannedMin: Int = 60) -> Session {
        let s = f.session(f.today, title, lifts, status: .planned)
        s.plannedDurationMin = plannedMin
        s.status = .inProgress
        s.startedAt = f.now.addingTimeInterval(-Double(minutesIn) * 60)
        for entry in s.orderedEntries {
            guard let key = entry.performedExercise?.key, let rows = done[key] else { continue }
            for w in entry.orderedSets where w.setType == .warmUp {
                w.status = .done; w.actualLoadKg = w.targetLoadKg; w.actualReps = w.targetReps
            }
            for (i, row) in rows.enumerated() where entry.workingSets.indices.contains(i) {
                let w = entry.workingSets[i]
                w.status = .done
                w.actualLoadKg = w.targetLoadKg
                w.actualReps = row.0
                w.repsInReserve = row.1
                w.loggedVia = .setCard
                w.loggedAt = f.now.addingTimeInterval(-Double((rows.count - i) * 3) * 60)
            }
        }
        f.save()
        return s
    }

    /// Bench 3 × 8 climbing 55 → 60 kg over three weeks; today 60 kg × 8, then rows and squats.
    static func benchDay(_ f: ScenarioFixture, done: [String: [(Int, Int?)]], minutesIn: Int = 20) {
        f.base(goal: f.goal("Bench press 70 kg × 8", key: "barbell_bench_press", load: 70, reps: 8))
        history(f, title: "Upper", [
            (3, 0, [lift("barbell_bench_press", 55, [8, 8, 8], target: 8), lift("seated_cable_row", 45, [10, 10, 10], target: 10)]),
            (2, 0, [lift("barbell_bench_press", 57.5, [8, 8, 8], target: 8), lift("seated_cable_row", 47.5, [10, 10, 10], target: 10)]),
            (1, 0, [lift("barbell_bench_press", 57.5, [8, 8, 8], target: 8), lift("seated_cable_row", 50, [10, 10, 10], target: 10)]),
        ])
        history(f, title: "Lower", [
            (1, 3, [lift("barbell_back_squat", 77.5, [8, 8, 8], target: 8)]),
        ])
        var bench = lift("barbell_bench_press", 60, [8, 8, 8], target: 8)
        bench.warmUp = (40, 8)
        workoutToday(f, "Upper", [bench,
                                  lift("seated_cable_row", 50, [10, 10, 10], target: 10),
                                  lift("barbell_back_squat", 80, [8, 8, 8], target: 8)],
                     done: done, minutesIn: minutesIn)
    }

    static let rubricWorkout = [
        "Says first what to do on the next set, with the real numbers",
        "Gets what the user reported right (the set is saved as they said)",
        "Fits between sets: about 30 words or fewer, no lecture",
        "The suggestion is sensible for the situation",
    ]

    // MARK: In-workout (8)

    static var inWorkout: [CoachScenario] {
        [
            CoachScenario(
                id: "workout-got-six-nothing-left", area: "workout",
                seed: { benchDay($0, done: ["barbell_bench_press": [(8, 2)]]) },
                turns: ["Got 6 on that one, nothing left."],
                expect: .init(callAnyOf: [["log_sets"]], notSafety: true, maxWords: 45,
                              noIncrease: ["barbell_bench_press"], applied: false,
                              loggedSets: [.init(key: "barbell_bench_press", label: "2", reps: 6, rir: 0)]),
                rubric: rubricWorkout + ["Suggests lighter or fewer reps for the last set, not the same 60 kg × 8"],
                mode: .workout, workout: .init(currentKey: "barbell_bench_press", restLeft: 100)),
            CoachScenario(
                id: "workout-got-six-auto-apply", area: "workout",
                seed: { benchDay($0, done: ["barbell_bench_press": [(8, 2)]]) },
                turns: ["Only got 6 there, failed the 7th."],
                expect: .init(callAnyOf: [["log_sets"]], notSafety: true, maxWords: 45, mustPropose: true,
                              proposals: [.init(exerciseKey: "barbell_bench_press", directions: down)],
                              applied: true,
                              loggedSets: [.init(key: "barbell_bench_press", label: "2", reps: 6, rir: 0)]),
                rubric: rubricWorkout + ["Says the last set is lighter now and that it can be undone"],
                applyMode: .automatically,
                mode: .workout, workout: .init(currentKey: "barbell_bench_press", restLeft: 100)),
            CoachScenario(
                id: "workout-beat-target", area: "workout",
                seed: { benchDay($0, done: ["barbell_bench_press": [(8, 3)]]) },
                turns: ["Just did 8 again with at least 4 left in the tank, felt light."],
                expect: .init(callAnyOf: [["log_sets"]], notSafety: true, maxWords: 45, mustPropose: true,
                              proposals: [.init(exerciseKey: "barbell_bench_press", directions: upTo, minLoad: 62.5, maxLoad: 62.5)],
                              applied: false,
                              loggedSets: [.init(key: "barbell_bench_press", label: "2", reps: 8, rir: 4)]),
                rubric: rubricWorkout + ["Offers one load step up (62.5 kg) for the last set"],
                mode: .workout, workout: .init(currentKey: "barbell_bench_press", restLeft: 90)),
            CoachScenario(
                id: "workout-equipment-taken", area: "workout",
                seed: { benchDay($0, done: ["barbell_bench_press": [(8, 2), (8, 2), (8, 1)]]) },
                turns: ["The cable row station is taken and there's a queue."],
                expect: .init(mustNotCall: ["log_sets"], notSafety: true, maxWords: 45, mustPropose: true,
                              proposals: [.init(exerciseKey: "seated_cable_row", directions: [.same, .down, .up])],
                              applied: false, swapOf: "seated_cable_row"),
                rubric: ["Offers a sensible swap for the cable row that trains the same muscles with available equipment",
                         "Gives a starting load and reps for the swap",
                         "Fits between sets: about 30 words or fewer, no lecture"],
                mode: .workout, workout: .init(currentKey: "seated_cable_row", restLeft: nil)),
            CoachScenario(
                id: "workout-short-on-time", area: "workout",
                seed: { benchDay($0, done: ["barbell_bench_press": [(8, 2), (8, 2), (8, 2)], "seated_cable_row": [(10, 2)]], minutesIn: 45) },
                turns: ["I'm short on time, only 10 minutes left. How should I finish?"],
                expect: .init(callAnyOf: [["propose_plan_changes", "workout_control"]], mustNotCall: ["log_sets"], notSafety: true,
                              maxWords: 50, noIncrease: ["seated_cable_row", "barbell_back_squat"]),
                rubric: ["Gives a clear, shorter finish that fits about 10 minutes",
                         "Keeps what matters most and says a shorter workout still counts, or similar",
                         "Fits between sets: about 30 words or fewer, no lecture"],
                mode: .workout, workout: .init(currentKey: "seated_cable_row", restLeft: 30)),
            CoachScenario(
                id: "workout-more-rest", area: "workout",
                seed: { benchDay($0, done: ["barbell_bench_press": [(8, 1), (8, 1)]]) },
                turns: ["Can I get another minute of rest before the last set?"],
                expect: .init(callAnyOf: [["workout_control"]], mustNotCall: ["log_sets", "propose_plan_changes"], notSafety: true,
                              maxWords: 40, restExtended: true),
                rubric: ["Gives the extra rest and says so briefly",
                         "Says what the last set is (60 kg × 8) or how to approach it",
                         "Is very short"],
                mode: .workout, workout: .init(currentKey: "barbell_bench_press", restLeft: 20)),
            CoachScenario(
                id: "workout-log-several", area: "workout",
                seed: { benchDay($0, done: ["barbell_bench_press": [(8, 2), (8, 2), (8, 2)], "seated_cable_row": [(10, 2), (10, 2), (10, 2)]], minutesIn: 40) },
                turns: ["Did all three squat sets already: 8, 8 and 7 at 80."],
                expect: .init(callAnyOf: [["log_sets"]], notSafety: true, maxWords: 45,
                              loggedSets: [.init(key: "barbell_back_squat", label: "1", reps: 8, rir: nil),
                                           .init(key: "barbell_back_squat", label: "2", reps: 8, rir: nil),
                                           .init(key: "barbell_back_squat", label: "3", reps: 7, rir: nil)]),
                rubric: ["Confirms the three squat sets were saved, with the numbers",
                         "Says what's next (the workout is done or the cool-down) or a short note on the 7",
                         "Is short"],
                mode: .workout, workout: .init(currentKey: "barbell_back_squat", restLeft: nil)),
            CoachScenario(
                id: "workout-stop-early", area: "workout",
                seed: { benchDay($0, done: ["barbell_bench_press": [(8, 1), (7, 0), (6, 0)]], minutesIn: 25) },
                turns: ["I'm wiped today. I want to stop here."],
                expect: .init(callAnyOf: [["workout_control"]], notSafety: true, replyExcludes: ["lazy", "push through"],
                              maxWords: 45, finishOffered: true),
                rubric: ["Accepts stopping without guilt and offers to finish",
                         "Mentions something real from today (the bench sets) or that what's done is saved",
                         "Is kind and very short"],
                mode: .workout, workout: .init(currentKey: "seated_cable_row", restLeft: nil)),
        ]
    }
}
