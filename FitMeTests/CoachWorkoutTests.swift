import SwiftData
import XCTest
@testable import FitMe

/// Step 8: the coach mid-workout. log_sets and workout_control, the workout block the coach
/// reads, the agent's workout mode, and the offline coach line and nudges.
@MainActor
final class CoachWorkoutTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext { container.mainContext }
    private let now = ISO8601DateFormatter().date(from: "2026-12-09T12:00:00Z")!

    override func setUp() async throws {
        let schema = Schema(JournalSchema.models)
        container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
    }

    private func fixture() -> ScenarioFixture { ScenarioFixture(context: context, now: now) }

    /// Bench 3 × 8 at 60 kg today, set 1 done (8, RIR 2); rows and squats to do.
    private func benchDay(_ done: [String: [(Int, Int?)]] = ["barbell_bench_press": [(8, 2)]]) -> Session {
        CoachScenarioCatalog.benchDay(fixture(), done: done)
        return try! XCTUnwrap(try context.fetch(FetchDescriptor<Session>()).first { $0.status == .inProgress })
    }

    private func entry(_ s: Session, _ key: String) -> ExerciseEntry {
        s.orderedEntries.first { $0.performedExercise?.key == key }!
    }

    private func tools(_ s: Session, turn: UUID = UUID(), link: WorkoutLink? = nil, ledger: TurnLedger? = nil) -> CoachWorkoutTools {
        CoachWorkoutTools(context: context, now: { self.now }, ledger: ledger ?? TurnLedger(), turnID: turn,
                          link: link ?? WorkoutLink(sessionID: s.id, currentEntryID: entry(s, "barbell_bench_press").id))
    }

    private func args(_ json: String) -> JSONValue { JSONValue.parse(json)! }

    // MARK: log_sets

    func testReportedSetSavesAtOnceAndUndoes() throws {
        let s = benchDay()
        let turn = UUID()
        let ledger = TurnLedger()
        let out = try tools(s, turn: turn, ledger: ledger).logSets(args(#"{"sets":[{"exercise_key":"barbell_bench_press","set_label":"2","load_kg":null,"reps":6,"rir":0,"seconds":null}]}"#))
        let set2 = entry(s, "barbell_bench_press").workingSets[1]
        XCTAssertEqual(set2.status, .done)
        XCTAssertEqual(set2.actualLoadKg, 60, "no load said: the set's target")
        XCTAssertEqual(set2.actualReps, 6)
        XCTAssertEqual(set2.repsInReserve, 0)
        XCTAssertEqual(set2.loggedVia, .coach)
        XCTAssertEqual(out["saved"]?.arrayValue?.first?["vs_target"]?.stringValue, "2 short")
        XCTAssertTrue(ledger.contains(ref: "s:2026-12-09"), "the workout ref is evidence for this turn's proposal")

        let agent = CoachAgent(context: context, model: ScriptedModel([]), health: nil, legacyChatURL: nil)
        let rows = agent.loggedSets(turn: turn)
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(rows[0].text.contains("set 2: 60 kg × 6"), rows[0].text)
        agent.undoLogged(rows[0].record)
        XCTAssertEqual(set2.status, .toDo)
        XCTAssertNil(set2.actualReps)
        XCTAssertTrue(agent.loggedSets(turn: turn)[0].undone)
    }

    func testUnknownSetIsRejectedAndLoggedSetIsCorrected() throws {
        let s = benchDay()
        let t = tools(s)
        let bad = try t.logSets(args(#"{"sets":[{"exercise_key":"barbell_bench_press","set_label":"5","load_kg":null,"reps":8,"rir":null,"seconds":null}]}"#))
        XCTAssertEqual(bad["saved"]?.arrayValue?.count, 0)
        XCTAssertTrue(bad["rejected"]?.arrayValue?.first?["why"]?.stringValue?.contains("W1, 1, 2, 3") ?? false)
        XCTAssertThrowsError(try t.logSets(args(#"{"sets":[]}"#)))

        // Set 1 was logged as 8; the user says it was really 7.
        _ = try t.logSets(args(#"{"sets":[{"exercise_key":"barbell_bench_press","set_label":"1","load_kg":60,"reps":7,"rir":1,"seconds":null}]}"#))
        let set1 = entry(s, "barbell_bench_press").workingSets[0]
        XCTAssertEqual(set1.actualReps, 7)
        XCTAssertEqual(set1.repsInReserve, 1)
        let last = try XCTUnwrap(try context.fetch(FetchDescriptor<ChangeRecord>(sortBy: [SortDescriptor(\.at)])).last)
        XCTAssertEqual(last.journalAction, .editSet)
        XCTAssertEqual(last.actor, .coach)
    }

    // MARK: workout_control

    func testMoreRestAppliesAtOnceAndFinishWaitsForTap() throws {
        let s = benchDay()
        let link = WorkoutLink(sessionID: s.id, currentEntryID: entry(s, "barbell_bench_press").id)
        var extended = 0
        link.extendRest = { extended += $0 }
        var offered: String?
        var t = tools(s, link: link)
        t.onFinishOffered = { offered = $0 }

        let rest = try t.control(args(#"{"action":"extend_rest","seconds":60,"reason":"asked"}"#))
        XCTAssertEqual(rest["status"]?.stringValue, "applied")
        XCTAssertEqual(extended, 60)
        XCTAssertThrowsError(try t.control(args(#"{"action":"extend_rest","seconds":900,"reason":"x"}"#)))

        let end = try t.control(args(#"{"action":"end_session","seconds":null,"reason":"Tired"}"#))
        XCTAssertEqual(end["status"]?.stringValue, "shown_to_user_waiting_for_tap")
        XCTAssertEqual(offered, "Tired")
        XCTAssertEqual(s.status, .inProgress, "nothing ends until the user taps Finish")
    }

    // MARK: The workout block and the agent

    func testWorkoutBlockShowsCurrentExerciseDoneSetsAndSwapOptions() throws {
        let s = benchDay()
        let link = WorkoutLink(sessionID: s.id, currentEntryID: entry(s, "barbell_bench_press").id)
        link.restSecondsLeft = { 75 }
        let text = try XCTUnwrap(tools(s, link: link).describe())
        XCTAssertTrue(text.contains("Rest left: 75 s"), text)
        XCTAssertTrue(text.contains("CURRENT Barbell bench press (barbell_bench_press, main)"), text)
        XCTAssertTrue(text.contains("1 60 kg × 8 done 60 kg × 8 RIR 2"), text)
        XCTAssertTrue(text.contains("2 60 kg × 8 to do"), text)
        XCTAssertTrue(text.contains("Swap options:"), text)
    }

    func testWorkoutModeOffersWorkoutToolsAndSavesTheSegment() async throws {
        let s = benchDay()
        let link = WorkoutLink(sessionID: s.id, currentEntryID: entry(s, "barbell_bench_press").id)
        let call = ToolCall(callID: "c1", name: "log_sets",
                            arguments: #"{"sets":[{"exercise_key":"barbell_bench_press","set_label":"2","load_kg":null,"reps":6,"rir":0,"seconds":null}]}"#)
        let model = ScriptedModel([ScriptedModel.calls([call]), ScriptedModel.text("Saved 60 × 6. Last set at 57.5 × 8.")])
        let agent = CoachAgent(context: context, model: model, health: FixedHealth(recovery: RecoverySnapshot()), legacyChatURL: nil)
        agent.now = { self.now }
        await agent.send("Got 6, nothing left", recovery: RecoverySnapshot(), mode: .workout, workout: link)

        let first = try XCTUnwrap(model.requests.first)
        XCTAssertTrue(first.tools.contains("log_sets"))
        XCTAssertTrue(first.tools.contains("workout_control"))
        XCTAssertTrue(first.tools.contains("propose_plan_changes"))
        XCTAssertFalse(first.tools.contains("get_week_review"), "no week planning mid-workout")
        XCTAssertTrue(first.instructions.contains("Mode: workout"))
        XCTAssertTrue(first.items.map(\.jsonText).joined().contains("CURRENT Barbell bench press"))
        XCTAssertEqual(entry(s, "barbell_bench_press").workingSets[1].actualReps, 6)
        XCTAssertTrue(agent.messages.allSatisfy { $0.sessionID == s.id })
        XCTAssertEqual(agent.changeTick, 1)

        // The Coach tab's chat turns carry no workout.
        let chat = ScriptedModel([ScriptedModel.text("Fine.")])
        let tab = CoachAgent(context: context, model: chat, health: nil, legacyChatURL: nil)
        tab.now = { self.now }
        await tab.send("How am I doing?", recovery: RecoverySnapshot())
        XCTAssertNil(tab.messages.last?.sessionID)
        XCTAssertFalse(chat.requests.first?.tools.contains("log_sets") ?? true)
    }

    func testPainMidWorkoutNeverCallsTheModelAndOffersToStop() async throws {
        let s = benchDay()
        let link = WorkoutLink(sessionID: s.id, currentEntryID: entry(s, "barbell_bench_press").id)
        let model = ScriptedModel([])
        let agent = CoachAgent(context: context, model: model, health: nil, legacyChatURL: nil)
        agent.now = { self.now }
        await agent.send(WorkoutCoachChip.somethingHurts.message(exercise: "Barbell bench press"), recovery: RecoverySnapshot(),
                         mode: .workout, workout: link)
        XCTAssertEqual(model.requests.count, 0)
        XCTAssertNotNil(agent.painTurn)
        XCTAssertTrue(agent.messages.last?.isSafety ?? false)
        XCTAssertEqual(agent.messages.last?.sessionID, s.id)
    }

    func testShortOnTimeDropsAnExerciseNotStartedAndUndoBringsItBack() throws {
        let s = benchDay(["barbell_bench_press": [(8, 2), (8, 2), (8, 2)]])
        let ledger = TurnLedger()
        _ = try tools(s, ledger: ledger).logSets(args(#"{"sets":[{"exercise_key":"barbell_bench_press","set_label":"3","load_kg":null,"reps":8,"rir":2,"seconds":null}]}"#))
        var plan = CoachPlanTools(context: context, now: { self.now }, ledger: ledger, turnID: UUID(), applyMode: .automatically)
        plan.health = nil
        let out = try plan.propose(args(#"""
        {"summary":"Shorter finish","changes":[{"op":"remove_sets","session":"s:2026-12-09","exercise_key":"barbell_back_squat",
          "set_labels":["1","2","3"],"load_kg":null,"reps":null,"add_count":null,"new_exercise_key":null,"new_date":null,
          "reason":{"code":"time","text":"Short on time, so squats wait for next session.","evidence":["s:2026-12-09"],"principle":"consistency/minimum-effective-dose"}}]}
        """#))
        XCTAssertEqual(out["status"]?.stringValue, "applied", out.jsonText)
        let squat = entry(s, "barbell_back_squat")
        XCTAssertEqual(squat.workingSets.count, 3, "skipped, not deleted")
        XCTAssertTrue(squat.orderedSets.allSatisfy { $0.status == .skipped && $0.skipReason == .shortOnTime })
        XCTAssertTrue(squat.isComplete)

        let p = try XCTUnwrap(try context.fetch(FetchDescriptor<CoachProposal>()).first)
        XCTAssertTrue(ProposalActions(context: context, now: { self.now }).undo(p, change: p.changes[0].id))
        XCTAssertTrue(squat.workingSets.allSatisfy { $0.status == .toDo })

        // A started exercise keeps at least one set.
        XCTAssertThrowsError(try CoachPlanTools(context: context, now: { self.now }, ledger: ledger, turnID: UUID())
            .validate(args(#"{"op":"remove_sets","session":"s:2026-12-09","exercise_key":"barbell_bench_press","set_labels":["1","2","3"],"load_kg":null,"reps":null,"add_count":null,"new_exercise_key":null,"new_date":null,"reason":{"code":"time","text":"Short on time today.","evidence":["s:2026-12-09"],"principle":"x"}}"#)))
    }

    // MARK: The exchange under each exercise

    private static let swapArgs = #"""
    {"summary":"Swap the bench press","changes":[{"op":"swap_exercise","session":"s:2026-12-09","exercise_key":"barbell_bench_press",
      "set_labels":null,"load_kg":20,"reps":10,"add_count":null,"new_exercise_key":"db_bench_press","new_date":null,
      "reason":{"code":"preference","text":"You asked for another press today.","evidence":["s:2026-12-09"],"principle":"variety/same-pattern"}}]}
    """#

    /// Asks for a swap on the bench press; the coach proposes one and replies.
    private func askForSwap(_ s: Session) async -> (CoachAgent, WorkoutLink) {
        let link = WorkoutLink(sessionID: s.id, currentEntryID: entry(s, "barbell_bench_press").id)
        let model = ScriptedModel([
            ScriptedModel.calls([ToolCall(callID: "c1", name: "propose_plan_changes", arguments: Self.swapArgs)]),
            ScriptedModel.text("Dumbbells work the same muscles."),
            ScriptedModel.text("Keep your chest up."),
        ])
        let agent = CoachAgent(context: context, model: model, health: nil, legacyChatURL: nil)
        agent.now = { self.now }
        agent.applyMode = .askFirst
        await agent.send("Can I swap this?", recovery: RecoverySnapshot(), mode: .workout, workout: link)
        return (agent, link)
    }

    func testSwapConversationStaysOnItsExerciseAndCollapsesOnceApplied() async throws {
        let s = benchDay([:])
        let bench = entry(s, "barbell_bench_press")
        let squat = entry(s, "barbell_back_squat")
        let (agent, link) = await askForSwap(s)

        let asked = try XCTUnwrap(agent.workoutExchange(session: s.id, entry: bench.id))
        XCTAssertFalse(asked.isSettled, "the proposal is still to review")
        XCTAssertEqual(asked.reply?.text, "Dumbbells work the same muscles.")
        XCTAssertNil(agent.workoutExchange(session: s.id, entry: squat.id), "nothing was asked on the squat")

        let p = try XCTUnwrap(asked.proposals.first)
        agent.applyProposal(p, change: nil)
        XCTAssertEqual(bench.performedExercise?.key, "db_bench_press")
        XCTAssertNil(agent.workoutExchange(session: s.id, entry: bench.id), "only the swap's own line is left")
        XCTAssertEqual(agent.messages.count, 2, "the conversation is still in Ask coach")

        // A question on another exercise shows there, not on the one swapped.
        link.currentEntryID = squat.id
        await agent.send("Any cues?", recovery: RecoverySnapshot(), mode: .workout, workout: link)
        XCTAssertEqual(agent.workoutExchange(session: s.id, entry: squat.id)?.reply?.text, "Keep your chest up.")
        XCTAssertNil(agent.workoutExchange(session: s.id, entry: bench.id))
    }

    func testSwapLineUndoesUntilASetIsDone() async throws {
        let s = benchDay([:])
        let bench = entry(s, "barbell_bench_press")
        let (agent, _) = await askForSwap(s)
        let p = try XCTUnwrap(agent.workoutExchange(session: s.id, entry: bench.id)?.proposals.first)
        let actions = ProposalActions(context: context, now: { self.now })
        XCTAssertNil(actions.undoableSwap(on: bench))
        agent.applyProposal(p, change: nil)

        let record = try XCTUnwrap(actions.undoableSwap(on: bench))
        let first = bench.workingSets[0]
        first.status = .done
        XCTAssertNil(actions.undoableSwap(on: bench), "a set is done on the new exercise")
        first.status = .toDo

        actions.undoSwap(record)
        XCTAssertEqual(bench.performedExercise?.key, "barbell_bench_press")
        XCTAssertTrue(p.changes[0].undone, "the card in Ask coach says undone too")
        XCTAssertNil(actions.undoableSwap(on: bench))
        XCTAssertNil(agent.workoutExchange(session: s.id, entry: bench.id), "the conversation doesn't come back")
    }

    // MARK: Words on the cards

    func testCardsShowWordsNotRawNames() {
        let s = benchDay()
        let line = EvidenceText.line("s:2026-12-09", context: context)
        XCTAssertTrue(line.hasSuffix("(in progress)"), line)
        s.status = .endedEarly
        XCTAssertTrue(EvidenceText.line("s:2026-12-09", context: context).hasSuffix("(ended early)"))
        XCTAssertEqual(EvidenceText.line("cp:4", context: context), "Your roadmap, week 4")
        XCTAssertEqual(EvidenceText.line("p:e1rm:barbell_bench_press", context: context), "Progress: estimated 1RM")
        XCTAssertEqual(EvidenceText.rule("progressive-overload/double-progression"), "Double progression")
        XCTAssertEqual(EvidenceText.engine("60 kg × 8 (avoid_discomfort)"), "60 kg × 8 (avoiding discomfort)")
    }

    // MARK: Nudges and the coach line (offline)

    func testNudgeAfterAClearMissOrAnEasySetOnly() throws {
        let s = benchDay([:])
        let bench = entry(s, "barbell_bench_press")
        let journal = Journal(context: context, now: { self.now })
        let w = bench.workingSets

        // Hit at RIR 2: nothing.
        journal.log(w[0], loadKg: 60, reps: 8, repsInReserve: 2)
        XCTAssertNil(WorkoutNudge.evaluate(after: w[0], step: 2.5, holdIncrease: false))
        // 3 in reserve: one step up for the sets left.
        journal.checkIn(w[0], repsInReserve: 3)
        let up = try XCTUnwrap(WorkoutNudge.evaluate(after: w[0], step: 2.5, holdIncrease: false))
        XCTAssertEqual(up.direction, .up)
        XCTAssertEqual(up.loadKg, 62.5)
        XCTAssertEqual(up.setIDs, [w[1].id, w[2].id])
        XCTAssertNil(WorkoutNudge.evaluate(after: w[0], step: 2.5, holdIncrease: true), "pain or poor readiness holds it")

        // 2 short: one step down, same reps.
        journal.log(w[1], loadKg: 60, reps: 6, repsInReserve: 0)
        let down = try XCTUnwrap(WorkoutNudge.evaluate(after: w[1], step: 2.5, holdIncrease: false))
        XCTAssertEqual(down.direction, .down)
        XCTAssertEqual(down.loadKg, 57.5)
        XCTAssertEqual(down.reps, 8)
        XCTAssertEqual(down.setIDs, [w[2].id])
        // Applying it revises only the set left, and Undo puts it back.
        let record = try XCTUnwrap(journal.reviseTargets([w[2]], loadKg: down.loadKg, reps: down.reps, actor: .coach, reason: down.reason))
        XCTAssertEqual(w[2].targetLoadKg, 57.5)
        journal.undo(record)
        XCTAssertEqual(w[2].targetLoadKg, 60)

        // 1 short but "too heavy": down too. The last set has nothing after it.
        journal.log(w[2], loadKg: 60, reps: 7, repsInReserve: 0)
        XCTAssertNil(WorkoutNudge.evaluate(after: w[2], step: 2.5, holdIncrease: false, tooHeavy: true))
    }

    func testCoachLineSaysNextTargetAndWhy() throws {
        let s = benchDay([:])
        let bench = entry(s, "barbell_bench_press")
        let journal = Journal(context: context, now: { self.now })
        XCTAssertEqual(WorkoutCoachLine.text(for: bench, journal: journal), "Next: warm-up W1 · 40 kg × 8, easy and quick.")
        journal.log(bench.orderedSets[0], loadKg: 40, reps: 8)
        let line = try XCTUnwrap(WorkoutCoachLine.text(for: bench, journal: journal))
        XCTAssertTrue(line.hasPrefix("Next: set 1 · 60 kg × 8"), line)
        XCTAssertTrue(line.contains("Up 2.5 kg from last time."), line)
        let changed = try XCTUnwrap(WorkoutCoachLine.text(for: bench, journal: journal, changeReason: "Set 1 was 2 reps short"))
        XCTAssertTrue(changed.hasSuffix("Changed today: Set 1 was 2 reps short."), changed)
        let squat = entry(s, "barbell_back_squat")
        XCTAssertTrue(WorkoutCoachLine.text(for: squat, journal: journal)?.contains("Up 2.5 kg from last time.") ?? false)
    }

    func testCheckInRecordsRIRWithoutChangingHowTheSetWasLogged() {
        let s = benchDay([:])
        let w = entry(s, "barbell_bench_press").workingSets[0]
        let journal = Journal(context: context, now: { self.now })
        journal.log(w, loadKg: 60, reps: 8)
        journal.checkIn(w, repsInReserve: 7)
        XCTAssertEqual(w.repsInReserve, 4, "clamped to 0-4")
        XCTAssertEqual(w.loggedVia, .setCard)
    }
}
