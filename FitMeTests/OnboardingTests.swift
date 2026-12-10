import SwiftData
import XCTest
@testable import FitMe

/// Returns queued replies in order and records every input.
private final class QueueModel: CoachModel {
    var replies: [String]
    var inputs: [String] = []
    init(_ replies: [String]) { self.replies = replies }
    func complete(instructions: String, input: String, schema: [String: Any]) async throws -> String {
        inputs.append(input)
        guard !replies.isEmpty else { throw ChatGPTError.network }
        return replies.removeFirst()
    }
}

@MainActor
final class OnboardingTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext!

    override func setUp() async throws {
        let schema = Schema(JournalSchema.models)
        container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        context = container.mainContext
        ExerciseCatalog.ensure(in: context)
    }

    // MARK: Fixtures

    private static func json(_ object: Any) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
    }

    private static let completeFacts: [String: Any] = [
        "goal_in_words": "Stronger shoulders", "experience": "6_to_24_months", "weekly_routine": "Desk job, nothing fixed",
        "gym_days_per_week": 2, "session_length_min": 45, "equipment": ["dumbbells", "bench", "cable"],
        "health_answered": true, "dumbbell_step_kg": 2,
    ]

    private static func turn(_ message: String, facts: [String: Any]) -> String {
        json(["message": message, "example_replies": ["All good"], "facts": facts])
    }

    private func planJSON(days: [String], sessions count: Int? = nil, firstKey: String = "db_shoulder_press") -> String {
        let n = count ?? 2
        let sessions: [[String: Any]] = (0..<n).map { i in
            [
                "date": days[i * 2], "title": i == 0 ? "Full body A" : "Full body B", "summary": "Finds your press weight.",
                "duration_min": 45,
                "pre_workout": [
                    Self.activity("arm_circle", seconds: 30),
                    Self.activity("leg_swing_front", reps: 10),
                    Self.activity("inchworm", reps: 5),
                ],
                "cardio": [Self.activity("jump_rope", rounds: 4, seconds: 60, rest: 60, note: "Moderate, 7 out of 10")],
                "post_workout": [
                    Self.activity("standing_quad_stretch", seconds: 30),
                    Self.activity("doorway_chest_stretch", seconds: 30),
                ],
                "exercises": [
                    ["key": firstKey, "rest_seconds": 90, "warm_up": [["load_kg": 8, "reps": 10]],
                     "working": [["load_kg": 15, "reps": 10], ["load_kg": 15, "reps": 10], ["load_kg": 15, "reps": 10]]],
                    ["key": "goblet_squat", "rest_seconds": 90, "warm_up": [],
                     "working": [["load_kg": 16, "reps": 10], ["load_kg": 16, "reps": 10]]],
                    ["key": "incline_push_up", "rest_seconds": 60, "warm_up": [],
                     "working": [["load_kg": 5, "reps": 12], ["load_kg": 0, "reps": 12]]],
                ],
            ]
        }
        return Self.json([
            "message": "Here's your first week.",
            "about_you": "You trained on and off for a year. Desk job. Full gym with dumbbells and cables.",
            "experience_level": "6 months to 2 years",
            "goal": ["statement": "Dumbbell shoulder press 20 kg × 10", "kind": "lift", "exercise_key": "db_shoulder_press",
                     "target_load_kg": 20, "target_reps": 10, "body_metric": NSNull(), "target_change": NSNull(),
                     "weeks_in_a_row": NSNull(), "review_weeks": 8, "reason": "You pressed 16 kg × 10.",
                     "user_words": "Stronger shoulders", "secondary": NSNull()],
            "schedule": ["gym_days_per_week": 2, "preferred_days": [1, 4], "session_length_min": 45,
                         "sports": [["name": "Football", "main": true, "days": [6]]]],
            "equipment": ["name": "Gym", "items": ["dumbbells", "bench", "cable"],
                          "steps": [["equipment": "dumbbells", "step_kg": 2]]],
            "restrictions": [["exercise_key": "db_split_squat", "reason": "pain"]],
            "week_summary": "Two gym days, football on Saturday.",
            "week_focus": "Week 1 finds your press weight.",
            "week2_outline": "Add 2 kg when you hit 10 reps.",
            "sessions": sessions,
        ])
    }

    private static func activity(_ key: String, rounds: Int = 1, reps: Int? = nil, seconds: Int? = nil,
                                 rest: Int = 0, note: String = "") -> [String: Any] {
        ["key": key, "rounds": rounds, "reps": reps.map { $0 as Any } ?? NSNull(),
         "seconds": seconds.map { $0 as Any } ?? NSNull(), "rest_seconds": rest, "note": note]
    }

    private func catalog() -> [String: CatalogItem] {
        ExerciseCatalog.make().mapValues(CatalogItem.init)
    }

    // MARK: Facts

    func testTopicsAreAnsweredFromFacts() {
        var f = OnboardingFacts()
        XCTAssertEqual(f.openTopics, OnboardingTopic.allCases)
        f.goalInWords = "Get stronger"
        f.experience = "unknown"
        f.weeklyRoutine = "Desk job"
        f.gymDaysPerWeek = 3
        XCTAssertEqual(f.openTopics, [.gymTime, .gym, .health], "gym time needs days and length")
        f.sessionLengthMin = 45
        f.equipment = ["dumbbells"]
        f.healthAnswered = true
        XCTAssertTrue(f.isComplete)
    }

    func testMergeKeepsKnownTextAndReplacesLists() {
        var old = OnboardingFacts()
        old.goalInWords = "Get stronger"
        old.equipment = ["dumbbells", "cable"]
        var new = OnboardingFacts()
        new.goalInWords = "  "
        new.equipment = ["dumbbells", "spaceship"]
        new.gymDaysPerWeek = 9
        let m = old.merged(with: new)
        XCTAssertEqual(m.goalInWords, "Get stronger", "a blank value never erases what the user said")
        XCTAssertEqual(m.equipment, ["dumbbells"], "lists are replaced, unknown equipment dropped")
        XCTAssertEqual(m.gymDaysPerWeek, 6)
    }

    // MARK: Validation

    func testValidatorAcceptsAPlanAndSnapsLoads() throws {
        let days = (0..<7).map { "2026-12-\(10 + $0)" }
        let proposal = try PlanProposal.parse(planJSON(days: days))
        let result = PlanValidator(catalog: catalog(), allowedDates: days).validate(proposal)
        XCTAssertTrue(result.isValid, result.errors.joined(separator: "\n"))
        let press = result.proposal.sessions[0].exercises[0]
        XCTAssertEqual(press.working.first?.loadKg, 16, "15 kg snaps to the 2 kg dumbbell step")
        XCTAssertEqual(result.proposal.sessions[0].exercises[2].working.first?.loadKg, 0, "bodyweight is 0 kg")
        XCTAssertTrue(result.proposal.equipment.items.contains("bodyweight"))
    }

    func testValidatorRejectsCountEquipmentAndRestrictions() throws {
        let days = (0..<7).map { "2026-12-\(10 + $0)" }
        var proposal = try PlanProposal.parse(planJSON(days: days, sessions: 1, firstKey: "barbell_back_squat"))
        proposal.sessions[0].exercises.append(.init(key: "db_split_squat", restSeconds: 60, warmUp: [],
                                                    working: [.init(loadKg: 10, reps: 8)]))
        proposal.sessions[0].date = "2027-01-30"
        let errors = PlanValidator(catalog: catalog(), allowedDates: days).validate(proposal).errors.joined(separator: "\n")
        XCTAssertTrue(errors.contains("gym_days_per_week is 2"), errors)
        XCTAssertTrue(errors.contains("barbell_back_squat needs"), errors)
        XCTAssertTrue(errors.contains("db_split_squat is restricted"), errors)
        XCTAssertTrue(errors.contains("date must be one of"), errors)
    }

    func testValidatorChecksGoalFormat() throws {
        let days = (0..<7).map { "2026-12-\(10 + $0)" }
        var proposal = try PlanProposal.parse(planJSON(days: days))
        proposal.goal.kind = "consistency"
        proposal.goal.weeksInARow = nil
        let result = PlanValidator(catalog: catalog(), allowedDates: days).validate(proposal)
        XCTAssertTrue(result.errors.contains { $0.contains("weeks_in_a_row") })
        proposal.goal.weeksInARow = 8
        let ok = PlanValidator(catalog: catalog(), allowedDates: days).validate(proposal)
        XCTAssertTrue(ok.isValid, ok.errors.joined(separator: "\n"))
        XCTAssertNil(ok.proposal.goal.exerciseKey, "only the one target of its kind is kept")
    }

    func testValidatorChecksWarmUpsCardioAndStretches() throws {
        let days = (0..<7).map { "2026-12-\(10 + $0)" }
        var proposal = try PlanProposal.parse(planJSON(days: days))
        var s = proposal.sessions[0]
        s.exercises[0].warmUp = []                                     // first loaded lift, no warm-up
        s.exercises[1].warmUp = [.init(loadKg: 30, reps: 5)]           // heavier than working
        s.exercises.append(.init(key: "pigeon_stretch", restSeconds: 0, warmUp: [], working: [.init(loadKg: 0, reps: 1)]))
        s.preWorkout = [s.preWorkout[0]]                               // too few
        s.cardio = [.init(key: "jump_rope", rounds: 1, reps: 100, restSeconds: 0, note: ""),
                    .init(key: "goblet_squat", rounds: 1, seconds: 60, restSeconds: 0, note: "")]
        s.postWorkout.append(.init(key: "treadmill_run", rounds: 1, seconds: 600, restSeconds: 0, note: ""))
        proposal.sessions[0] = s
        let errors = PlanValidator(catalog: catalog(), allowedDates: days).validate(proposal).errors.joined(separator: "\n")
        XCTAssertTrue(errors.contains("db_shoulder_press is the first loaded lift and needs"), errors)
        XCTAssertTrue(errors.contains("goblet_squat has a warm-up set heavier"), errors)
        XCTAssertTrue(errors.contains("pigeon_stretch is stretch, not strength"), errors)
        XCTAssertTrue(errors.contains("pre_workout needs 2 to 6"), errors)
        XCTAssertTrue(errors.contains("jump_rope is cardio; give seconds"), errors)
        XCTAssertTrue(errors.contains("goblet_squat is strength and can't go in cardio"), errors)
        XCTAssertTrue(errors.contains("treadmill_run is cardio and can't go in post_workout"), errors)
        XCTAssertTrue(errors.contains("treadmill_run needs machines"), errors)
    }

    func testCardioOnlySessionIsAllowedAndCounted() throws {
        let days = (0..<7).map { "2026-12-\(10 + $0)" }
        var proposal = try PlanProposal.parse(planJSON(days: days))
        proposal.sessions[1].exercises = []
        proposal.sessions[1].cardio = [.init(key: "brisk_walk", rounds: 1, seconds: 30 * 60, restSeconds: 0, note: "Easy")]
        let result = PlanValidator(catalog: catalog(), allowedDates: days).validate(proposal)
        XCTAssertTrue(result.isValid, result.errors.joined(separator: "\n"))
        XCTAssertEqual(PlanValidator.cardioMinutes(result.proposal.sessions[1]), 30)
    }

    func testProposalSavedBeforeSessionBlocksStillDecodes() throws {
        let old = #"{"date":"2026-12-10","title":"A","summary":"","duration_min":45,"exercises":[]}"#
        let s = try JSONDecoder().decode(PlanProposal.SessionPart.self, from: Data(old.utf8))
        XCTAssertTrue(s.preWorkout.isEmpty && s.cardio.isEmpty && s.postWorkout.isEmpty)
    }

    func testPlanSchemaAsksForEveryBlock() throws {
        let session = try XCTUnwrap(((OnboardingPrompt.planSchema["properties"] as? [String: Any])?["sessions"] as? [String: Any])?["items"] as? [String: Any])
        let required = try XCTUnwrap(session["required"] as? [String])
        for key in ["pre_workout", "exercises", "cardio", "post_workout"] { XCTAssertTrue(required.contains(key), key) }
    }

    // MARK: Conversation

    func testConversationSavesFactsAddsFixedSafetyLinesAndResumes() async throws {
        var facts = Self.completeFacts
        facts["medical_flag"] = true
        facts["medical_note"] = "Doctor said take it easy with my blood pressure"
        let model = QueueModel([Self.turn("What do you want from training?", facts: ["goal_in_words": NSNull()]),
                                Self.turn("So: here is the picture. Tap Build my first week.", facts: facts)])
        let flow = OnboardingFlow(context: context, model: model)
        XCTAssertEqual(flow.messages.first?.text, OnboardingFlow.greeting)
        await flow.answerHealth(connected: false, summary: .notConnected)
        XCTAssertEqual(flow.stage, .chat)
        XCTAssertEqual(flow.messages.last?.text, "What do you want from training?")
        XCTAssertFalse(flow.canBuildPlan)

        await flow.send("Stronger shoulders. Doctor said take it easy with my blood pressure.")
        XCTAssertTrue(flow.canBuildPlan)
        XCTAssertEqual(flow.messages.last?.role, .app)
        XCTAssertEqual(flow.messages.last?.text, OnboardingFlow.medicalLine)
        XCTAssertEqual(flow.examples, ["All good"])

        let request = try XCTUnwrap(model.inputs.last)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any])
        XCTAssertNotNil(body["facts_so_far"])
        XCTAssertEqual((body["transcript"] as? [[String: Any]])?.last?["text"] as? String,
                       "Stronger shoulders. Doctor said take it easy with my blood pressure.")

        // Quit and come back: the same conversation is there.
        let resumed = OnboardingFlow(context: context, model: QueueModel([]))
        XCTAssertEqual(resumed.messages, flow.messages)
        XCTAssertEqual(resumed.facts, flow.facts)
        XCTAssertEqual(resumed.stage, .chat)
    }

    func testFailedTurnCanBeRetried() async {
        let model = QueueModel([])
        let flow = OnboardingFlow(context: context, model: model)
        await flow.answerHealth(connected: false, summary: .notConnected)
        XCTAssertNotNil(flow.error)
        model.replies = [Self.turn("Tell me about your goal.", facts: [:])]
        await flow.retry()
        XCTAssertNil(flow.error)
        XCTAssertEqual(flow.messages.last?.text, "Tell me about your goal.")
    }

    // MARK: Plan and journal

    func testPlanIsSentBackOnceWithErrorsThenAcceptedIntoTheJournal() async throws {
        SampleData.seedIfNeeded(context)
        XCTAssertTrue(try context.fetch(FetchDescriptor<Profile>()).first?.isSample ?? false)

        let probe = OnboardingFlow(context: context, model: QueueModel([]))
        let days = probe.planDays().map(\.date)
        let model = QueueModel([
            Self.turn("Ready. Tap Build my first week.", facts: Self.completeFacts),
            planJSON(days: days, sessions: 1),
            planJSON(days: days),
        ])
        let flow = OnboardingFlow(context: context, model: model)
        await flow.answerHealth(connected: false, summary: .notConnected)
        XCTAssertTrue(flow.canBuildPlan)
        await flow.buildPlan()
        XCTAssertEqual(flow.stage, .proposal, flow.error ?? "")
        let retry = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(model.inputs[2].utf8)) as? [String: Any])
        XCTAssertNotNil(retry["validation_errors"], "the second plan request carries the first one's errors")

        flow.accept(aboutYou: "  Edited by me.  ")
        XCTAssertEqual(flow.stage, .done)

        let profiles = try context.fetch(FetchDescriptor<Profile>())
        XCTAssertEqual(profiles.count, 1)
        XCTAssertEqual(profiles.first?.aboutYou, "Edited by me.")
        XCTAssertFalse(profiles.first?.isSample ?? true)

        let goal = try XCTUnwrap(Journal(context: context).activeGoal())
        XCTAssertEqual(goal.kind, .lift)
        XCTAssertEqual(goal.exerciseKey, "db_shoulder_press")
        XCTAssertEqual(goal.userWords, "Stronger shoulders")

        let sessions = try context.fetch(FetchDescriptor<Session>(sortBy: [SortDescriptor(\.date)]))
        XCTAssertEqual(sessions.count, 2, "sample history is gone; only the new week is left")
        XCTAssertTrue(sessions.allSatisfy { $0.status == .planned && $0.kind == .gym })
        XCTAssertEqual(sessions.first?.strengthEntries.first?.orderedSets.first?.setType, .warmUp)
        let first = try XCTUnwrap(sessions.first)
        XCTAssertEqual(first.blocks, [.preWorkout, .main, .cardio, .postWorkout])
        XCTAssertEqual(first.orderedEntries.first?.exerciseName, "Arm circles", "the session opens with pre-workout mobility")
        XCTAssertEqual(first.entries(in: .cardio).first?.workingSets.count, 4, "one set per interval")
        XCTAssertEqual(first.entries(in: .cardio).first?.workingSets.first?.targetSeconds, 60)
        XCTAssertEqual(first.entries(in: .cardio).first?.note, "Moderate, 7 out of 10")
        XCTAssertEqual(first.entries(in: .postWorkout).count, 2)
        XCTAssertEqual(first.workingSetCount, 7, "only strength working sets count")
        XCTAssertNotNil(sessions.first?.week)

        XCTAssertEqual(try context.fetch(FetchDescriptor<Schedule>()).first?.otherSports.first?.isMain, true)
        XCTAssertEqual(try context.fetch(FetchDescriptor<Restriction>()).map(\.exerciseKey), ["db_split_squat"])

        let changes = try context.fetch(FetchDescriptor<ChangeRecord>())
        XCTAssertEqual(changes.count, 1)
        XCTAssertEqual(changes.first?.journalAction, .createPlan)
        XCTAssertEqual(changes.first?.actor, .plan)
        XCTAssertEqual(changes.first?.reason, "onboarding")

        let records = try context.fetch(FetchDescriptor<OnboardingRecord>())
        XCTAssertNotNil(records.first?.completedAt)
    }

    func testPlanThatFailsTwiceShowsAnErrorAndRetries() async throws {
        let probe = OnboardingFlow(context: context, model: QueueModel([]))
        let days = probe.planDays().map(\.date)
        let model = QueueModel([
            Self.turn("Ready.", facts: Self.completeFacts),
            planJSON(days: days, sessions: 1),
            planJSON(days: days, sessions: 1),
        ])
        let flow = OnboardingFlow(context: context, model: model)
        await flow.answerHealth(connected: false, summary: .notConnected)
        await flow.buildPlan()
        XCTAssertEqual(flow.stage, .chat)
        XCTAssertNotNil(flow.error)
        model.replies = [planJSON(days: days)]
        await flow.retry()
        XCTAssertEqual(flow.stage, .proposal)
    }

    func testAboutYouEditWritesAChangeRecord() throws {
        context.insert(Profile(aboutYou: "Old text", experienceLevel: "New"))
        Journal(context: context).updateAboutYou("I can train mornings now.")
        XCTAssertEqual(try context.fetch(FetchDescriptor<Profile>()).first?.aboutYou, "I can train mornings now.")
        XCTAssertEqual(try context.fetch(FetchDescriptor<ChangeRecord>()).first?.journalAction, .editProfile)
    }

    func testCatalogIsSeededOnceAndKeepsExistingRows() throws {
        let before = try context.fetchCount(FetchDescriptor<Exercise>())
        ExerciseCatalog.ensure(in: context)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Exercise>()), before)
        XCTAssertGreaterThan(before, 40)
    }
}
