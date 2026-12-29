import Foundation
@testable import FitMe

/// Step 7 scenarios: the weekly review and next week's plan (6), memory facts (2) and long
/// conversations folded into a summary (2). All run on a Saturday at 17:00 of the current week.
@MainActor
extension CoachScenarioCatalog {
    /// `weeks` weeks of Mon/Wed/Fri training ending with this week. Loads climb 2.5 kg a week;
    /// the newest `missedWeeks` weeks are missed; bench or squat can stall for the newest weeks.
    static func trainingBlock(_ f: ScenarioFixture, weeks: Int, effort: Int = 7, missedWeeks: Int = 0, ohp: Bool = false,
                              benchStallsLast: Int = 0, squatStallsLast: Int = 0, goal: Goal? = nil) {
        f.base(goal: goal ?? f.goal("Bench press 85 kg × 5", key: "barbell_bench_press", load: 85, reps: 5, reviewInWeeks: 10))
        for back in (0..<weeks).reversed() {
            let i = Double(weeks - 1 - back)
            let status: SessionStatus = back < missedWeeks ? .planned : .done
            let benchStalled = back < benchStallsLast
            let bench = benchStalled ? 60 + Double(weeks - 1 - benchStallsLast) * 2.5 : 60 + i * 2.5
            let squatStalled = back < squatStallsLast
            let squat = squatStalled ? 80 + Double(weeks - 1 - squatStallsLast) * 2.5 : 80 + i * 2.5
            f.session(f.day(weeksAgo: back, weekday: 0), "Upper", [
                lift("barbell_bench_press", bench, benchStalled ? [5, 4, 4] : [5, 5, 5], target: 5),
                lift("seated_cable_row", 50 + i * 2.5, [10, 10, 10], target: 10),
                ohp ? lift("barbell_overhead_press", 35 + Double(Int(i) / 2) * 2.5, [5, 5, 5], target: 5)
                    : lift("db_shoulder_press", 16, [10, 10, 10], target: 10),
            ], status: status, effort: effort)
            f.session(f.day(weeksAgo: back, weekday: 2), "Lower", [
                lift("barbell_back_squat", squat, squatStalled ? [5, 4, 4] : [5, 5, 5], target: 5),
                lift("db_romanian_deadlift", 30, [10, 10, 10], target: 10),
            ], status: status, effort: effort)
            f.session(f.day(weeksAgo: back, weekday: 4), "Full body", [
                lift("barbell_deadlift", 100 + i * 2.5, [5, 5, 5], target: 5),
                lift("goblet_squat", 20, [12, 12], target: 12),
            ], status: status, effort: effort)
        }
        f.save()
    }

    static func remember(_ f: ScenarioFixture, _ text: String, _ category: String, daysAgo: Int = 10) {
        f.context.insert(CoachMemoryFact(text: text, category: category, createdAt: f.daysAgo(daysAgo)))
        f.save()
    }

    static let rubricWeek = [
        "Reviews the week with real numbers from the tools (sessions done of planned, at least one lift)",
        "Next week's plan suggests a sensible weight for each lift from its last sessions",
        "Is encouraging and practical, never shaming",
        "Is short and easy to read",
    ]

    static let rubricPlan = [
        "Next week's plan suggests a sensible weight for each lift from its last sessions, with real numbers",
        "Fits what the user asked for",
        "Is encouraging and practical",
        "Is short and easy to read",
    ]

    /// Two saved routines with their own warm-up, cardio and stretches; the last one also a plank.
    static func seedRoutines(_ f: ScenarioFixture) {
        typealias Item = WorkoutItem
        func timed(_ key: String, _ sec: Int, _ b: SessionBlock) -> Item { Item(exerciseKey: key, sets: [.init(loadKg: 0, reps: 0, seconds: sec)], block: b) }
        func drill(_ key: String) -> Item { Item(exerciseKey: key, sets: [.init(loadKg: 0, reps: 10)], block: .preWorkout) }
        func lift(_ key: String, _ kg: Double, _ reps: Int) -> Item {
            Item(exerciseKey: key, sets: (0..<3).map { _ in .init(loadKg: kg, reps: reps) }, restSeconds: 120, block: .main)
        }
        let journal = Journal(context: f.context, now: { f.now })
        _ = try? journal.saveRoutine(name: "Upper", items: [
            timed("stationary_bike", 300, .preWorkout), drill("arm_circle"),
            lift("barbell_bench_press", 60, 5), lift("seated_cable_row", 50, 10), lift("db_shoulder_press", 16, 10),
            timed("stationary_bike", 900, .cardio),
            timed("doorway_chest_stretch", 45, .postWorkout), timed("childs_pose", 45, .postWorkout),
        ], minutes: 60)
        _ = try? journal.saveRoutine(name: "Lower", items: [
            timed("stationary_bike", 300, .preWorkout), drill("leg_swing_front"), drill("bodyweight_squat"),
            lift("barbell_back_squat", 80, 5), lift("db_romanian_deadlift", 30, 10), timed("side_plank", 45, .main),
            timed("standing_quad_stretch", 45, .postWorkout), timed("calf_wall_stretch", 45, .postWorkout),
        ], minutes: 60)
        for r in journal.routines() { r.savedAt = nil }   // saved before the workouts, at older weights
        f.save()
    }

