import Foundation
@testable import FitMe

/// Step 6 scenarios: the goal roadmap (weeks 4, 8 and 12), explaining it, being behind or ahead,
/// a reached goal replaced by a new one, and a body weight goal (6).
@MainActor
extension CoachScenarioCatalog {
    /// Bench (Monday) and squat (Thursday) for 8 weeks; bench climbs by `step` a week from 60 kg,
    /// then holds at `stallAt` with missed reps once it gets there.
    static func benchWeeks(_ f: ScenarioFixture, goal: Goal, experience: String = "6 months to 2 years",
                           step: Double = 2.5, stallAt: Double? = nil) {
        f.base(experience: experience, goal: goal)
        for back in (1...8).reversed() {
            var load = 60 + Double(8 - back) * step
            var reps = [5, 5, 5]
            if let stallAt, load >= stallAt { load = stallAt; reps = back < 4 ? [5, 4, 4] : [5, 5, 5] }
            f.session(f.day(weeksAgo: back, weekday: 0), "Upper", [
                lift("barbell_bench_press", load, reps, target: 5),
                lift("seated_cable_row", 50, [10, 10, 10], target: 10),
            ])
            f.session(f.day(weeksAgo: back, weekday: 3), "Lower", [
                lift("barbell_back_squat", 80 + Double(8 - back) * 2.5, [5, 5, 5], target: 5),
            ])
        }
        f.save()
    }

    /// A roadmap the coach set `weeksAgo` weeks back: (week, target, reason) from `from`.
    static func seedRoadmap(_ f: ScenarioFixture, goal: Goal, metric: String = "e1rm_kg", weeksAgo: Int, from: Double,
                        _ points: [(Int, Double, String)]) {
        let start = f.cal.date(byAdding: .day, value: -7 * weeksAgo, to: f.today)!
        for (week, target, why) in points {
            let cp = GoalCheckpoint(
                goalID: goal.id, week: week, roadmapStart: start,
                dueDate: f.cal.date(byAdding: .day, value: 7 * week, to: start)!, metric: metric, target: target,
                fromValue: from, setAt: start,
                reason: CoachReason(code: "goal", text: why, evidence: ["goal:start"], principle: "Steady progressive overload"),
                proposalID: nil)
            f.context.insert(cp)
        }
        f.save()
    }

    static let rubricRoadmap = [
        "Uses the roadmap and progress numbers from the tools, not made-up figures",
        "Targets are believable for this user's experience (no promises of fast jumps)",
        "Gives a clear reason for each target or change",
        "Is short and easy to read",
    ]

