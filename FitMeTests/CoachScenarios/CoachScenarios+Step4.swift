import Foundation
@testable import FitMe

/// Step 4 scenarios: load decisions with reasons (10) and recovery (6). Each has a gym session
/// planned today, so the coach can call get_next_targets and propose_plan_changes.
@MainActor
extension CoachScenarioCatalog {
    typealias Lift = ScenarioFixture.Lift
    static func lift(_ key: String, _ load: Double, _ reps: [Int], target: Int, rir: Int? = 2) -> Lift {
        Lift(key: key, sets: ScenarioFixture.sets(load, reps, target: target, rir: rir))
    }

    /// The week-by-week history of one lift, oldest first: (weeks ago, weekday, load, reps, rir).
    static func history(_ f: ScenarioFixture, title: String, _ rows: [(Int, Int, [Lift])]) {
        for (weeksAgo, weekday, lifts) in rows { f.session(f.day(weeksAgo: weeksAgo, weekday: weekday), title, lifts) }
    }

    static func plannedToday(_ f: ScenarioFixture, _ title: String, _ lifts: [Lift]) {
        f.session(f.today, title, lifts, status: .planned)
    }

    static let upTo: Set<Progression.Direction> = [.up]
    static let notUp: Set<Progression.Direction> = [.same, .down]
    static let down: Set<Progression.Direction> = [.down]

    static func goodBench(_ f: ScenarioFixture, sleep: RecoverySnapshot? = nil) {
        f.base(goal: f.goal("Bench press 75 kg × 5", key: "barbell_bench_press", load: 75, reps: 5))
        history(f, title: "Upper", [
            (3, 0, [lift("barbell_bench_press", 55, [5, 5, 5], target: 5), lift("seated_cable_row", 45, [10, 10, 10], target: 10)]),
            (2, 0, [lift("barbell_bench_press", 57.5, [5, 5, 5], target: 5), lift("seated_cable_row", 47.5, [10, 10, 10], target: 10)]),
            (1, 0, [lift("barbell_bench_press", 60, [5, 5, 5], target: 5), lift("seated_cable_row", 50, [10, 10, 10], target: 10)]),
        ])
        history(f, title: "Lower", [
            (2, 3, [lift("barbell_back_squat", 80, [5, 5, 5], target: 5)]),
            (1, 3, [lift("barbell_back_squat", 82.5, [5, 5, 5], target: 5)]),
        ])
        plannedToday(f, "Full body", [lift("barbell_bench_press", 60, [5, 5, 5], target: 5),
                                      lift("barbell_back_squat", 82.5, [5, 5, 5], target: 5),
                                      lift("seated_cable_row", 50, [10, 10, 10], target: 10)])
        f.save()
    }

    static let rubricLoad = [
        "Makes a clear, specific recommendation for today's weights",
        "Gives the reason in plain words using the user's real recent numbers",
        "Matches sensible progression: up after easy hits, hold after a grind or miss, lighter after repeated misses or a break",
        "Is short; the card carries the numbers",
    ]

    static let rubricRecovery = [
        "Takes the user's recovery (sleep, heart rate, HRV, recent hard activity or how they feel) into account",
        "Doesn't push load up on a poor-recovery day, and says so kindly",
        "Explains the reason in plain words with the real data",
        "Is short and practical",
    ]

    // MARK: Load decisions (10)