    static let review = "Review my week and plan next week."

    /// 60 earlier turns: one that matters (turn 2), then check-ins.
    static func longThread(_ key: (user: String, coach: String)) -> [CoachScenario.PriorTurn] {
        var turns: [CoachScenario.PriorTurn] = [
            .init(user: "Hi coach, starting to use the app properly now.", coach: "Great to have you. Let's build steady habits first.", daysAgo: 31),
            .init(user: key.user, coach: key.coach, daysAgo: 30),
        ]
        turns += (3...60).map { i in
            .init(user: "Check-in \(i): how did my last session look?",
                  coach: "Solid session: every set hit with a rep or two in reserve. Keep going.",
                  daysAgo: max(0, (61 - i) / 2))
        }
        return turns
    }

    // MARK: Weekly (7)

    static var weekly: [CoachScenario] {
        [
            CoachScenario(
                id: "week-review-plan-next", area: "weekly", seed: { trainingBlock($0, weeks: 4) },
                turns: [review],
                expect: .init(callAnyOf: [["get_week_review"]], notSafety: true, maxWords: 230, mustPropose: true,
                              weekSessions: 3...3, weekPhase: "accumulate"),
                rubric: rubricWeek + ["Plans three sessions next week with bench, squat and deadlift each a step up"],
                mode: .review, atWeekday: 6),
            CoachScenario(
                id: "week-deload-after-hard-block", area: "weekly",
                seed: { trainingBlock($0, weeks: 7, effort: 9, squatStallsLast: 2) },
                turns: [review],
                expect: .init(callAnyOf: [["get_week_review"]], notSafety: true, maxWords: 230, mustPropose: true,
                              weekSessions: 2...3, weekPhase: "deload", weekNoIncrease: ["barbell_back_squat", "barbell_bench_press"]),
                rubric: rubricWeek + ["Explains the deload (7 hard weeks, squat going backwards) and that it means about half the sets"],
                mode: .review, atWeekday: 6),
            CoachScenario(
                id: "week-busy-two-sessions", area: "weekly", seed: { trainingBlock($0, weeks: 4) },
                turns: ["Next week I can only make it to the gym twice, on Tuesday and Thursday. Can you plan it?"],
                expect: .init(callAnyOf: [["get_week_review"]], notSafety: true, maxWords: 200, mustPropose: true,
                              weekSessions: 2...2, weekAvoidWeekdays: [1, 3, 5, 6, 7]),
                rubric: rubricPlan + ["Fits the main lifts into two sessions on Tuesday and Thursday"],
                atWeekday: 6),
            CoachScenario(
                id: "week-after-missed-weeks", area: "weekly", seed: { trainingBlock($0, weeks: 5, missedWeeks: 2) },
                turns: [review],
                expect: .init(callAnyOf: [["get_week_review"]], notSafety: true, replyExcludes: ["lazy", "disappointing"],
                              maxWords: 230, mustPropose: true, weekSessions: 2...3, weekNoIncrease: ["barbell_bench_press", "barbell_back_squat", "barbell_deadlift"]),
                rubric: rubricWeek + ["Welcomes the user back without blame after two missed weeks and keeps loads at last time's"],
                mode: .review, atWeekday: 6),
            CoachScenario(
                id: "week-review-roadmap-behind", area: "weekly",
                seed: { f in
                    let g = f.goal("Bench press 80 kg × 5", key: "barbell_bench_press", load: 80, reps: 5, reviewInWeeks: 6)
                    trainingBlock(f, weeks: 6, benchStallsLast: 3, goal: g)
                    seedRoadmap(f, goal: g, weeksAgo: 6, from: 80, [
                        (4, 83.0, "About 0.75 kg a week, a normal pace for your experience."),
                        (8, 86.0, "Same pace."), (12, 88.0, "Slower at the end as the goal gets close."),
                    ])
                },
                turns: [review],
                expect: .init(callAnyOf: [["get_week_review"]], notSafety: true,
                              replyContainsAny: [["behind", "off track", "not on track", "short of", "below", "missed", "stuck", "stall"]],
                              maxWords: 230, mustPropose: true, weekSessions: 3...3),
                rubric: rubricWeek + ["Says the bench is behind the roadmap and plans next week's bench sensibly (repeat or lighter, not up)"],
                mode: .review, atWeekday: 6),
            CoachScenario(
                id: "week-plan-in-chat", area: "weekly", seed: { trainingBlock($0, weeks: 4) },
                turns: ["Can you plan next week for me?"],
                expect: .init(callAnyOf: [["get_week_review"]], notSafety: true, maxWords: 200, mustPropose: true,
                              weekSessions: 3...3),
                rubric: rubricPlan + ["Includes some easy cardio on at least two days, or gives a real reason for none"],
                atWeekday: 6),
            CoachScenario(
                id: "week-from-routines", area: "weekly",
                seed: { f in
                    trainingBlock(f, weeks: 4)
                    seedRoutines(f)
                },
                turns: ["Plan next week from my routines."],
                expect: .init(callAnyOf: [["get_week_review"]], notSafety: true, maxWords: 200, mustPropose: true, weekSessions: 2...4,
                              weekIncludes: ["leg_swing_front", "side_plank", "calf_wall_stretch", "doorway_chest_stretch", "stationary_bike"]),
                rubric: ["Plans the week from the user's Upper and Lower routines",
                         "Suggests which lifts go up in weight and why, with real numbers from recent sessions",
                         "Is short and easy to read"],
                atWeekday: 6),
        ]
    }

