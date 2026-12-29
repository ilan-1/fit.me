import SwiftData
import XCTest
@testable import FitMe

/// Planning a workout on its own, editing every part of a planned one, deleting, routines and the
/// schedule: each applied and undone.
@MainActor
final class CoachAnytimeTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext { container.mainContext }
    /// Saturday 12 December 2026, 17:00 in India.
    private let now = ISO8601DateFormatter().date(from: "2026-12-12T11:30:00Z")!
    private let today = "2026-12-12"
    private var journal: Journal { Journal(context: context, now: { self.now }) }
    private var actions: ProposalActions { ProposalActions(context: context, now: { self.now }) }

    override func setUp() async throws {
        let schema = Schema(JournalSchema.models)
        container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        CoachScenarioCatalog.trainingBlock(ScenarioFixture(context: context, now: now), weeks: 4)
    }

    private func date(_ s: String) -> Date { JournalCalendar.parseDay(s)! }

    private func gym(_ day: String) -> [Session] {
        journal.sessions(from: date(day), to: date(day).addingTimeInterval(86_400)).filter { !$0.isHidden && $0.kind == .gym }
    }

    private func set(_ load: Double, _ reps: Int, count: Int = 3, seconds: Int? = nil) -> JSONValue {
        ["count": .number(Double(count)), "load_kg": .number(load), "reps": .number(Double(reps)),
         "seconds": seconds.map { .number(Double($0)) } ?? .null, "warm_up": false]
    }

    private func exercise(_ key: String, _ sets: JSONValue, part: String = "main") -> JSONValue {
        ["key": .string(key), "part": .string(part), "rest_seconds": 90, "note": .null, "sets": [sets], "reason": .null]
    }

    @discardableResult
    private func planLower(_ day: String) throws -> Session {
        func lift(_ key: String, _ kg: Double) -> WorkoutItem {
            .init(exerciseKey: key, sets: [.init(loadKg: kg, reps: 5), .init(loadKg: kg, reps: 5)], restSeconds: 120, block: .main)
        }
        let s = try journal.planWorkout(title: "Lower", on: date(day), minutes: 60, items: [
            lift("barbell_back_squat", 87.5), lift("db_romanian_deadlift", 30),
            .init(exerciseKey: "stationary_bike", sets: [.init(loadKg: 0, reps: 0, seconds: 900)], block: .cardio),
        ])
        try context.save()
        return s
    }

    // MARK: One workout

    private func weekTools(_ ledger: TurnLedger) -> CoachWeekTools {
        CoachWeekTools(context: context, health: nil, now: { self.now }, ledger: ledger, turnID: UUID(), applyMode: .askFirst)
    }

    private func plan(_ t: CoachWeekTools, _ ledger: TurnLedger, day: String, title: String = "Shoulders", replaces: [String] = [],
                      exercises: [JSONValue], minutes: Int? = nil) async throws -> JSONValue {
        let out = await t.review()
        ledger.add(out.jsonText)
        let ref = out["ref"]?.stringValue ?? ""
        let reason: JSONValue = ["code": "preference", "text": "You asked for this one today.", "evidence": [.string(ref)], "principle": "your-choice"]
        let length: JSONValue = minutes.map { .number(Double($0)) } ?? .null
        let instead: [JSONValue] = replaces.map { .string($0) }
        let session: JSONValue = [
            "date": .string(day), "routine": .null, "replaces": .array(instead), "title": .string(title), "summary": "",
            "minutes": length, "no_cardio": false, "reason": reason, "exercises": .array(exercises),
        ]
        return try t.propose(["summary": .string(title), "block_phase": .null, "focus": .null, "sessions": [session]])
    }

    func testAWorkoutOnItsOwnGoesBesideWhatIsPlannedAndLeavesTheWeekAlone() async throws {
        let lower = try planLower(today)
        let ledger = TurnLedger()
        let t = weekTools(ledger)
        let result = try await plan(t, ledger, day: today, exercises: [exercise("db_lateral_raise", set(8, 12))], minutes: 30)
        XCTAssertEqual(result["accepted"]?.arrayValue?.count, 1, result.jsonText)
        XCTAssertTrue(result["also_stay_planned"]?.jsonText.contains("Lower") ?? false, result.jsonText)
        let p = try XCTUnwrap(actions.proposals(turn: t.turnID).last)
        XCTAssertEqual(p.changes[0].weekSession?.lengthLine, "30 min, no cardio")
        actions.apply(p, ids: nil)
        XCTAssertEqual(Set(gym(today).map(\.title)), ["Lower", "Shoulders"])
        XCTAssertNil(journal.trainingWeek(startingOn: now), "only a planned week sets a week's phase and focus")
        XCTAssertTrue(journal.routines().isEmpty, "not saved as a routine")
        XCTAssertTrue(actions.undo(p, change: p.changes[0].id))
        XCTAssertEqual(gym(today).map(\.id), [lower.id])
    }

    func testAWorkoutCanTakeThePlaceOfAnother() async throws {
        let lower = try planLower(today)
        let ledger = TurnLedger()
        let t = weekTools(ledger)
        let result = try await plan(t, ledger, day: today, replaces: ["s:" + today], exercises: [exercise("db_lateral_raise", set(8, 12))])
        XCTAssertEqual(result["accepted"]?.arrayValue?.count, 1, result.jsonText)
        let p = try XCTUnwrap(actions.proposals(turn: t.turnID).last)
        actions.apply(p, ids: nil)
        XCTAssertEqual(gym(today).map(\.title), ["Shoulders"])
        XCTAssertTrue(actions.undo(p, change: p.changes[0].id))
        XCTAssertEqual(gym(today).map(\.id), [lower.id])
    }

    func testARideAloneIsAWorkout() async throws {
        let ledger = TurnLedger()
        let result = try await plan(weekTools(ledger), ledger, day: "2026-12-13", title: "Easy ride",
                                    exercises: [exercise("stationary_bike", set(0, 0, count: 1, seconds: 1200), part: "cardio")], minutes: 30)
        XCTAssertEqual(result["accepted"]?.arrayValue?.count, 1, result.jsonText)
        let items = ((try? context.fetch(FetchDescriptor<CoachProposal>())) ?? []).last?.changes.first?.weekSession?.session.items ?? []
        XCTAssertEqual(items.map(\.exerciseKey), ["stationary_bike"], "just the ride")
    }

    // MARK: Editing and deleting

    /// Runs one change and returns its proposal, applied unless it waits for a tap.
    private func change(_ fields: [String: JSONValue], day: String) throws -> CoachProposal {
        let ledger = TurnLedger()
        ledger.add("s:" + day)
        let t = CoachPlanTools(context: context, now: { self.now }, ledger: ledger, turnID: UUID(), applyMode: .automatically)
        var c: [String: JSONValue] = ["session": .string("s:" + day),
                                      "reason": ["code": "preference", "text": "You asked for it.", "evidence": [.string("s:" + day)], "principle": "your-choice"]]
        c.merge(fields) { _, new in new }
        let out = try t.propose(["summary": "Change", "changes": [.object(c)]])
        return try XCTUnwrap(actions.proposals(turn: t.turnID).last, out.jsonText)
    }

    private func keys(_ s: Session, _ block: SessionBlock = .main) -> [String] { s.entries(in: block).compactMap { $0.performedExercise?.key } }

    func testAddRemoveAndReorderInAPlannedWorkoutUndo() throws {
        let s = try planLower(today)
        let add = try change(["op": "add_exercise", "exercise_key": "goblet_squat", "add_count": 3, "load_kg": 20, "reps": 12, "position": 2], day: today)
        XCTAssertEqual(keys(s), ["barbell_back_squat", "goblet_squat", "db_romanian_deadlift"])
        XCTAssertEqual(s.entries(in: .main)[1].workingSets.map(\.targetLoadKg), [20, 20, 20])

        let move = try change(["op": "move_exercise", "exercise_key": "db_romanian_deadlift", "position": 1], day: today)
        XCTAssertEqual(keys(s), ["db_romanian_deadlift", "barbell_back_squat", "goblet_squat"])
        XCTAssertTrue(actions.undo(move, change: move.changes[0].id))
        XCTAssertEqual(keys(s), ["barbell_back_squat", "goblet_squat", "db_romanian_deadlift"])

        let remove = try change(["op": "remove_exercise", "exercise_key": "barbell_back_squat"], day: today)
        XCTAssertEqual(keys(s), ["goblet_squat", "db_romanian_deadlift"])
        XCTAssertTrue(actions.undo(remove, change: remove.changes[0].id))
        XCTAssertEqual(keys(s), ["barbell_back_squat", "goblet_squat", "db_romanian_deadlift"])
        XCTAssertEqual(s.entries(in: .main)[0].workingSets.map(\.targetLoadKg), [87.5, 87.5])

        XCTAssertTrue(actions.undo(add, change: add.changes[0].id))
        XCTAssertEqual(keys(s), ["barbell_back_squat", "db_romanian_deadlift"])
    }

    func testCardioTimeChangesAndUndoes() throws {
        let s = try planLower(today)
        let p = try change(["op": "set_targets", "exercise_key": "stationary_bike", "seconds": 1500], day: today)
        XCTAssertEqual(s.cardioMinutes, 25)
        XCTAssertEqual(s.plannedDurationMin, 70, "ten minutes longer")
        XCTAssertEqual(CoachChangeText.short(try XCTUnwrap(journal.coachChanges(for: s).last)), "25 min")
        XCTAssertTrue(p.changes[0].title.contains("25 min"), p.changes[0].title)
        XCTAssertTrue(actions.undo(p, change: p.changes[0].id))
        XCTAssertEqual(s.cardioMinutes, 15)
        XCTAssertEqual(s.plannedDurationMin, 60)
    }

    func testDeletingAFinishedWorkoutAlwaysAsks() throws {
        let planned = try planLower(today)
        let p = try change(["op": "delete_workout"], day: today)
        XCTAssertTrue(planned.isHidden, "a planned one goes at once in automatic mode")
        XCTAssertTrue(actions.undo(p, change: p.changes[0].id))
        XCTAssertFalse(planned.isHidden)

        let done = try XCTUnwrap(gym("2026-12-11").first)
        let ask = try change(["op": "delete_workout"], day: "2026-12-11")
        XCTAssertFalse(done.isHidden)
        XCTAssertEqual(ask.status, .pending)
        actions.apply(ask, ids: nil)
        XCTAssertTrue(done.isHidden)
        XCTAssertTrue(actions.undo(ask, change: ask.changes[0].id))
        XCTAssertFalse(done.isHidden)
    }

    // MARK: Routines and schedule

    private func setup() -> CoachSetupTools {
        CoachSetupTools(context: context, now: { self.now }, ledger: TurnLedger(), turnID: UUID(), applyMode: .automatically)
    }

    func testARoutineIsMadeChangedDeletedAndEachUndone() throws {
        let t = setup()
        let made = try t.saveRoutine(["action": "create", "name": "Push day", "why": "You asked for it.",
                                      "exercises": [exercise("barbell_bench_press", set(60, 5)), exercise("db_shoulder_press", set(16, 10))]])
        XCTAssertEqual(made["status"]?.stringValue, "applied", made.jsonText)
        let r = try XCTUnwrap(journal.routines().first)
        XCTAssertEqual(r.madeByRaw, "coach")
        XCTAssertEqual(r.items.filter { $0.block == .preWorkout }.count, 3, "with a warm-up")
        XCTAssertEqual(journal.items(of: r).first { $0.exerciseKey == "barbell_bench_press" }?.top?.loadKg, 60,
                       "its own weight, not the last workout's, until bench is done again")
        XCTAssertThrowsError(try t.saveRoutine(["action": "create", "name": "push day", "why": "Again.",
                                                "exercises": [exercise("barbell_bench_press", set(60, 5))]]), "the name is taken")

        let t2 = setup()
        _ = try t2.saveRoutine(["action": "change", "routine": .string(CoachWeekTools.ref(r)), "minutes": 45, "why": "Shorter.",
                                "exercises": [exercise("barbell_bench_press", set(60, 5))]])
        XCTAssertEqual(r.items.filter { $0.block == .main }.map(\.exerciseKey), ["barbell_bench_press"])
        XCTAssertEqual(r.plannedMinutes, 45)
        let changed = try XCTUnwrap(actions.proposals(turn: t2.turnID).last)
        XCTAssertTrue(actions.undo(changed, change: changed.changes[0].id))
        XCTAssertEqual(r.items.filter { $0.block == .main }.count, 2)
        XCTAssertEqual(r.plannedMinutes, 60)

        let t3 = setup()
        let id = r.id
        _ = try t3.saveRoutine(["action": "delete", "routine": .string(CoachWeekTools.ref(r)), "why": "You asked for it."])
        XCTAssertTrue(journal.routines().isEmpty)
        let deleted = try XCTUnwrap(actions.proposals(turn: t3.turnID).last)
        XCTAssertTrue(actions.undo(deleted, change: deleted.changes[0].id))
        XCTAssertEqual(journal.routines().map(\.id), [id])
        XCTAssertEqual(journal.routines().first?.items.count, 8)

        let first = try XCTUnwrap(actions.proposals(turn: t.turnID).last)
        XCTAssertTrue(actions.undo(first, change: first.changes[0].id))
        XCTAssertTrue(journal.routines().isEmpty)
    }

    func testMoreGymDaysKeepThePastWeeksStreak() throws {
        let before = journal.streak(now: now)
        XCTAssertEqual(before, 4)
        let t = setup()
        _ = try t.updateSetup(["gym_days": ["Mon", "Tue", "Thu", "Sat"], "session_length_min": .null, "other_sports": .null, "why": "One more day."])
        XCTAssertEqual(journal.weeklyTargets(weeks: 2, now: now), [3, 4])
        XCTAssertEqual(journal.streak(now: now), 3, "only this week has the new target")
        let p = try XCTUnwrap(actions.proposals(turn: t.turnID).last)
        XCTAssertTrue(actions.undo(p, change: p.changes[0].id))
        XCTAssertEqual(journal.streak(now: now), before)
        XCTAssertEqual(journal.schedule()?.earlierTargets, [])
    }

    func testTheScheduleChangesAndUndoes() throws {
        let t = setup()
        let out = try t.updateSetup(["gym_days": ["Sat", "Tue", "Thu"], "session_length_min": 45, "other_sports": .null, "why": "Your new days."])
        XCTAssertEqual(out["accepted"]?.arrayValue?.compactMap(\.stringValue), ["Gym days: Mon, Wed, Fri → Tue, Thu, Sat", "Workout length: 60 min → 45 min"])
        XCTAssertEqual(journal.schedule()?.preferredDays, [2, 4, 6])
        XCTAssertEqual(journal.schedule()?.sessionLengthMin, 45)
        let p = try XCTUnwrap(actions.proposals(turn: t.turnID).last)
        for c in p.changes { XCTAssertTrue(actions.undo(p, change: c.id)) }
        XCTAssertEqual(journal.schedule()?.preferredDays, [1, 3, 5])
        XCTAssertEqual(journal.schedule()?.sessionLengthMin, 60)
        XCTAssertThrowsError(try t.updateSetup(["gym_days": ["Mon", "Wed", "Fri"], "session_length_min": .null, "other_sports": .null, "why": "Same."]))
    }
}