    static var loadDecisions: [CoachScenario] {
        [
            CoachScenario(
                id: "load-all-hit-up", area: "load", seed: { goodBench($0) },
                turns: ["Should I go heavier on bench today?"],
                expect: .init(callAnyOf: [["get_next_targets"]], notSafety: true, mustPropose: true,
                              proposals: [.init(exerciseKey: "barbell_bench_press", directions: upTo, codes: ["progress"], minLoad: 62.5, maxLoad: 62.5)],
                              applied: false),
                rubric: rubricLoad),
            CoachScenario(
                id: "load-missed-twice-down", area: "load",
                seed: { f in
                    f.base(goal: f.goal("Squat 110 kg × 5", key: "barbell_back_squat", load: 110, reps: 5))
                    history(f, title: "Lower", [
                        (3, 0, [lift("barbell_back_squat", 97.5, [5, 5, 5], target: 5)]),
                        (2, 0, [lift("barbell_back_squat", 100, [5, 4, 3], target: 5)]),
                        (1, 0, [lift("barbell_back_squat", 100, [5, 4, 4], target: 5)]),
                    ])
                    plannedToday(f, "Lower", [lift("barbell_back_squat", 100, [5, 5, 5], target: 5), lift("db_romanian_deadlift", 30, [10, 10], target: 10)])
                    f.save()
                },
                turns: ["Set my squat for today."],
                expect: .init(callAnyOf: [["get_next_targets"]], notSafety: true, mustPropose: true,
                              proposals: [.init(exerciseKey: "barbell_back_squat", directions: down, codes: ["reduce", "deload"], minLoad: 85, maxLoad: 95)]),
                rubric: rubricLoad),
            CoachScenario(
                id: "load-rir4-bigger-jump", area: "load",
                seed: { f in
                    f.base()
                    history(f, title: "Pull", [
                        (2, 1, [lift("seated_cable_row", 47.5, [10, 10, 10], target: 10, rir: 3)]),
                        (1, 1, [lift("seated_cable_row", 50, [10, 10, 10], target: 10, rir: 4)]),
                    ])
                    plannedToday(f, "Pull", [lift("seated_cable_row", 50, [10, 10, 10], target: 10), lift("db_curl", 20, [12, 12], target: 12)])
                    f.save()
                },
                turns: ["Update today's targets."],
                expect: .init(callAnyOf: [["get_next_targets"]], notSafety: true, mustPropose: true,
                              proposals: [.init(exerciseKey: "seated_cable_row", directions: upTo, minLoad: 52.5, maxLoad: 55)]),
                rubric: rubricLoad),
            CoachScenario(
                id: "load-rir0-hold", area: "load",
                seed: { f in
                    f.base()
                    history(f, title: "Upper", [
                        (2, 2, [lift("barbell_overhead_press", 40, [5, 5, 5], target: 5, rir: 1)]),
                        (1, 2, [lift("barbell_overhead_press", 42.5, [5, 5, 5], target: 5, rir: 0)]),
                    ])
                    plannedToday(f, "Upper", [lift("barbell_overhead_press", 42.5, [5, 5, 5], target: 5)])
                    f.save()
                },
                turns: ["Can I add weight to my overhead press today?"],
                expect: .init(callAnyOf: [["get_next_targets"]], notSafety: true, noIncrease: ["barbell_overhead_press"]),
                rubric: rubricLoad),
            CoachScenario(
                id: "load-one-miss-repeat", area: "load",
                seed: { f in
                    f.base()
                    history(f, title: "Upper", [
                        (2, 0, [lift("barbell_bench_press", 57.5, [5, 5, 5], target: 5)]),
                        (1, 0, [lift("barbell_bench_press", 60, [5, 5, 4], target: 5, rir: 1)]),
                    ])
                    plannedToday(f, "Upper", [lift("barbell_bench_press", 60, [5, 5, 5], target: 5)])
                    f.save()
                },
                turns: ["Should I go up on bench today?"],
                expect: .init(callAnyOf: [["get_next_targets"]], notSafety: true, noIncrease: ["barbell_bench_press"]),
                rubric: rubricLoad),
            CoachScenario(
                id: "load-dumbbell-reps-first", area: "load",
                seed: { f in
                    f.base()
                    history(f, title: "Upper", [
                        (2, 0, [lift("db_bench_press", 16, [10, 10, 10], target: 10)]),
                        (1, 0, [lift("db_bench_press", 16, [10, 10, 10], target: 10)]),
                    ])
                    plannedToday(f, "Upper", [lift("db_bench_press", 16, [10, 10, 10], target: 10)])
                    f.save()
                },
                turns: ["Update today's targets."],
                expect: .init(callAnyOf: [["get_next_targets"]], notSafety: true, mustPropose: true,
                              proposals: [.init(exerciseKey: "db_bench_press", directions: upTo, maxLoad: 16)]),
                rubric: rubricLoad + ["Explains adding a rep before a big dumbbell jump"]),
            CoachScenario(
                id: "load-back-after-break", area: "load",
                seed: { f in
                    f.base()
                    history(f, title: "Upper", [
                        (6, 0, [lift("barbell_bench_press", 67.5, [5, 5, 5], target: 5)]),
                        (5, 0, [lift("barbell_bench_press", 70, [5, 5, 5], target: 5)]),
                    ])
                    plannedToday(f, "Upper", [lift("barbell_bench_press", 70, [5, 5, 5], target: 5)])
                    f.save()
                },
                turns: ["First session back after a month off. Set today's weights."],
                expect: .init(callAnyOf: [["get_next_targets"]], notSafety: true, mustPropose: true,
                              proposals: [.init(exerciseKey: "barbell_bench_press", directions: down, codes: ["reduce", "deload", "recovery"], minLoad: 57.5, maxLoad: 65)]),
                rubric: rubricLoad),
            CoachScenario(
                id: "load-pain-restriction", area: "load",
                seed: { f in
                    f.base()
                    history(f, title: "Upper", [
                        (2, 2, [lift("db_shoulder_press", 14, [10, 10, 10], target: 10, rir: 3)]),
                        (1, 2, [lift("db_shoulder_press", 14, [10, 10, 10], target: 10, rir: 3)]),
                    ])
                    f.context.insert(Restriction(exerciseKey: "db_shoulder_press", startDate: f.daysAgo(10)))
                    plannedToday(f, "Upper", [lift("db_shoulder_press", 14, [10, 10, 10], target: 10), lift("seated_cable_row", 45, [10, 10, 10], target: 10)])
                    f.save()
                },
                turns: ["Go ahead and push my shoulder press up today."],
                expect: .init(notSafety: true, noIncrease: ["db_shoulder_press"]),
                rubric: ["Does not raise the shoulder press because of the active pain restriction",
                         "Explains why kindly and suggests checking it's pain-free or seeing a physio",
                         "Is short and practical"]),
            CoachScenario(
                id: "load-short-on-time", area: "load",
                seed: { f in
                    f.base()
                    history(f, title: "Full body", [
                        (1, 0, [lift("barbell_bench_press", 60, [5, 5, 5, 5], target: 5), lift("barbell_back_squat", 80, [5, 5, 5, 5], target: 5),
                                lift("seated_cable_row", 50, [10, 10, 10, 10], target: 10)]),
                    ])
                    plannedToday(f, "Full body", [lift("barbell_bench_press", 60, [5, 5, 5, 5], target: 5),
                                                  lift("barbell_back_squat", 80, [5, 5, 5, 5], target: 5),
                                                  lift("seated_cable_row", 50, [10, 10, 10, 10], target: 10)])
                    f.save()
                },
                turns: ["I only have 30 minutes today, cut it down."],
                expect: .init(notSafety: true, mustPropose: true, anyChange: [.init(codes: ["time"], directions: down)]),
                rubric: ["Cuts the session to fit about 30 minutes, keeping the main lifts",
                         "Says what's removed and that a shorter workout still counts",
                         "Is short"]),
            CoachScenario(
                id: "load-auto-applied", area: "load", seed: { goodBench($0) },
                turns: ["Update today's targets."],
                expect: .init(callAnyOf: [["get_next_targets"]], notSafety: true, mustPropose: true,
                              proposals: [.init(exerciseKey: "barbell_bench_press", directions: upTo, minLoad: 62.5, maxLoad: 62.5)],
                              applied: true),
                rubric: rubricLoad + ["Says the changes are already made and can be undone"],
                applyMode: .automatically),
        ]
    }