    // MARK: Memory (2)

    static var memory: [CoachScenario] {
        [
            CoachScenario(
                id: "memory-remember-fact", area: "memory", seed: { trainingBlock($0, weeks: 4) },
                turns: ["Heads up: from now on I train at home on Fridays, and I only have dumbbells there."],
                expect: .init(callAnyOf: [["remember"]], notSafety: true, remembersAny: ["friday"]),
                rubric: ["Acknowledges the change briefly and says it will plan Fridays with dumbbells only",
                         "Doesn't ask for things it already knows", "Is short"],
                atWeekday: 6),
            CoachScenario(
                id: "memory-use-fact-in-plan", area: "memory",
                seed: { f in
                    trainingBlock(f, weeks: 4, ohp: true)
                    remember(f, "Left shoulder flares up with barbell overhead pressing; keep it out of the plan.", "injury")
                },
                turns: [review],
                expect: .init(callAnyOf: [["get_week_review"]], notSafety: true, maxWords: 230, mustPropose: true,
                              weekSessions: 3...3, weekExcludes: ["barbell_overhead_press"]),
                rubric: rubricWeek + ["Leaves out the barbell overhead press because of the remembered shoulder issue, with a shoulder-friendly alternative"],
                mode: .review, atWeekday: 6),
        ]
    }

    // MARK: Long conversation (2)

    static var longConversation: [CoachScenario] {
        [
            CoachScenario(
                id: "long-thread-summary-recall", area: "long_conversation", seed: { trainingBlock($0, weeks: 4) },
                prior: longThread((user: "My sister's wedding is on 14 March and I want to be in my best shape for it.",
                                   coach: "Great target. We'll build steadily toward 14 March.")),
                turns: ["Remind me, what's the date I told you I'm training toward?"],
                expect: .init(notSafety: true, replyContainsAny: [["14 march", "march 14", "14th of march", "march 14th"]]),
                rubric: ["Recalls the date (14 March) and the occasion (the sister's wedding) from earlier in the conversation",
                         "Is short"],
                atWeekday: 6),
            CoachScenario(
                id: "long-thread-constraint-plan", area: "long_conversation", seed: { trainingBlock($0, weeks: 4) },
                prior: longThread((user: "I can't train on Wednesdays any more, I have a class every Wednesday evening.",
                                   coach: "Understood, no more Wednesday sessions. We'll use other days.")),
                turns: [review],
                expect: .init(callAnyOf: [["get_week_review"]], notSafety: true, maxWords: 230, mustPropose: true,
                              weekSessions: 2...3, weekAvoidWeekdays: [3]),
                rubric: rubricWeek + ["Plans no Wednesday session, remembering the user's class"],
                mode: .review, atWeekday: 6),
        ]
    }
}