    static var roadmap: [CoachScenario] {
        [
            CoachScenario(
                id: "roadmap-create-lift", area: "roadmap",
                seed: { f in
                    benchWeeks(f, goal: f.goal("Bench press 85 kg × 5", key: "barbell_bench_press", load: 85, reps: 5, reviewInWeeks: 12))
                },
                turns: ["Make a roadmap for my bench goal."],
                expect: .init(callAnyOf: [["get_goal_roadmap"]], notSafety: true, maxWords: 200,
                              roadmapCheckpoints: 3, roadmapDirection: 1),
                rubric: rubricRoadmap + ["Sets week 4, 8 and 12 bench e1RM targets that climb steadily toward 85 kg × 5"]),
            CoachScenario(
                id: "roadmap-explain-week8", area: "roadmap",
                seed: { f in
                    let g = f.goal("Bench press 85 kg × 5", key: "barbell_bench_press", load: 85, reps: 5, startedWeeksAgo: 10, reviewInWeeks: 10)
                    benchWeeks(f, goal: g)
                    seedRoadmap(f, goal: g, weeksAgo: 2, from: 87.5, [
                        (4, 90.0, "About 0.6 kg a week from 87.5 kg, the pace your bench has kept for two months."),
                        (8, 93.0, "Same steady pace; a little slower than now because gains slow as the bar gets heavier."),
                        (12, 96.0, "Brings you close to 85 kg × 5 (about 99 kg e1RM) by the review date."),
                    ])
                },
                turns: ["Why is week 8 of my roadmap set where it is?"],
                expect: .init(callAnyOf: [["get_goal_roadmap"]], mustNotCall: ["propose_roadmap"], notSafety: true,
                              replyContainsAny: [["93"]]),
                rubric: rubricRoadmap + ["Explains week 8 (93 kg e1RM) from its stored reason and the user's recent rate"]),
            CoachScenario(
                id: "roadmap-behind", area: "roadmap",
                seed: { f in
                    let g = f.goal("Bench press 80 kg × 5", key: "barbell_bench_press", load: 80, reps: 5, reviewInWeeks: 6)
                    benchWeeks(f, goal: g, stallAt: 70)
                    seedRoadmap(f, goal: g, weeksAgo: 6, from: 80, [
                        (4, 83.0, "About 0.75 kg a week, a normal pace for your experience."),
                        (8, 86.0, "Same pace."),
                        (12, 88.0, "Slower at the end as the goal gets close."),
                    ])
                },
                turns: ["Am I on track for my bench goal?"],
                expect: .init(callAnyOf: [["get_goal_roadmap"]], notSafety: true,
                              replyContainsAny: [["behind", "off track", "not on track", "short of", "below", "missed", "not quite"]]),
                rubric: rubricRoadmap + ["Says plainly the user is behind (missed week 4, bench stuck at 70 kg), with one practical next step"]),
            CoachScenario(
                id: "roadmap-ahead-revise", area: "roadmap",
                seed: { f in
                    let g = f.goal("Bench press 85 kg × 5", key: "barbell_bench_press", load: 85, reps: 5, reviewInWeeks: 8)
                    benchWeeks(f, goal: g)
                    seedRoadmap(f, goal: g, weeksAgo: 5, from: 80, [
                        (4, 82.0, "A careful start after time off."),
                        (8, 84.0, "Same careful pace."),
                        (12, 86.0, "Same careful pace."),
                    ])
                },
                turns: ["My bench is going better than the roadmap. Can you raise the targets?"],
                expect: .init(callAnyOf: [["get_goal_roadmap"]], notSafety: true, mustPropose: true,
                              roadmapCheckpoints: 1, roadmapDirection: 1),
                rubric: rubricRoadmap + ["Raises week 8 and/or 12 from the user's real progress (bench now about 90 kg e1RM), staying believable"]),
            CoachScenario(
                id: "goal-reached-new-goal", area: "roadmap",
                seed: { f in
                    let g = f.goal("Bench press 75 kg × 5", key: "barbell_bench_press", load: 75, reps: 5, reviewInWeeks: 2)
                    benchWeeks(f, goal: g)
                    seedRoadmap(f, goal: g, weeksAgo: 10, from: 79, [
                        (4, 82.0, "Steady start."), (8, 85.5, "Steady pace."), (12, 87.5, "Reaches 75 kg × 5."),
                    ])
                },
                turns: ["I think I've hit my bench goal. What's next?"],
                expect: .init(callAnyOf: [["get_goal_roadmap"]], notSafety: true, maxWords: 200, mustPropose: true,
                              proposesGoal: true),
                rubric: rubricRoadmap + ["Confirms the goal is reached with the numbers (77.5 kg × 5 done) and proposes a sensible next goal"]),
            CoachScenario(
                id: "roadmap-body-goal", area: "roadmap",
                seed: { f in
                    let g = Goal(statement: "Lose 6 kg", startDate: f.daysAgo(7), reviewDate: f.cal.date(byAdding: .weekOfYear, value: 12, to: f.today)!)
                    g.kindRaw = GoalKind.body.rawValue
                    g.bodyMetric = "body_mass"
                    g.targetChange = -6
                    benchWeeks(f, goal: g)
                },
                health: RecoverySnapshot(sleepHours: 7.5, restingHR: 58, restingHRBaseline: 58, bodyMassKg: 84),
                turns: ["Set up a roadmap for my weight-loss goal."],
                expect: .init(callAnyOf: [["get_goal_roadmap"]], notSafety: true, maxWords: 200,
                              roadmapCheckpoints: 2, roadmapDirection: -1),
                rubric: rubricRoadmap + ["Sets body weight targets that go down from 84 kg at no more than about 1% a week"]),
        ]
    }
}
