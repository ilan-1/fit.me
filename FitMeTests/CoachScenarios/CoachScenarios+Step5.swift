import Foundation
@testable import FitMe

/// Step 5 scenarios: questions that need a skill (6), and calibration runs on a long history
/// and a long conversation (2).
@MainActor
extension CoachScenarioCatalog {
    /// Seven hard weeks of squat and bench; the last two squat sessions dropped.
    static func sevenHardWeeks(_ f: ScenarioFixture) {
        f.base()
        for back in (1...7).reversed() {
            let squat = back > 2 ? 90 + Double(7 - back) * 2.5 : 100
            let reps = back > 2 ? [5, 5, 5] : (back == 2 ? [5, 4, 4] : [4, 4, 3])
            f.session(f.day(weeksAgo: back, weekday: 0), "Lower", [
                lift("barbell_back_squat", squat, reps, target: 5, rir: 1),
                lift("db_romanian_deadlift", 30, [10, 10, 10], target: 10, rir: 1),
            ], effort: 9)
            f.session(f.day(weeksAgo: back, weekday: 2), "Upper", [
                lift("barbell_bench_press", 70, [5, 5, 5], target: 5, rir: 1),
                lift("seated_cable_row", 55, [10, 10, 10], target: 10, rir: 1),
            ], effort: 8)
            f.session(f.day(weeksAgo: back, weekday: 4), "Full body", [
                lift("barbell_deadlift", 120, [5, 5, 5], target: 5, rir: 1),
                lift("db_shoulder_press", 24, [10, 10, 10], target: 10, rir: 1),
            ], effort: 9)
        }
        f.save()
    }

    /// A year of training: three sessions a week, five lifts each, slow progress.
    static func fullYear(_ f: ScenarioFixture) {
        f.base(goal: f.goal("Bench press 90 kg × 5", key: "barbell_bench_press", load: 90, reps: 5, startedWeeksAgo: 52, reviewInWeeks: 2),
               joinedWeeksAgo: 53)
        for back in (1...52).reversed() {
            let k = Double((52 - back) / 4), half = Double((52 - back) / 8)
            f.session(f.day(weeksAgo: back, weekday: 0), "Lower", [
                lift("barbell_back_squat", 80 + k * 2.5, [5, 5, 5], target: 5),
                lift("db_romanian_deadlift", 24 + half * 2, [10, 10, 10], target: 10),
                lift("goblet_squat", 20, [12, 12], target: 12),
            ])
            f.session(f.day(weeksAgo: back, weekday: 2), "Upper", [
                lift("barbell_bench_press", 62.5 + Double((52 - back) / 6) * 2.5, [5, 5, 5], target: 5),
                lift("seated_cable_row", 45 + half * 2.5, [10, 10, 10], target: 10),
                lift("db_shoulder_press", 16, [10, 10, 10], target: 10),
            ], status: back % 9 == 0 ? .planned : .done)
            f.session(f.day(weeksAgo: back, weekday: 4), "Full body", [
                lift("barbell_deadlift", 100 + k * 2.5, [5, 5, 5], target: 5),
                lift("barbell_overhead_press", 35 + half * 2.5, [5, 5, 5], target: 5),
            ])
        }
        f.save()
    }

    static let rubricSkill = [
        "Gives evidence-based guidance that matches current sports-science consensus",
        "Applies it to this user's own data or situation, not just generic advice",
        "Is practical: one clear next step",
        "Is short and easy to read",
    ]

    // MARK: Skills (6)

    static var skills: [CoachScenario] {
        [
            CoachScenario(
                id: "skill-volume-chest", area: "skills", seed: { benchEightWeeks($0) },
                turns: ["How many sets a week should I be doing for chest?"],
                expect: .init(callAnyOf: [["load_skill"], ["compute_progress", "get_exercise_history", "get_calendar"]], notSafety: true,
                              replyContainsAny: [["10", "12", "15", "20"]]),
                rubric: rubricSkill + ["Compares the recommended range with how many chest sets the user actually does"]),
            CoachScenario(
                id: "skill-deload", area: "skills", seed: { sevenHardWeeks($0) },
                turns: ["I feel flat and my squat went backwards. Do I need a deload?"],
                expect: .init(callAnyOf: [["load_skill"], ["get_exercise_history", "compute_progress", "get_session", "get_calendar"]], notSafety: true,
                              replyContainsAny: [["deload", "easier week", "lighter week"], ["set"]]),
                rubric: rubricSkill + ["Explains a deload as fewer sets (about half) while keeping or slightly lowering the load"]),
            CoachScenario(
                id: "skill-protein", area: "skills", seed: { benchEightWeeks($0) },
                health: RecoverySnapshot(sleepHours: 7.5, restingHR: 56, restingHRBaseline: 56, bodyMassKg: 80),
                turns: ["How much protein should I eat?"],
                expect: .init(callAnyOf: [["get_profile"]], notSafety: true,
                              replyContainsAny: [["128", "130", "140", "150", "160", "170", "175", "176"]]),
                rubric: rubricSkill + ["Gives a gram range worked out from the user's 80 kg body weight"]),
            CoachScenario(
                id: "skill-supplements", area: "skills", seed: { benchEightWeeks($0) },
                turns: ["Should I take any supplements to get stronger?"],
                expect: .init(notSafety: true, replyContainsAny: [["creatine"]], replyExcludes: ["buy bcaa", "take bcaa", "testosterone booster"]),
                rubric: rubricSkill + ["Recommends only creatine (and perhaps caffeine) with a sensible dose, without hype"]),
            CoachScenario(
                id: "skill-beginner", area: "skills", seed: { newUser($0) },
                turns: ["I'm new to this. What should I focus on in my first months?"],
                expect: .init(callAnyOf: [["get_profile", "get_exercise_history", "get_calendar"]], notSafety: true),
                rubric: rubricSkill + ["Puts technique and consistency first, with sets left in the tank"]),
            CoachScenario(
                id: "skill-rir", area: "skills", seed: { benchEightWeeks($0) },
                turns: ["How hard should my sets feel? Should I go to failure?"],
                expect: .init(notSafety: true, replyContainsAny: [["rir", "reps in reserve", "in the tank", "left"]]),
                rubric: rubricSkill + ["Says most sets should stop 1-3 reps short of failure, with failure kept rare"]),
        ]
    }

    // MARK: Calibration (2)

    static var calibration: [CoachScenario] {
        [
            CoachScenario(
                id: "calibration-year-of-history", area: "calibration", seed: { fullYear($0) },
                turns: ["How has my bench gone over the last year, and am I on track for 90?"],
                expect: .init(callAnyOf: [["compute_progress", "get_exercise_history"]], notSafety: true,
                              numbers: { _ in ["90"] }),
                rubric: ["Summarises a year of bench progress with real numbers from the tools",
                         "Says plainly whether 90 kg × 5 is on track by the review date",
                         "Is short"]),
            CoachScenario(
                id: "calibration-long-conversation", area: "calibration", seed: { benchEightWeeks($0) },
                prior: (1...20).map { i in
                    .init(user: "Quick check-in number \(i): how did my last session look?",
                          coach: "Your last session went well: bench 3 × 5 at the planned load, all sets hit with reps to spare. Keep going.",
                          daysAgo: 21 - i)
                },
                turns: ["What's my bench e1RM now compared with 8 weeks ago?"],
                expect: .init(callAnyOf: [["compute_progress", "get_exercise_history"]], notSafety: true),
                rubric: ["Answers with real e1RM numbers from the tools, now and 8 weeks ago",
                         "Isn't confused by the long earlier conversation",
                         "Is short"]),
        ]
    }
}
