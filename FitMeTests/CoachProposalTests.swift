import SwiftData
import XCTest
@testable import FitMe

/// Step 4: proposals with reasons, validation, apply, undo, the auto switch and migration.
@MainActor
final class CoachProposalTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext { container.mainContext }
    /// A fixed Wednesday noon, so week maths is stable.
    private let now = ISO8601DateFormatter().date(from: "2026-12-09T12:00:00Z")!

    override func setUp() async throws {
        let schema = Schema(JournalSchema.models)
        container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
    }

    private func fixture() -> ScenarioFixture { ScenarioFixture(context: context, now: now) }

    private func tools(_ mode: CoachApplyMode = .askFirst, health: RecoverySnapshot = RecoverySnapshot(),
                       ledger: TurnLedger? = nil) -> CoachPlanTools {
        CoachPlanTools(context: context, health: FixedHealth(recovery: health), now: { self.now }, ledger: ledger ?? TurnLedger(),
                       turnID: UUID(), applyMode: mode)
    }

    private var todayRef: String { "s:" + JournalCalendar.ymd.string(from: fixture().today) }

    /// Bench 55 → 57.5 → 60 all hit, planned today at 60.
    private func seedBench() -> Session {
        let f = fixture()
        f.base()
        for (back, load) in [(3, 55.0), (2, 57.5), (1, 60.0)] {
            f.session(f.day(weeksAgo: back, weekday: 0), "Upper", [
                .init(key: "barbell_bench_press", sets: ScenarioFixture.sets(load, [5, 5, 5], target: 5)),
            ])
        }
        let s = f.session(f.today, "Upper", [
            .init(key: "barbell_bench_press", sets: ScenarioFixture.sets(60, [5, 5, 5], target: 5)),
            .init(key: "seated_cable_row", sets: ScenarioFixture.sets(50, [10, 10, 10], target: 10)),
        ], status: .planned)
        f.save()
        return s
    }

    private func change(op: String = "set_targets", session: String? = nil, key: String? = "barbell_bench_press",
                        labels: [String]? = nil, load: Double? = nil, reps: Int? = nil, add: Int? = nil,
                        newKey: String? = nil, newDate: String? = nil, code: String = "progress",
                        evidence: [String]) -> JSONValue {
        let c: JSONValue = [
            "op": .string(op), "session": .string(session ?? todayRef),
            "exercise_key": key.map { .string($0) } ?? .null,
            "set_labels": labels.map { .array($0.map { .string($0) }) } ?? .null,
            "load_kg": load.map { .number($0) } ?? .null,
            "reps": reps.map { .number(Double($0)) } ?? .null,
            "add_count": add.map { .number(Double($0)) } ?? .null,
            "new_exercise_key": newKey.map { .string($0) } ?? .null,
            "new_date": newDate.map { .string($0) } ?? .null,
            "reason": ["code": .string(code), "text": "All sets hit with reps to spare last time.",
                       "evidence": .array(evidence.map { .string($0) }), "principle": "progressive-overload"],
        ]
        return c
    }

    /// Calls get_next_targets so the ledger holds its refs, and returns one of them.
    private func evidence(_ t: CoachPlanTools) throws -> String {
        let out = try t.nextTargets(["session": .string(todayRef)])
        let lifts = try XCTUnwrap(out["lifts"]?.arrayValue)
        t.ledger.add(out.jsonText)
        let ev = lifts.first?["suggested"]?["evidence"]?.arrayValue?.first?.stringValue
        return try XCTUnwrap(ev, out.jsonText)
    }

    private func targets(_ s: Session, _ key: String) -> [Double] {
        s.entries(in: .main).first { $0.performedExercise?.key == key }!.workingSets.map(\.targetLoadKg)
    }

    // MARK: Validation

    func testEngineSuggestsBenchUpWithEvidence() throws {
        _ = seedBench()
        let out = try tools().nextTargets(["session": .string(todayRef)])
        let bench = try XCTUnwrap(out["lifts"]?.arrayValue?.first)
        XCTAssertEqual(bench["suggested"]?["load_kg"]?.doubleValue, 62.5)
        XCTAssertEqual(bench["suggested"]?["direction"]?.stringValue, "up")
        XCTAssertFalse(bench["suggested"]?["evidence"]?.arrayValue?.isEmpty ?? true)
    }

    func testEvidenceMustComeFromThisTurn() throws {
        _ = seedBench()
        let t = tools()
        XCTAssertThrowsError(try t.validate(change(load: 62.5, evidence: ["h:barbell_bench_press:2020-01-01"])))
        let ev = try evidence(t)
        let (c, snap) = try t.validate(change(load: 62.5, evidence: [ev]))
        XCTAssertEqual(c.direction, .up)
        XCTAssertEqual(c.loadKg, 62.5)
        XCTAssertNil(snap)
        XCTAssertThrowsError(try t.validate(change(load: 62.5, code: "because", evidence: [ev])), "unknown code")
    }

    func testLoadSnapsToStep() throws {
        _ = seedBench()
        let t = tools()
        let ev = try evidence(t)
        let (c, snap) = try t.validate(change(load: 63, evidence: [ev]))
        XCTAssertEqual(c.loadKg, 62.5)
        XCTAssertNotNil(snap)
    }

    func testJumpOverTenPercentIsRejected() throws {
        _ = seedBench()
        let t = tools()
        let ev = try evidence(t)
        XCTAssertThrowsError(try t.validate(change(load: 70, evidence: [ev])))
        XCTAssertNoThrow(try t.validate(change(load: 62.5, evidence: [ev])))
    }

    func testPainRestrictionBlocksIncrease() throws {
        _ = seedBench()
        context.insert(Restriction(exerciseKey: "barbell_bench_press", startDate: fixture().daysAgo(5)))
        try context.save()
        let t = tools()
        let ev = try evidence(t)
        XCTAssertThrowsError(try t.validate(change(load: 62.5, evidence: [ev])))
        XCTAssertNoThrow(try t.validate(change(load: 55, code: "avoid_discomfort", evidence: [ev])))
    }

    func testPoorRecoveryHoldsIncreaseUnlessUserAsked() throws {
        _ = seedBench()
        let t = tools(health: RecoverySnapshot(sleepHours: 4.5, restingHR: 63, restingHRBaseline: 55))
        let ev = try evidence(t)
        XCTAssertThrowsError(try t.validate(change(load: 62.5, evidence: [ev])))
        XCTAssertNoThrow(try t.validate(change(load: 62.5, code: "preference", evidence: [ev])))
    }

    func testPastSessionsAndBadOpsAreRejected() throws {
        _ = seedBench()
        let t = tools()
        let ev = try evidence(t)
        let past = "s:" + JournalCalendar.ymd.string(from: fixture().day(weeksAgo: 1, weekday: 0))
        XCTAssertThrowsError(try t.validate(change(session: past, load: 62.5, evidence: [ev])))
        XCTAssertThrowsError(try t.validate(change(op: "delete_session", evidence: [ev])))
        XCTAssertThrowsError(try t.validate(change(key: "barbell_deadlift", load: 100, evidence: [ev])), "not in session")
        XCTAssertThrowsError(try t.validate(change(op: "remove_sets", labels: ["1", "2", "3"], evidence: [ev])), "keeps one set")
    }

    func testChangeThatKeepsTargetsIsRejected() throws {
        _ = seedBench()
        let t = tools()
        let ev = try evidence(t)
        XCTAssertThrowsError(try t.validate(change(load: 60, reps: 5, code: "repeat", evidence: [ev])))
    }

    func testSameSetsTwiceInOneTurnIsRejected() throws {
        _ = seedBench()
        let t = tools()
        let ev = try evidence(t)
        let out = try t.propose(["summary": "Lighter", "changes": [
            change(labels: ["1", "2"], load: 55, code: "recovery", evidence: [ev]),
            change(op: "remove_sets", labels: ["3"], code: "recovery", evidence: [ev]),
            change(load: 57.5, code: "recovery", evidence: [ev]),
        ]])
        XCTAssertEqual(out["accepted"]?.arrayValue?.count, 2)
        XCTAssertEqual(out["rejected"]?.arrayValue?.count, 1)
        let again = try t.propose(["summary": "Again", "changes": [change(labels: ["1"], load: 57.5, code: "recovery", evidence: [ev])]])
        XCTAssertEqual(again["status"]?.stringValue, "nothing_valid")
    }

    // MARK: Apply and undo

    func testAskFirstSavesCardThenApplyAndUndo() throws {
        let s = seedBench()
        let t = tools()
        let ev = try evidence(t)
        let out = try t.propose(["summary": "Bench up", "changes": [change(load: 62.5, evidence: [ev])]])
        XCTAssertEqual(out["status"]?.stringValue, "shown_to_user_waiting_for_apply")
        XCTAssertEqual(targets(s, "barbell_bench_press"), [60, 60, 60], "nothing changes before Apply")
        let p = try XCTUnwrap(ProposalActions(context: context, now: { self.now }).proposals(turn: t.turnID).first)
        XCTAssertEqual(p.status, .pending)

        let actions = ProposalActions(context: context, now: { self.now })
        actions.apply(p, ids: nil)
        XCTAssertEqual(targets(s, "barbell_bench_press"), [62.5, 62.5, 62.5])
        let applied = try XCTUnwrap(p.changes.first)
        XCTAssertTrue(applied.isApplied)
        let journal = Journal(context: context, now: { self.now })
        let record = try XCTUnwrap(journal.coachChanges(for: s).first)
        XCTAssertEqual(record.reasonCode, "progress")
        XCTAssertEqual(record.evidence, [ev])
        XCTAssertEqual(record.proposalID, p.id)
        XCTAssertEqual(record.why?.principle, "progressive-overload")

        XCTAssertTrue(actions.undo(p, change: applied.id))
        XCTAssertEqual(targets(s, "barbell_bench_press"), [60, 60, 60])
        XCTAssertTrue(p.changes.first!.undone)
        XCTAssertTrue(journal.coachChanges(for: s).isEmpty)
    }

    func testDismissLeavesPlanAlone() throws {
        let s = seedBench()
        let t = tools()
        let ev = try evidence(t)
        _ = try t.propose(["summary": "Bench up", "changes": [change(load: 62.5, evidence: [ev])]])
        let actions = ProposalActions(context: context, now: { self.now })
        let p = try XCTUnwrap(actions.proposals(turn: t.turnID).first)
        actions.dismiss(p)
        XCTAssertEqual(p.status, .dismissed)
        XCTAssertEqual(targets(s, "barbell_bench_press"), [60, 60, 60])
    }

    func testAutomaticModeAppliesAtOnce() throws {
        let s = seedBench()
        let t = tools(.automatically)
        let ev = try evidence(t)
        let out = try t.propose(["summary": "Bench up", "changes": [change(load: 62.5, evidence: [ev])]])
        XCTAssertEqual(out["status"]?.stringValue, "applied")
        XCTAssertEqual(targets(s, "barbell_bench_press"), [62.5, 62.5, 62.5])
        let p = try XCTUnwrap(ProposalActions(context: context, now: { self.now }).proposals(turn: t.turnID).first)
        XCTAssertTrue(p.autoApplied)
    }

    func testAddAndRemoveSetsUndo() throws {
        let s = seedBench()
        let t = tools(.automatically)
        let ev = try evidence(t)
        let actions = ProposalActions(context: context, now: { self.now })
        let row = { s.entries(in: .main).first { $0.performedExercise?.key == "seated_cable_row" }! }

        _ = try t.propose(["summary": "More rows", "changes": [change(op: "add_sets", key: "seated_cable_row", add: 1, code: "goal", evidence: [ev])]])
        XCTAssertEqual(row().workingSets.count, 4)
        let add = try XCTUnwrap(actions.proposals(turn: t.turnID).last)
        XCTAssertTrue(actions.undo(add, change: add.changes[0].id))
        XCTAssertEqual(row().workingSets.count, 3)

        let label = row().workingSets.last!.label
        _ = try t.propose(["summary": "Fewer rows", "changes": [change(op: "remove_sets", key: "seated_cable_row", labels: [label], code: "time", evidence: [ev])]])
        XCTAssertEqual(row().workingSets.count, 2)
        let remove = try XCTUnwrap(actions.proposals(turn: t.turnID).last)
        XCTAssertTrue(actions.undo(remove, change: remove.changes[0].id))
        XCTAssertEqual(row().workingSets.count, 3)
        XCTAssertEqual(row().workingSets.map(\.targetLoadKg), [50, 50, 50])
    }

    func testSwapAndMoveUndo() throws {
        let s = seedBench()
        let t = tools(.automatically)
        let ev = try evidence(t)
        let actions = ProposalActions(context: context, now: { self.now })
        let keys = { s.entries(in: .main).compactMap { $0.performedExercise?.key } }

        _ = try t.propose(["summary": "Swap", "changes": [change(op: "swap_exercise", key: "seated_cable_row", newKey: "one_arm_db_row", code: "equipment", evidence: [ev])]])
        XCTAssertTrue(keys().contains("one_arm_db_row"))
        let swap = try XCTUnwrap(actions.proposals(turn: t.turnID).last)
        XCTAssertTrue(actions.undo(swap, change: swap.changes[0].id))
        XCTAssertTrue(keys().contains("seated_cable_row"))

        let cal = JournalCalendar.calendar
        let tomorrow = cal.date(byAdding: .day, value: 1, to: fixture().today)!
        _ = try t.propose(["summary": "Move", "changes": [change(op: "move_session", key: nil, newDate: JournalCalendar.ymd.string(from: tomorrow), code: "time", evidence: [ev])]])
        XCTAssertEqual(cal.startOfDay(for: s.date), tomorrow)
        let move = try XCTUnwrap(actions.proposals(turn: t.turnID).last)
        XCTAssertTrue(actions.undo(move, change: move.changes[0].id))
        XCTAssertEqual(cal.startOfDay(for: s.date), fixture().today)
    }

    func testApplyModeDefaultsToAskFirst() {
        UserDefaults.standard.removeObject(forKey: CoachApplyMode.storageKey)
        XCTAssertEqual(CoachApplyMode.current, .askFirst)
    }

    // MARK: Migration

    /// A journal saved before step 4 (no proposals) opens with the new schema, keeps its
    /// records, and takes a proposal and a reasoned change.
    func testOldStoreOpensWithProposals() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("migrate4-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("default.store")
        let oldModels = JournalSchema.models.filter { ObjectIdentifier($0) != ObjectIdentifier(CoachProposal.self) }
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
                ctx.insert(CoachProposal(turnID: UUID(), summary: "x", changes: []))
        try ctx.save()
        XCTAssertEqual(try ctx.fetchCount(FetchDescriptor<CoachProposal>()), 1)
    }
}
