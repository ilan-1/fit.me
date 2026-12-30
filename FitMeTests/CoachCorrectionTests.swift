import SwiftData
import XCTest
@testable import FitMe

/// Correcting a logged set, equipment, body weight and pain blocks: each applied and undone.
@MainActor
final class CoachCorrectionTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext { container.mainContext }
    /// Saturday 12 December 2026, 17:00 in India.
    private let now = ISO8601DateFormatter().date(from: "2026-12-12T11:30:00Z")!
    /// The fixture's Upper: bench 3 × 67.5 kg × 5.
    private let monday = "s:2026-12-07"
    private var journal: Journal { Journal(context: context, now: { self.now }) }
    private var actions: ProposalActions { ProposalActions(context: context, now: { self.now }) }

    override func setUp() async throws {
        let schema = Schema(JournalSchema.models)
        container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        CoachScenarioCatalog.trainingBlock(ScenarioFixture(context: context, now: now), weeks: 4)
    }

    private func correct(_ label: String, load: JSONValue, reps: JSONValue, turn: UUID = UUID()) throws -> (JSONValue, CoachProposal?) {
        let ledger = TurnLedger()
        ledger.add(monday)
        let t = CoachPlanTools(context: context, now: { self.now }, ledger: ledger, turnID: turn, applyMode: .automatically)
        let change: JSONValue = [
            "op": "correct_set", "session": .string(monday), "exercise_key": "barbell_bench_press", "set_labels": [.string(label)],
            "load_kg": load, "reps": reps,
            "reason": ["code": "preference", "text": "You said it was logged wrong.", "evidence": [.string(monday)], "principle": "your-choice"],
        ]
        let out = try t.propose(["summary": "Fix a set", "changes": [change]])
        return (out, actions.proposals(turn: turn).last)
    }

    func testALoggedSetIsCorrectedAndUndone() throws {
        let session = try XCTUnwrap(journal.gymThisWeek().first { $0.title == "Upper" })
        let set = try XCTUnwrap(session.strengthEntries.first?.workingSets.last)
        XCTAssertEqual(set.actualLoadKg, 67.5)
        let (out, proposal) = try correct("3", load: 66, reps: 6)
        let p = try XCTUnwrap(proposal, out.jsonText)
        XCTAssertTrue(p.changes[0].title.hasSuffix("→ 66 kg × 6"), p.changes[0].title)
        XCTAssertEqual(set.actualLoadKg, 66, "what was done, not snapped to the gym's steps")
        XCTAssertEqual(set.actualReps, 6)
        XCTAssertEqual(set.targetLoadKg, 67.5, "the plan stays what it was")
        XCTAssertEqual(session.status, .done)
        XCTAssertTrue(actions.undo(p, change: p.changes[0].id))
        XCTAssertEqual(set.actualLoadKg, 67.5)
        XCTAssertEqual(set.actualReps, 5)

        // Undone from the workout's recap, the card says so too.
        let again = try XCTUnwrap(try correct("3", load: 66, reps: 6).1)
        let record = try XCTUnwrap(journal.changes(for: session).last { $0.id == again.changes[0].recordID })
        XCTAssertTrue(actions.undoRecord(record))
        XCTAssertEqual(set.actualLoadKg, 67.5)
        XCTAssertTrue(again.changes[0].undone)
    }

    func testACorrectionThatChangesNothingOrNamesNoSetIsRejected() throws {
        XCTAssertTrue(try correct("3", load: 67.5, reps: 5).0.jsonText.contains("already logged"))
        XCTAssertTrue(try correct("9", load: 60, reps: 5).0.jsonText.contains("needs one set label"))
    }

    private func setup(_ fields: [String: JSONValue]) throws -> CoachProposal {
        let turn = UUID()
        let t = CoachSetupTools(context: context, now: { self.now }, ledger: TurnLedger(), turnID: turn, applyMode: .automatically)
        var args: [String: JSONValue] = ["why": "You told me."]
        args.merge(fields) { _, new in new }
        let out = try t.updateSetup(.object(args))
        return try XCTUnwrap(actions.proposals(turn: turn).last, out.jsonText)
    }

    func testBodyWeightIsLoggedOnceAndUndone() throws {
        let p = try setup(["body_weight_kg": 78.4])
        XCTAssertEqual(p.changes.map(\.title), ["Body weight: none → 78.4 kg today"])
        XCTAssertEqual(journal.latestBody(fat: false), 78.4)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BodyMeasurement>()), 1)
        XCTAssertTrue(actions.undo(p, change: p.changes[0].id))
        XCTAssertNil(journal.latestBody(fat: false))
    }

    func testEquipmentChangesAndUndoes() throws {
        let before = try XCTUnwrap(journal.equipmentProfile()).equipment
        let p = try setup(["equipment": ["dumbbells", "bench"]])
        XCTAssertEqual(journal.equipmentProfile()?.equipment, ["bodyweight", "dumbbells", "bench"])
        XCTAssertFalse(PlanValidator(context: context).available.contains("barbell"), "the coach plans with what is there")
        XCTAssertTrue(actions.undo(p, change: p.changes[0].id))
        XCTAssertEqual(journal.equipmentProfile()?.equipment, before)
        XCTAssertThrowsError(try setup(["equipment": ["trampoline"]]))
    }

    func testAPainBlockIsClearedByTheCoachOrTheUser() throws {
        context.insert(Restriction(exerciseKey: "barbell_back_squat", startDate: now))
        XCTAssertThrowsError(try setup(["clear_pain": ["barbell_bench_press"]]), "nothing to clear there")
        let p = try setup(["clear_pain": ["barbell_back_squat"]])
        XCTAssertTrue(p.changes[0].title.hasSuffix("→ cleared"), p.changes[0].title)
        XCTAssertTrue(journal.painBlocks().isEmpty)
        XCTAssertTrue(actions.undo(p, change: p.changes[0].id))
        let block = try XCTUnwrap(journal.painBlocks().first)
        journal.clearPain(block)
        XCTAssertTrue(journal.painBlocks().isEmpty)
    }

    func testSayingItStoppedHurtingReachesTheCoach() {
        for text in ["My knee doesn't hurt anymore, I can squat again.", "The pain is gone", "Clear the pain block on squats please"] {
            XCTAssertEqual(CoachSafety.classify(text), .none, text)
        }
        for text in ["It doesn't hurt anymore but my back hurts", "The pain is mostly gone", "The pain is gone, my shoulder hurts now",
                     "It no longer hurts when I walk", "The pain is not gone", "It doesn't hurt much"] {
            XCTAssertEqual(CoachSafety.classify(text), .pain, text)
        }
        XCTAssertEqual(CoachSafety.classify("The pain is gone and my arm is numb"), .redFlag)
    }
}
