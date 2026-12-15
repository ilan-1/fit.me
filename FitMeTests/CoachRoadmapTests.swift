import SwiftData
import XCTest
@testable import FitMe

/// Step 6: the goal roadmap — metric and current value, rate limits, status, propose_roadmap
/// validation, apply and undo, a reached goal replaced by a new one, tool unlocking and migration.
@MainActor
final class CoachRoadmapTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext { container.mainContext }
    private let now = ISO8601DateFormatter().date(from: "2026-12-09T12:00:00Z")!

    override func setUp() async throws {
        let schema = Schema(JournalSchema.models)
        container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
    }

    private func fixture() -> ScenarioFixture { ScenarioFixture(context: context, now: now) }

    /// Bench climbs 60 → 77.5 kg × 5 over 8 weeks (e1RM now 90.4).
    @discardableResult
    private func seed(load: Double = 85, experience: String = "6 months to 2 years", stallAt: Double? = nil) -> Goal {
        let f = fixture()
        let g = f.goal("Bench press \(Int(load)) kg × 5", key: "barbell_bench_press", load: load, reps: 5, reviewInWeeks: 12)
        CoachScenarioCatalog.benchWeeks(f, goal: g, experience: experience, stallAt: stallAt)
        return g
    }

    private var roadmap: GoalRoadmap { GoalRoadmap(context: context, now: now) }

    private func tools(_ mode: CoachApplyMode = .askFirst, ledger: TurnLedger, health: RecoverySnapshot = RecoverySnapshot()) -> CoachRoadmapTools {
        CoachRoadmapTools(context: context, health: FixedHealth(recovery: health), now: { self.now }, ledger: ledger,
                          turnID: UUID(), applyMode: mode)
    }

    /// Runs get_goal_roadmap into the ledger and returns its output and the goal ref.
    private func read(_ t: CoachRoadmapTools, _ ledger: TurnLedger) -> (JSONValue, String) {
        let out = t.get()
        ledger.add(out.jsonText)
        return (out, out["goal"]?["ref"]?.stringValue ?? "")
    }

    private func reason(_ ref: String, code: String = "goal") -> JSONValue {
        ["code": .string(code), "text": "Steady pace from the last eight weeks of bench.", "evidence": [.string(ref)],
         "principle": "progressive-overload"]
    }

    private func args(_ points: [(Int, Double)], ref: String, newGoal: JSONValue = .null) -> JSONValue {
        ["summary": "Bench roadmap", "new_goals": newGoal == .null ? [] : [newGoal],
         "checkpoints": .array(points.map { ["week": .number(Double($0.0)), "target": .number($0.1), "reason": reason(ref)] })]
    }

    // MARK: Metric, current, final

    func testLiftMetricCurrentAndFinal() throws {
        let g = seed()
        let m = roadmap.metric(for: g)
        XCTAssertEqual(m.key, "e1rm_kg")
        XCTAssertEqual(m.direction, 1)
        let current = try XCTUnwrap(roadmap.current(for: g))
        XCTAssertEqual(current.value, 90.4, accuracy: 0.05)
        XCTAssertTrue(current.ref.hasPrefix("h:barbell_bench_press:"))
        XCTAssertEqual(roadmap.finalTarget(for: g, baseline: nil), 99)
    }

    func testBodyGoalUsesHealthAndGoesDown() throws {
        let f = fixture()
        let g = Goal(statement: "Lose 6 kg", startDate: f.today, reviewDate: f.today)
        g.kindRaw = GoalKind.body.rawValue
        g.bodyMetric = "body_mass"
        g.targetChange = -6
        f.base(goal: g)
        let r = GoalRoadmap(context: context, now: now, health: RecoverySnapshot(bodyMassKg: 84))
        XCTAssertEqual(r.metric(for: g).direction, -1)
        XCTAssertEqual(r.current(for: g)?.value, 84)
        XCTAssertEqual(r.finalTarget(for: g, baseline: 84), 78)
        XCTAssertNil(roadmap.current(for: g), "No body mass without health data")
    }

    func testRateLimitsFollowExperience() {
        for (text, expected) in [("Under 6 months", GoalRoadmap.Experience.novice), ("6 months to 2 years", .intermediate),
                                 ("2+ years", .advanced)] {
            let schema = Schema(JournalSchema.models)
            container = try! ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
            fixture().base(experience: text)
            XCTAssertEqual(roadmap.experience(), expected, text)
        }
        let lift = GoalRoadmap.Metric(key: "e1rm_kg", unit: "kg", label: "Bench", direction: 1, step: 0.5)
        XCTAssertEqual(roadmap.maxWeeklyChange(lift), 0.004)
    }

    // MARK: Status

    func testBehindWhenStalledAndWeek4Missed() throws {
        let g = seed(load: 80, stallAt: 70)
        CoachScenarioCatalog.seedRoadmap(fixture(), goal: g, weeksAgo: 6, from: 80, [(4, 83, "x"), (8, 86, "x"), (12, 88, "x")])
        let cps = roadmap.checkpoints(for: g)
        XCTAssertEqual(cps.map(\.week), [4, 8, 12])
        XCTAssertEqual(roadmap.outcome(cps[0], goal: g), .missed)
        let s = try XCTUnwrap(roadmap.status(of: g))
        XCTAssertEqual(s.next.week, 8)
        XCTAssertEqual(s.expected, 84.5, accuracy: 0.2)
        XCTAssertEqual(s.status, .behind)
    }

    // MARK: propose_roadmap

    func testValidRoadmapIsProposedNotApplied() throws {
        let g = seed()
        let ledger = TurnLedger()
        let t = tools(ledger: ledger)
        let (out, ref) = read(t, ledger)
        XCTAssertEqual(out["roadmap"], .null)
        XCTAssertEqual(out["goal"]?["goal_reached"], false)
        let result = try t.propose(args([(4, 92.5), (8, 95), (12, 97.5)], ref: ref))
        XCTAssertEqual(result["status"]?.stringValue, "shown_to_user_waiting_for_apply")
        XCTAssertEqual(result["accepted"]?.arrayValue?.count, 3)
        XCTAssertTrue(roadmap.checkpoints(for: g).isEmpty, "Ask first: nothing applied yet")
        // A second call in the same turn can't propose the same weeks again.
        let again = try t.propose(args([(4, 92), (8, 95)], ref: ref))
        XCTAssertEqual(again["status"]?.stringValue, "nothing_valid")
        XCTAssertTrue(again.jsonText.contains("already on a card"))
    }

    func testRejectsWrongDirectionTooFastOutOfOrderAndPastGoal() throws {
        seed()
        let ledger = TurnLedger()
        let t = tools(ledger: ledger)
        let (_, ref) = read(t, ledger)
        let cases: [([(Int, Double)], String)] = [
            ([(4, 85)], "wrong way"),
            ([(4, 99)], "faster than believable"),
            ([(4, 93), (8, 92)], "behind the earlier"),
        ]
        for (points, why) in cases {
            let result = try t.propose(args(points, ref: ref))
            let rejected = (result["rejected"]?.arrayValue ?? []).compactMap { $0["why"]?.stringValue }.joined()
            XCTAssertTrue(rejected.contains(why), "\(points): \(rejected)")
            if why == "faster than believable" { XCTAssertTrue(rejected.contains("Use at most 93 kg for week 4"), rejected) }
        }
        // Past the goal: a goal only a little above today's best.
        let schema = Schema(JournalSchema.models)
        container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        seed(load: 78)   // e1RM goal 91
        let l2 = TurnLedger()
        let t2 = tools(ledger: l2)
        let (_, ref2) = read(t2, l2)
        let past = try t2.propose(args([(12, 93)], ref: ref2))
        XCTAssertTrue((past["rejected"]?.jsonText ?? "").contains("past the goal"), past.jsonText)
    }

    func testEvidenceMustComeFromThisTurn() throws {
        seed()
        let ledger = TurnLedger()
        let t = tools(ledger: ledger)
        let result = try t.propose(args([(4, 92)], ref: "goal:2020-01-01"))
        XCTAssertEqual(result["status"]?.stringValue, "nothing_valid")
    }

    func testApplyUndoAndRevisionKeepHistory() throws {
        let g = seed()
        let ledger = TurnLedger()
        let t = tools(.automatically, ledger: ledger)
        let (_, ref) = read(t, ledger)
        XCTAssertEqual(try t.propose(args([(4, 92.5), (8, 95)], ref: ref))["status"]?.stringValue, "applied")
        XCTAssertEqual(roadmap.checkpoints(for: g).map(\.target), [92.5, 95])

        // Revise week 8: the old row is superseded, not deleted.
        let l2 = TurnLedger()
        let t2 = tools(.automatically, ledger: l2)
        let (out, ref2) = read(t2, l2)
        XCTAssertEqual(out["roadmap"]?["checkpoints"]?.arrayValue?.count, 2)
        XCTAssertTrue(try t2.propose(args([(8, 95)], ref: ref2)).jsonText.contains("leave it"))
        XCTAssertEqual(try t2.propose(args([(8, 95.5)], ref: ref2))["status"]?.stringValue, "applied")
        XCTAssertEqual(roadmap.checkpoints(for: g).map(\.target), [92.5, 95.5])
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<GoalCheckpoint>()), 3)

        // Undo the revision: week 8 is back at 95.
        let actions = ProposalActions(context: context, now: { self.now })
        let p = try XCTUnwrap(actions.proposals(turn: t2.turnID).last)
        XCTAssertTrue(actions.undo(p, change: p.changes[0].id))
        XCTAssertEqual(roadmap.checkpoints(for: g).map(\.target), [92.5, 95])
    }

    func testReachedGoalIsReplacedWithNewGoalAndCheckpoints() throws {
        let old = seed(load: 75)   // e1RM goal 87.5, now 90.4
        let ledger = TurnLedger()
        let t = tools(.automatically, ledger: ledger)
        let (out, ref) = read(t, ledger)
        XCTAssertEqual(out["goal"]?["goal_reached"], true)
        let newGoal: JSONValue = [
            "statement": "Bench press 85 kg × 5", "kind": "lift", "replaces": .string(ref), "exercise_key": "barbell_bench_press",
            "target_load_kg": 85, "target_reps": 5, "body_metric": .null, "target_change": .null, "target_weeks": .null,
            "review_weeks": 12, "current_reached": true, "reason": reason(ref),
        ]
        let result = try t.propose(args([(4, 92.5), (8, 95), (12, 97.5)], ref: ref, newGoal: newGoal))
        XCTAssertEqual(result["status"]?.stringValue, "applied", result.jsonText)
        XCTAssertEqual(old.status, .reached)
        let active = try XCTUnwrap(Journal(context: context, now: { self.now }).activeGoal())
        XCTAssertEqual(active.statement, "Bench press 85 kg × 5")
        XCTAssertEqual(roadmap.checkpoints(for: active).map(\.week), [4, 8, 12])

        // Undo the goal: the old one is active again and the new one's checkpoints go.
        let actions = ProposalActions(context: context, now: { self.now })
        let p = try XCTUnwrap(actions.proposals(turn: t.turnID).last)
        let goalChange = try XCTUnwrap(p.changes.first { $0.op == .setGoal })
        XCTAssertTrue(actions.undo(p, change: goalChange.id))
        XCTAssertEqual(old.status, .active)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<GoalCheckpoint>()), 0)
    }

    func testReachedClaimIsCheckedAgainstData() throws {
        seed()   // 85 × 5 not reached
        let ledger = TurnLedger()
        let t = tools(ledger: ledger)
        let (_, ref) = read(t, ledger)
        let newGoal: JSONValue = [
            "statement": "Bench press 90 kg × 5", "kind": "lift", "replaces": .string(ref), "exercise_key": "barbell_bench_press",
            "target_load_kg": 90, "target_reps": 5, "body_metric": .null, "target_change": .null, "target_weeks": .null,
            "review_weeks": 12, "current_reached": true, "reason": reason(ref),
        ]
        let result = try t.propose(args([], ref: ref, newGoal: newGoal))
        XCTAssertEqual(result["status"]?.stringValue, "nothing_valid")
        XCTAssertTrue(result.jsonText.contains("isn't reached yet"))
    }

    func testCoachAddsGoalsUpToFiveAndKeepsTheMainGoalsCheckpoints() throws {
        let main = seed()
        let ledger = TurnLedger()
        let t = tools(.automatically, ledger: ledger)
        let (out, ref) = read(t, ledger)
        XCTAssertEqual(out["goal_slots_left"], 4)
        func consistency(_ weeks: Int) -> JSONValue {
            ["statement": .string("Train \(weeks) weeks in a row"), "kind": "consistency", "replaces": .null, "exercise_key": .null,
             "target_load_kg": .null, "target_reps": .null, "body_metric": .null, "target_change": .null,
             "target_weeks": .number(Double(weeks)), "review_weeks": 12, "current_reached": false, "reason": reason(ref)]
        }
        let five: JSONValue = ["summary": "More goals", "new_goals": .array([4, 6, 8, 10, 12].map(consistency)), "checkpoints": []]
        let result = try t.propose(five)
        XCTAssertEqual(result["accepted"]?.arrayValue?.count, 4, result.jsonText)
        XCTAssertTrue(result.jsonText.contains("already has 5 goals"), result.jsonText)
        let journal = Journal(context: context, now: { self.now })
        XCTAssertEqual(journal.activeGoals().count, 5)
        XCTAssertEqual(journal.activeGoal()?.id, main.id, "added goals come after the main goal")

        let (again, _) = read(t, ledger)
        XCTAssertEqual(again["other_goals"]?.arrayValue?.count, 4)
        XCTAssertEqual(again["goal_slots_left"], 0)
    }

    // MARK: Tool unlocking

    func testProposeRoadmapOnlyOfferedAfterGetGoalRoadmap() async throws {
        seed()
        let ledger = TurnLedger()
        let t = tools(ledger: ledger)
        let call = ToolCall(callID: "c1", name: "get_goal_roadmap", arguments: "{}")
        let model = ScriptedModel([ScriptedModel.calls([call]), ScriptedModel.text("Here's your roadmap.")])
        let loop = ToolLoop(model: model, instructions: "Coach.", tools: t.tools)
        _ = try await loop.loop(history: [ResponseItem.user("Roadmap?")])
        XCTAssertEqual(model.requests[0].tools, ["get_goal_roadmap"])
        XCTAssertEqual(model.requests[1].tools, ["get_goal_roadmap", "propose_roadmap"])
    }

    // MARK: Migration

    /// A journal saved before step 6 (no checkpoints) opens with the new schema and takes one.
    func testOldStoreOpensWithCheckpoints() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("migrate6-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("default.store")
        let oldModels = JournalSchema.models.filter { ObjectIdentifier($0) != ObjectIdentifier(GoalCheckpoint.self) }
        XCTAssertEqual(oldModels.count, JournalSchema.models.count - 1)
        do {
            let schema = Schema(oldModels)
            let old = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: url))
            SampleData.seed(old.mainContext, now: now)
            try old.mainContext.save()
        }
        let schema = Schema(JournalSchema.models)
        let new = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: url))
        let ctx = new.mainContext
        XCTAssertGreaterThan(try ctx.fetchCount(FetchDescriptor<Session>()), 8)
        let goal = try XCTUnwrap(Journal(context: ctx, now: { self.now }).activeGoal())
        ctx.insert(GoalCheckpoint(goalID: goal.id, week: 4, roadmapStart: now, dueDate: now, metric: "e1rm_kg", target: 80,
                                  fromValue: 75, setAt: now, reason: CoachReason(code: "goal", text: "x", evidence: [], principle: "x"),
                                  proposalID: nil))
        try ctx.save()
        XCTAssertEqual(try ctx.fetchCount(FetchDescriptor<GoalCheckpoint>()), 1)
    }
}
