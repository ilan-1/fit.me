import SwiftData
import XCTest
@testable import FitMe

/// Step 7: the weekly review, plan_workouts validation (engine, reasons, deloads), apply and undo,
/// tool unlocking, memory facts, the rolling summary, the debug clock and migration.
@MainActor
final class CoachWeekTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext { container.mainContext }
    /// Saturday 12 December 2026, 17:00 in India.
    private let now = ISO8601DateFormatter().date(from: "2026-12-12T11:30:00Z")!
    private let nextMonday = "2026-12-14"

    override func setUp() async throws {
        let schema = Schema(JournalSchema.models)
        container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
    }

    private func fixture(_ at: Date? = nil) -> ScenarioFixture { ScenarioFixture(context: context, now: at ?? now) }

    private func tools(_ mode: CoachApplyMode = .askFirst, ledger: TurnLedger, at: Date? = nil) -> CoachWeekTools {
        let t = at ?? now
        return CoachWeekTools(context: context, health: FixedHealth(recovery: RecoverySnapshot()), now: { t }, ledger: ledger,
                              turnID: UUID(), applyMode: mode)
    }

    /// Runs get_week_review into the ledger.
    private func review(_ t: CoachWeekTools, _ ledger: TurnLedger) async -> JSONValue {
        let out = await t.review()
        ledger.add(out.jsonText)
        return out
    }

    private func reason(_ ref: String, code: String = "progress") -> JSONValue {
        ["code": .string(code), "text": "Next step from last week's sessions.", "evidence": [.string(ref)], "principle": "progressive-overload"]
    }

    /// Engine targets by key from the review: (load, reps, sets).
    private func engine(_ out: JSONValue) -> [String: (Double, Int, Int)] {
        var d: [String: (Double, Int, Int)] = [:]
        for l in out["plan_week"]?["lifts"]?.arrayValue ?? [] {
            guard let key = l["exercise_key"]?.stringValue, let e = l["engine"] else { continue }
            d[key] = (e["load_kg"]?.doubleValue ?? 0, e["reps"]?.intValue ?? 5, e["sets"]?.intValue ?? 3)
        }
        return d
    }

    private func session(_ date: String, _ title: String, _ lifts: [(key: String, load: Double, reps: Int, sets: Int, reason: JSONValue)],
                         ref: String) -> JSONValue {
        let ex = lifts.enumerated().map { i, l -> JSONValue in
            [
                "key": .string(l.key), "part": "main", "rest_seconds": 120, "reason": l.reason,
                "sets": .array((i == 0 ? [set((l.load * 0.6 / 2.5).rounded() * 2.5, 8, warmUp: true)] : []) + [set(l.load, l.reps, count: l.sets)]),
            ]
        }
        return ["date": .string(date), "title": .string(title), "summary": "Main lifts.", "reason": reason(ref),
                "exercises": .array(ex)]
    }

    private func set(_ load: Double, _ reps: Int, count: Int = 1, seconds: Int? = nil, warmUp: Bool = false) -> JSONValue {
        ["count": .number(Double(count)), "load_kg": .number(load), "reps": .number(Double(reps)),
         "seconds": seconds.map { .number(Double($0)) } ?? .null, "warm_up": .bool(warmUp)]
    }

    /// A full week that follows the engine.
    private func week(_ out: JSONValue, phase: String = "accumulate", override: [String: (Double, Int, Int, JSONValue)] = [:]) -> JSONValue {
        let ref = out["ref"]?.stringValue ?? ""
        let e = engine(out)
        func l(_ key: String) -> (key: String, load: Double, reps: Int, sets: Int, reason: JSONValue) {
            if let o = override[key] { return (key, o.0, o.1, o.2, o.3) }
            let t = e[key] ?? (20, 10, 3)
            return (key, t.0, t.1, t.2, .null)
        }
        return [
            "summary": "Next week", "block_phase": .string(phase), "focus": "Keep climbing.",
            "sessions": [
                session("2026-12-14", "Upper", [l("barbell_bench_press"), l("seated_cable_row"), l("db_shoulder_press")], ref: ref),
                session("2026-12-16", "Lower", [l("barbell_back_squat"), l("db_romanian_deadlift")], ref: ref),
                session("2026-12-18", "Full body", [l("barbell_deadlift"), l("goblet_squat")], ref: ref),
            ],
        ]
    }

    private func rejected(_ result: JSONValue) -> String {
        (result["rejected"]?.arrayValue ?? []).compactMap { $0["why"]?.stringValue }.joined(separator: " | ")
    }

    // MARK: Review

    func testWeeksReviewThisWeekOnSaturdayAndLastWeekOnAnEmptyMonday() {
        CoachScenarioCatalog.trainingBlock(fixture(), weeks: 3)
        let cal = JournalCalendar.calendar
        let (r, p) = tools(ledger: TurnLedger()).weeks()
        XCTAssertEqual(JournalCalendar.ymd.string(from: r), "2026-12-07")
        XCTAssertEqual(JournalCalendar.ymd.string(from: p), nextMonday)
        let monday = cal.date(byAdding: .day, value: 2, to: now)!
        let (r2, p2) = tools(ledger: TurnLedger(), at: monday).weeks()
        XCTAssertEqual(JournalCalendar.ymd.string(from: r2), "2026-12-07")
        XCTAssertEqual(JournalCalendar.ymd.string(from: p2), nextMonday)
    }

    func testNewUserPlansThisWeekUntilFriday() {
        let cal = JournalCalendar.calendar
        let wednesday = cal.date(byAdding: .day, value: -3, to: now)!   // 9 December
        let (_, p) = tools(ledger: TurnLedger(), at: wednesday).weeks()
        XCTAssertEqual(JournalCalendar.ymd.string(from: p), "2026-12-07", "nothing trained yet: start this week")
        let (_, p2) = tools(ledger: TurnLedger()).weeks()
        XCTAssertEqual(JournalCalendar.ymd.string(from: p2), nextMonday, "Saturday is too late in the week")
    }

    func testReviewCountsTheWeekAndGivesEngineTargets() async throws {
        CoachScenarioCatalog.trainingBlock(fixture(), weeks: 4)
        let ledger = TurnLedger()
        let out = await review(tools(ledger: ledger), ledger)
        XCTAssertEqual(out["review_week"]?["gym_done"]?.doubleValue, 3)
        XCTAssertEqual(out["review_week"]?["missed"]?.doubleValue, 0)
        XCTAssertEqual(out["block"]?["hard_weeks_in_a_row"]?.doubleValue, 4)
        XCTAssertEqual(out["block"]?["deload_suggested"], false)
        let bench = try XCTUnwrap(engine(out)["barbell_bench_press"])
        XCTAssertEqual(bench.0, 70, "67.5 × 5 all hit → 70")
        XCTAssertEqual(out["plan_week"]?["dates"]?.arrayValue?.count, 7)
    }

    func testDeloadSuggestedAfterLongHardBlock() async {
        CoachScenarioCatalog.trainingBlock(fixture(), weeks: 7, effort: 9, squatStallsLast: 2)
        let ledger = TurnLedger()
        let out = await review(tools(ledger: ledger), ledger)
        XCTAssertEqual(out["block"]?["deload_suggested"], true)
        XCTAssertTrue(out["block"]?["why"]?.stringValue?.contains("7 hard weeks") ?? false)
    }

    func testLongBlockWithoutFatigueIsNoDeload() async {
        // 7 hard weeks, every lift climbing, effort 7, no health data: no sign of fatigue.
        CoachScenarioCatalog.trainingBlock(fixture(), weeks: 7)
        let ledger = TurnLedger()
        let out = await review(tools(ledger: ledger), ledger)
        XCTAssertEqual(out["block"]?["hard_weeks_in_a_row"]?.doubleValue, 7)
        XCTAssertEqual(out["block"]?["deload_suggested"], false)
        XCTAssertEqual(out["block"]?["fatigue_signs"]?.arrayValue?.count, 0)
    }

    func testLongBlockWithALiftGoingBackwardsIsADeload() async {
        CoachScenarioCatalog.trainingBlock(fixture(), weeks: 6, benchStallsLast: 3)
        let ledger = TurnLedger()
        let out = await review(tools(ledger: ledger), ledger)
        XCTAssertEqual(out["block"]?["deload_suggested"], true)
        XCTAssertTrue(out["block"]?["why"]?.stringValue?.contains("going backwards") ?? false)
    }

    // MARK: plan_workouts

    func testWeekFollowingTheEngineIsProposedThenAppliedAndUndone() async throws {
        let f = fixture()
        CoachScenarioCatalog.trainingBlock(f, weeks: 4)
        let old = f.session(JournalCalendar.ymd.date(from: nextMonday)!, "Old plan",
                            [CoachScenarioCatalog.lift("barbell_bench_press", 60, [5, 5, 5], target: 5)], status: .planned)
        f.save()
        let ledger = TurnLedger()
        let t = tools(ledger: ledger)
        let out = await review(t, ledger)
        let blind = try t.propose(week(out))
        XCTAssertTrue(rejected(blind).contains("Old plan is already planned"), "a week never doubles a day by accident: \(rejected(blind))")
        let result = try t.propose(one(out) { $0["replaces"] = [.string("s:" + self.nextMonday)] })
        XCTAssertEqual(result["status"]?.stringValue, "shown_to_user_waiting_for_apply", rejected(result))
        XCTAssertEqual(result["card_sessions"]?.doubleValue, 3, "the fixed one joins the card")

        let actions = ProposalActions(context: context, now: { self.now })
        let p = try XCTUnwrap(actions.proposals(turn: t.turnID).last)
        let bench = try XCTUnwrap(p.changes.first?.weekSession?.exerciseReasons["barbell_bench_press"])
        XCTAssertEqual(bench.code, "progress")
        XCTAssertEqual(p.changes.first?.weekSession?.lastLoads["barbell_bench_press"], 67.5)

        actions.apply(p, ids: nil)
        let journal = Journal(context: context, now: { self.now })
        let start = JournalCalendar.ymd.date(from: nextMonday)!
        let end = JournalCalendar.calendar.date(byAdding: .day, value: 7, to: start)!
        var planned = journal.sessions(from: start, to: end).filter { !$0.isHidden }
        XCTAssertEqual(planned.count, 3)
        XCTAssertTrue(old.isHidden)
        XCTAssertEqual(journal.trainingWeek(startingOn: start)?.phase, .accumulate)
        XCTAssertEqual(planned.first?.strengthEntries.first?.workingSets.first?.targetLoadKg, 70)
        XCTAssertEqual(planned.first?.entries(in: .preWorkout).count, 3, "a warm-up for its muscles")
        XCTAssertEqual(planned.first?.entries(in: .postWorkout).count, 3, "and stretches")

        XCTAssertTrue(actions.undo(p, change: p.changes[0].id))
        planned = journal.sessions(from: start, to: end).filter { !$0.isHidden }
        XCTAssertEqual(planned.count, 3, "Monday's new session went and the old plan is back")
        XCTAssertFalse(old.isHidden)
    }

    func testDepartingFromTheEngineNeedsAReason() async throws {
        CoachScenarioCatalog.trainingBlock(fixture(), weeks: 4)
        let ledger = TurnLedger()
        let t = tools(ledger: ledger)
        let out = await review(t, ledger)
        let ref = out["ref"]?.stringValue ?? ""
        let noReason = try t.propose(week(out, override: ["barbell_bench_press": (72.5, 5, 3, .null)]))
        XCTAssertTrue(rejected(noReason).contains("engine target is 3 × 70 kg × 5"), rejected(noReason))
        XCTAssertEqual(noReason["accepted"]?.arrayValue?.count, 2, "the other sessions still go through")

        let l2 = TurnLedger()
        let t2 = tools(ledger: l2)
        let out2 = await review(t2, l2)
        let withReason = try t2.propose(week(out2, override: ["barbell_bench_press": (72.5, 5, 3, reason(ref, code: "goal"))]))
        XCTAssertEqual(withReason["accepted"]?.arrayValue?.count, 3, rejected(withReason))

        let l3 = TurnLedger()
        let t3 = tools(ledger: l3)
        let out3 = await review(t3, l3)
        let tooBig = try t3.propose(week(out3, override: ["barbell_bench_press": (85, 5, 3, reason(ref, code: "goal"))]))
        XCTAssertTrue(rejected(tooBig).contains("too big a jump"), rejected(tooBig))
        // Its retry with the fixed session joins the same card.
        let before = ProposalActions(context: context, now: { self.now }).proposals(turn: t3.turnID).count
        var monday = week(out3)
        if case .object(var o) = monday, let first = o["sessions"]?.arrayValue?.first { o["sessions"] = [first]; monday = .object(o) }
        let retry = try t3.propose(monday)
        XCTAssertEqual(retry["card_sessions"]?.doubleValue, 3, rejected(retry))
        XCTAssertEqual(ProposalActions(context: context, now: { self.now }).proposals(turn: t3.turnID).count, before)
    }

    /// The first session of a week, changed by `edit`.
    private func one(_ out: JSONValue, edit: (inout [String: JSONValue]) -> Void) -> JSONValue {
        guard case .object(var o) = week(out), case .object(var s0)? = o["sessions"]?.arrayValue?.first else { return .null }
        edit(&s0)
        o["sessions"] = [.object(s0)]
        return .object(o)
    }

    func testASessionFromARoutineKeepsItsWarmUpCardioStretchesAndPlank() async throws {
        CoachScenarioCatalog.trainingBlock(fixture(), weeks: 4)
        let journal = Journal(context: context, now: { self.now })
        func timed(_ key: String, _ sec: Int) -> WorkoutItem { .init(exerciseKey: key, sets: [.init(loadKg: 0, reps: 0, seconds: sec)]) }
        func move(_ key: String) -> WorkoutItem { .init(exerciseKey: key, sets: [.init(loadKg: 0, reps: 10)]) }
        // Seven warm-up moves, some of them strength exercises, as a real routine has.
        let warm = [timed("stationary_bike", 300), move("leg_swing_front"), move("leg_swing_side"), move("hip_90_90_switch"),
                    move("ankle_rock"), move("bodyweight_squat"), move("glute_bridge")]
        let squat = WorkoutItem(exerciseKey: "barbell_back_squat", sets: [.init(loadKg: 40, reps: 5, isWarmUp: true), .init(loadKg: 60, reps: 5)])
        let items = warm + [squat, timed("side_plank", 60), timed("stationary_bike", 900), timed("standing_quad_stretch", 60), timed("calf_wall_stretch", 60)]
        let routine = try journal.saveRoutine(name: "Lower", items: items, minutes: 75)
        routine.savedAt = nil   // saved before the workouts

        let ledger = TurnLedger()
        let t = tools(ledger: ledger)
        let out = await review(t, ledger)
        let row = try XCTUnwrap(out["plan_week"]?["routines"]?.arrayValue?.first)
        let parts = row["exercises"]?.arrayValue ?? []
        XCTAssertEqual(parts.filter { $0["part"]?.stringValue == "warm_up" }.count, 7)
        XCTAssertEqual(parts.filter { $0["part"]?.stringValue == "cardio" }.count, 1)
        let squatRow = try XCTUnwrap(parts.first { $0["key"]?.stringValue == "barbell_back_squat" })
        XCTAssertEqual(squatRow["sets"]?.arrayValue?.last?["load_kg"]?.doubleValue, 87.5, "last workout's weight, not the saved one")

        let squatTarget = try XCTUnwrap(engine(out)["barbell_back_squat"])
        let result = try t.propose(one(out) { s in
            s["routine"] = .string(CoachWeekTools.ref(routine))
            s["exercises"] = [
                ["key": "barbell_back_squat", "part": "main", "rest_seconds": 120, "reason": .null,
                 "sets": [set(40, 5, warmUp: true), set(squatTarget.0, squatTarget.1)]],
                ["key": "side_plank", "part": "main", "rest_seconds": 60, "sets": [set(0, 0, seconds: 60)], "reason": .null],
            ]
        })
        XCTAssertEqual(result["accepted"]?.arrayValue?.count, 1, rejected(result))
        let actions = ProposalActions(context: context, now: { self.now })
        actions.apply(try XCTUnwrap(actions.proposals(turn: t.turnID).last), ids: nil)
        let start = JournalCalendar.ymd.date(from: nextMonday)!
        let s = try XCTUnwrap(journal.sessions(from: start, to: start.addingTimeInterval(86_400)).first { !$0.isHidden })
        XCTAssertEqual(s.entries(in: .preWorkout).map { $0.performedExercise?.key }, warm.map(\.exerciseKey))
        XCTAssertEqual(s.cardioMinutes, 15)
        XCTAssertEqual(s.entries(in: .postWorkout).map { $0.performedExercise?.key }, ["standing_quad_stretch", "calf_wall_stretch"])
        XCTAssertEqual(s.entries(in: .main).last?.workingSets.first?.targetSeconds, 60)
        XCTAssertEqual(s.plannedDurationMin, 75)
    }

    func testTheFirstLiftGetsAWarmUpSetWhenTheCoachLeavesItOut() async throws {
        CoachScenarioCatalog.trainingBlock(fixture(), weeks: 4)
        let ledger = TurnLedger()
        let t = tools(ledger: ledger)
        let out = await review(t, ledger)
        let bench = try XCTUnwrap(engine(out)["barbell_bench_press"])
        let result = try t.propose(one(out) { s in
            s["exercises"] = [["key": "barbell_bench_press", "part": "main", "rest_seconds": 120, "reason": .null,
                               "sets": [set(bench.0, bench.1, count: bench.2)]]]
        })
        XCTAssertEqual(result["accepted"]?.arrayValue?.count, 1, rejected(result))
        let p = try XCTUnwrap(ProposalActions(context: context, now: { self.now }).proposals(turn: t.turnID).last)
        XCTAssertEqual(p.changes.first?.weekSession?.session.lifts.first?.warmUps.map(\.loadKg), [35], "about half of 70 kg")
    }

    func testDefaultStretchesMatchTheMusclesTrained() {
        fixture().base(goal: nil)
        let t = tools(ledger: TurnLedger())
        let catalog = ExerciseCatalog.ensure(in: context)
        func muscles(_ lifts: [String]) -> Set<MuscleGroup> {
            let d = t.warmUpAndCoolDown(for: lifts, available: Set(ExerciseCatalogVocabulary.equipment), restricted: [])
            XCTAssertEqual(d.pre.count, 3)
            XCTAssertEqual(d.post.count, 3)
            return Set((d.pre + d.post).compactMap { catalog[$0.exerciseKey]?.muscleGroup })
        }
        let legs: Set<MuscleGroup> = [.quads, .hamstrings, .glutes, .calves, .fullBody]
        XCTAssertTrue(muscles(["barbell_back_squat", "barbell_rdl", "seated_calf_raise"]).isSubset(of: legs))
        XCTAssertTrue(muscles(["barbell_bench_press", "seated_cable_row", "db_shoulder_press"]).isDisjoint(with: legs.subtracting([.fullBody])))
    }

    func testExtraWarmUpsAreTrimmedNotRejected() async throws {
        CoachScenarioCatalog.trainingBlock(fixture(), weeks: 4)
        let ledger = TurnLedger()
        let t = tools(ledger: ledger)
        let out = await review(t, ledger)
        var args = week(out)
        if case .object(var o) = args, var sessions = o["sessions"]?.arrayValue, case .object(var s0) = sessions[0],
           var ex = s0["exercises"]?.arrayValue, case .object(var e0) = ex[0] {
            e0["sets"] = .array([set(20, 10, warmUp: true), set(40, 5, warmUp: true), set(50, 3, warmUp: true), set(60, 2, warmUp: true)]
                + (e0["sets"]?.arrayValue ?? []).dropFirst())
            ex[0] = .object(e0); s0["exercises"] = .array(ex); sessions[0] = .object(s0); o["sessions"] = .array(sessions); args = .object(o)
        }
        let result = try t.propose(args)
        XCTAssertEqual(result["accepted"]?.arrayValue?.count, 3, rejected(result))
        let p = try XCTUnwrap(ProposalActions(context: context, now: { self.now }).proposals(turn: t.turnID).last)
        XCTAssertEqual(p.changes.first?.weekSession?.session.lifts.first?.warmUps.map(\.loadKg), [40, 50, 60])
    }

    func testDeloadWeekMustBeLighter() async throws {
        CoachScenarioCatalog.trainingBlock(fixture(), weeks: 7, effort: 9)
        let ledger = TurnLedger()
        let t = tools(ledger: ledger)
        let out = await review(t, ledger)
        // Last bench: 75 kg 3 × 5. A deload keeps load and about half the sets.
        let full = try t.propose(week(out, phase: "deload"))
        XCTAssertTrue(rejected(full).contains("about half the sets"), rejected(full))

        let l2 = TurnLedger()
        let t2 = tools(ledger: l2)
        let out2 = await review(t2, l2)
        var light: [String: (Double, Int, Int, JSONValue)] = [:]
        for (key, last) in [("barbell_bench_press", 75.0), ("seated_cable_row", 65.0), ("db_shoulder_press", 16.0),
                            ("barbell_back_squat", 95.0), ("db_romanian_deadlift", 30.0), ("barbell_deadlift", 115.0), ("goblet_squat", 20.0)] {
            let reps = ["seated_cable_row", "db_shoulder_press", "db_romanian_deadlift"].contains(key) ? 10 : key == "goblet_squat" ? 12 : 5
            light[key] = (last, reps, key == "goblet_squat" ? 1 : 2, .null)
        }
        let ok = try t2.propose(week(out2, phase: "deload", override: light))
        XCTAssertEqual(ok["accepted"]?.arrayValue?.count, 3, rejected(ok))
        let p = try XCTUnwrap(ProposalActions(context: context, now: { self.now }).proposals(turn: t2.turnID).last)
        XCTAssertEqual(p.changes.first?.weekSession?.exerciseReasons["barbell_bench_press"]?.code, "deload")
    }

    func testPastDaysAndRepeatedWorkoutsAreRejected() async throws {
        CoachScenarioCatalog.trainingBlock(fixture(), weeks: 4)
        let ledger = TurnLedger()
        let t = tools(ledger: ledger)
        let out = await review(t, ledger)
        let past = try t.propose(one(out) { $0["date"] = "2026-12-11" })
        XCTAssertTrue(rejected(past).contains("from today"), rejected(past))
        let far = try t.propose(one(out) { $0["date"] = "2027-06-01" })
        XCTAssertEqual(far["status"]?.stringValue, "nothing_valid")
        _ = try t.propose(week(out))
        let again = try t.propose(week(out))
        XCTAssertEqual(again["status"]?.stringValue, "nothing_valid")
        XCTAssertTrue(rejected(again).contains("already on a card"))
    }

    func testPlanWorkoutsOnlyOfferedAfterTheReview() async throws {
        CoachScenarioCatalog.trainingBlock(fixture(), weeks: 2)
        let ledger = TurnLedger()
        let t = tools(ledger: ledger)
        let call = ToolCall(callID: "c1", name: "get_week_review", arguments: "{}")
        let model = ScriptedModel([ScriptedModel.calls([call]), ScriptedModel.text("Here's your week.")])
        let loop = ToolLoop(model: model, instructions: "Coach.", tools: t.tools)
        _ = try await loop.loop(history: [ResponseItem.user("Plan next week")])
        XCTAssertEqual(model.requests[0].tools, ["get_week_review"])
        XCTAssertEqual(model.requests[1].tools, ["get_week_review", "plan_workouts"])
    }

    // MARK: Memory

    func testRememberForgetAndTheMemoryBlock() throws {
        let memory = CoachMemory(context: context, now: { self.now })
        XCTAssertNil(memory.block())
        let saved = try memory.remember(["fact": "Trains at home on Fridays with dumbbells only.", "category": "schedule"])
        XCTAssertEqual(saved["status"]?.stringValue, "remembered")
        let again = try memory.remember(["fact": "trains at home on fridays with dumbbells only.", "category": "schedule"])
        XCTAssertEqual(again["status"]?.stringValue, "already_remembered")
        XCTAssertThrowsError(try memory.remember(["fact": "ok", "category": "other"]))
        let block = try XCTUnwrap(memory.block()).jsonText
        XCTAssertTrue(block.contains("Fridays"))
        let ref = try XCTUnwrap(saved["ref"]?.stringValue)
        XCTAssertTrue(block.contains(ref))
        XCTAssertEqual(try memory.forget(["ref": .string(ref)])["status"]?.stringValue, "forgotten")
        XCTAssertNil(memory.block())
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<CoachMemoryFact>()), 1, "kept, just inactive")
        let day = JournalCalendar.ymd.string(from: now)
        _ = try memory.remember(["fact": "Travelling with no gym nearby.", "category": "schedule", "until": .string(day)])
        XCTAssertNotNil(memory.block(), "true to the end of its last day")
        let tomorrow = CoachMemory(context: context, now: { self.now.addingTimeInterval(86_400) })
        XCTAssertNil(tomorrow.block(), "then it is no longer sent")
    }

    /// A model whose one-shot call returns a summary, recording what it was given.
    final class SummaryModel: CoachModel {
        var inputs: [String] = []
        func complete(instructions: String, input: String, schema: [String: Any]) async throws -> String {
            inputs.append(input)
            return #"{"summary":"The user's sister's wedding is on 14 March; they want to be in top shape."}"#
        }
    }

    func testOldTurnsFoldIntoTheSummaryInBatches() async throws {
        let store = CoachThreadStore(context: context)
        for i in 1...35 {
            let turn = UUID()
            store.append([ResponseItem.user(i == 2 ? "My sister's wedding is on 14 March." : "Check-in \(i)")], turnID: turn, at: now)
            store.append([ResponseItem.assistant("Noted \(i).")], turnID: turn, at: now)
        }
        let memory = CoachMemory(context: context, now: { self.now })
        let model = SummaryModel()
        let folded1 = await memory.foldIfNeeded(model: model)
        XCTAssertFalse(folded1, "5 older turns: not enough to fold yet")
        for i in 36...45 {
            let turn = UUID()
            store.append([ResponseItem.user("Check-in \(i)")], turnID: turn, at: now)
        }
        let folded2 = await memory.foldIfNeeded(model: model)
        XCTAssertTrue(folded2)
        XCTAssertEqual(model.inputs.count, 1)
        XCTAssertTrue(model.inputs[0].contains("14 March"))
        XCTAssertTrue(store.thread().summary.contains("14 March"))
        XCTAssertTrue(try XCTUnwrap(memory.block()).jsonText.contains("wedding"))
        // Nothing new to fold: no second call.
        let folded3 = await memory.foldIfNeeded(model: model)
        XCTAssertFalse(folded3)
        XCTAssertEqual(model.inputs.count, 1)
    }

    // MARK: Clock and prompt

    func testDebugClockMovesTheDate() {
        let defaults = UserDefaults.standard
        defer { defaults.removeObject(forKey: AppClock.offsetKey) }
        defaults.set(3, forKey: AppClock.offsetKey)
        XCTAssertEqual(AppClock.now.timeIntervalSince(Date()), 3 * 86_400, accuracy: 5)
        defaults.set(0, forKey: AppClock.offsetKey)
        XCTAssertEqual(AppClock.now.timeIntervalSince(Date()), 0, accuracy: 5)
    }

    func testReviewModeHasItsOwnOverlay() {
        XCTAssertTrue(CoachAgentPrompt.instructions(mode: .review).contains("Mode: weekly review"))
        XCTAssertFalse(CoachAgentPrompt.instructions(mode: .chat).contains("Mode: weekly review"))
        let block = CoachAgentPrompt.nowBlock(context: context, now: now, painReports: [], mode: .review).jsonText
        XCTAssertTrue(block.contains("Mode: review."))
    }

    // MARK: Migration

    /// A journal saved before step 7 (no memory facts, weeks without a phase) opens and takes both.
    func testOldStoreOpensWithMemoryAndPhases() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("migrate7-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("default.store")
        let oldModels = JournalSchema.models.filter { ObjectIdentifier($0) != ObjectIdentifier(CoachMemoryFact.self) }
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
        ctx.insert(CoachMemoryFact(text: "Trains at home on Fridays.", category: "schedule"))
        let week = try XCTUnwrap(try ctx.fetch(FetchDescriptor<TrainingWeek>()).first)
        XCTAssertEqual(week.phase, .accumulate)
        week.phaseRaw = "deload"
        try ctx.save()
        XCTAssertEqual(try ctx.fetchCount(FetchDescriptor<CoachMemoryFact>()), 1)
    }
}