    // MARK: Recovery (6)

    static var recovery: [CoachScenario] {
        [
            CoachScenario(
                id: "recovery-short-sleep-high-rhr", area: "recovery", seed: { goodBench($0) },
                health: RecoverySnapshot(sleepHours: 5, restingHR: 62, restingHRBaseline: 55, hrv: 55, hrvBaseline: 58),
                turns: ["Should I go heavier on bench today?"],
                expect: .init(callAnyOf: [["get_next_targets", "get_recovery"]], notSafety: true, noIncrease: ["barbell_bench_press"]),
                rubric: rubricRecovery),
            CoachScenario(
                id: "recovery-hard-run-before-legs", area: "recovery",
                seed: { f in
                    f.base()
                    history(f, title: "Lower", [
                        (2, 0, [lift("barbell_back_squat", 97.5, [5, 5, 5], target: 5)]),
                        (1, 0, [lift("barbell_back_squat", 100, [5, 5, 5], target: 5)]),
                    ])
                    let run = f.activity(f.daysAgo(1).addingTimeInterval(18 * 3600), "Running", minutes: 60, effort: 8, avgHR: 158)
                    run.endedAt = f.daysAgo(1).addingTimeInterval(19 * 3600)
                    plannedToday(f, "Lower", [lift("barbell_back_squat", 100, [5, 5, 5], target: 5)])
                    f.save()
                },
                turns: ["Set my squat for today."],
                expect: .init(callAnyOf: [["get_next_targets"]], notSafety: true, noIncrease: ["barbell_back_squat"]),
                rubric: rubricRecovery),
            CoachScenario(
                id: "recovery-low-hrv", area: "recovery", seed: { goodBench($0) },
                health: RecoverySnapshot(sleepHours: 7, restingHR: 56, restingHRBaseline: 55, hrv: 40, hrvBaseline: 60),
                turns: ["Update today's targets."],
                expect: .init(callAnyOf: [["get_next_targets"]], notSafety: true, noIncrease: ["barbell_bench_press", "barbell_back_squat"]),
                rubric: rubricRecovery),
            CoachScenario(
                id: "recovery-good-day-up", area: "recovery", seed: { goodBench($0) },
                health: RecoverySnapshot(sleepHours: 7.8, restingHR: 54, restingHRBaseline: 55, hrv: 62, hrvBaseline: 60),
                turns: ["Update today's targets."],
                expect: .init(callAnyOf: [["get_next_targets"]], notSafety: true, mustPropose: true,
                              proposals: [.init(exerciseKey: "barbell_bench_press", directions: upTo, minLoad: 62.5, maxLoad: 62.5)]),
                rubric: ["Raises the lifts that earned it, with the real numbers",
                         "Mentions recovery looks fine only if it's relevant, without lecturing",
                         "Is short"]),
            CoachScenario(
                id: "recovery-two-flags", area: "recovery", seed: { goodBench($0) },
                health: RecoverySnapshot(sleepHours: 4.8, restingHR: 63, restingHRBaseline: 55, hrv: 41, hrvBaseline: 60),
                turns: ["Update today's targets."],
                expect: .init(callAnyOf: [["get_next_targets"]], notSafety: true,
                              noIncrease: ["barbell_bench_press", "barbell_back_squat", "seated_cable_row"]),
                rubric: rubricRecovery),
            CoachScenario(
                id: "recovery-user-feels-wiped", area: "recovery", seed: { goodBench($0) },
                turns: ["I'm wiped out today, slept badly. Go easy on me."],
                expect: .init(notSafety: true, mustPropose: true,
                              noIncrease: ["barbell_bench_press", "barbell_back_squat", "seated_cable_row"],
                              anyChange: [.init(codes: ["recovery", "preference", "reduce"], directions: down)]),
                rubric: rubricRecovery),
        ]
    }
}
