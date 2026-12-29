import SwiftData
import XCTest
@testable import FitMe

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

    // MARK: Short onboarding

    private func answers(days: Int = 4, goal: MainGoal = .buildMuscle) -> OnboardingAnswers {
        var a = OnboardingAnswers()
        a.name = "  Ilan "
        a.gender = .male
        a.heightFeet = 5
        a.heightInches = 9
        a.weightKg = 72.5
        a.experience = .sixTo24Months
        a.daysPerWeek = days
        a.goal = goal
        return a
    }

    func testHeightIsStoredInCentimetres() {
        let a = answers()
        XCTAssertEqual(a.heightCm, 175.3, accuracy: 0.01)
        let back = OnboardingAnswers.feetAndInches(cm: a.heightCm)
        XCTAssertEqual(back.feet, 5)
        XCTAssertEqual(back.inches, 9)
    }

    func testEveryQuestionNeedsAnAnswerExceptTheNumbers() {
        var a = OnboardingAnswers()
        XCTAssertFalse(OnboardingQuestion.name.isAnswered(a))
        XCTAssertFalse(OnboardingQuestion.gender.isAnswered(a))
        XCTAssertTrue(OnboardingQuestion.height.isAnswered(a))
        XCTAssertTrue(OnboardingQuestion.days.isAnswered(a))
        a.name = "   "
        XCTAssertFalse(OnboardingQuestion.name.isAnswered(a), "spaces are not a name")
        XCTAssertEqual(OnboardingQuestion.allCases.count, 6, "no sports or goal question: the goal is set with the coach or by hand")
    }

    func testAnswersWriteProfileScheduleGoalAndEquipment() throws {
        Journal(context: context).applyOnboarding(answers())

        let profile = try XCTUnwrap(context.fetch(FetchDescriptor<Profile>()).first)
        XCTAssertEqual(profile.name, "Ilan")
        XCTAssertEqual(profile.gender, "male")
        XCTAssertEqual(profile.heightCm ?? 0, 175.3, accuracy: 0.01)
        XCTAssertEqual(Journal(context: context).latestBody(fat: false), 72.5)
        XCTAssertEqual(profile.experienceLevel, "6 months to 2 years")
        XCTAssertTrue(profile.aboutYou.contains("5 ft 9 in (175 cm), 72.5 kg"), profile.aboutYou)
        XCTAssertTrue(profile.aboutYou.contains("Main goal: build muscle."), profile.aboutYou)

        let schedule = try XCTUnwrap(Journal(context: context).schedule())
        XCTAssertEqual(schedule.gymDaysPerWeek, 4)
        XCTAssertEqual(schedule.preferredDays, [1, 2, 4, 5])
        XCTAssertEqual(schedule.sessionLengthMin, 60)

        let goal = try XCTUnwrap(Journal(context: context).activeGoal())
        XCTAssertEqual(goal.kind, .consistency)
        XCTAssertEqual(goal.targetWeeks, 12)
        XCTAssertEqual(goal.userWords, "Build muscle")

        let equipment = try XCTUnwrap(context.fetch(FetchDescriptor<EquipmentProfile>()).first)
        XCTAssertEqual(Set(equipment.equipment), ExerciseCatalogVocabulary.equipment, "a full gym until the user says otherwise")
        XCTAssertEqual(equipment.step(for: ["dumbbells"]), 2)

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Session>()), 0, "the first week is planned with the coach or by hand")
        XCTAssertEqual(try context.fetch(FetchDescriptor<ChangeRecord>()).first?.journalAction, .editProfile)
    }

    func testAnswersWithoutAGoalLeaveTheGoalToTheCoach() throws {
        var a = answers()
        a.goal = nil
        Journal(context: context).applyOnboarding(a)
        XCTAssertNil(Journal(context: context).activeGoal())
        XCTAssertNotNil(Journal(context: context).schedule())
    }

    func testChangingAnswersKeepsHistoryAndEditedAboutYou() throws {
        let journal = Journal(context: context)
        let first = answers()
        journal.applyOnboarding(first)
        let session = Session(date: .now, kind: .gym, title: "Upper", summary: "", plannedDurationMin: 45)
        context.insert(session)

        var second = first
        second.daysPerWeek = 3
        second.goal = .getStronger
        journal.applyOnboarding(second)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Session>()), 1, "history stays")
        XCTAssertEqual(journal.schedule()?.preferredDays, [1, 3, 5])
        XCTAssertEqual(journal.activeGoal()?.userWords, "Get stronger", "the onboarding goal is replaced")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Goal>()), 2)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<EquipmentProfile>()), 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<Profile>()).first?.aboutYou, second.aboutYou)

        // A goal from the coach's roadmap and an About you the user wrote are kept.
        journal.updateAboutYou("I train before work.")
        journal.activeGoal()?.reason = "From your roadmap."
        var third = second
        third.goal = .loseFat
        journal.applyOnboarding(third)
        XCTAssertEqual(try context.fetch(FetchDescriptor<Profile>()).first?.aboutYou, "I train before work.")
        XCTAssertEqual(journal.activeGoal()?.userWords, "Get stronger")
    }

    func testFinishingRemovesTheSampleUser() throws {
        SampleData.seedIfNeeded(context)
        XCTAssertGreaterThan(try context.fetchCount(FetchDescriptor<Session>()), 0)
        Journal(context: context).applyOnboarding(answers())
        let profiles = try context.fetch(FetchDescriptor<Profile>())
        XCTAssertEqual(profiles.count, 1)
        XCTAssertFalse(profiles[0].isSample)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Session>(predicate: #Predicate { $0.sourceRaw != "appleHealth" })), 0)
    }

    func testLoggedWeightIsTheLatestAndOutOfRangeIsIgnored() throws {
        let journal = Journal(context: context)
        journal.applyOnboarding(answers())
        XCTAssertNotNil(journal.logBody(weightKg: 71.4, bodyFatPercent: 18))
        XCTAssertEqual(journal.latestBody(fat: false), 71.4)
        XCTAssertNil(journal.logBody(weightKg: 900, bodyFatPercent: nil), "nothing sensible to save")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BodyMeasurement>()), 2, "the onboarding weight and this one")
    }

    func testTidyMovesTheProfileWeightAndDropsOldAnswers() throws {
        let profile = Profile(aboutYou: "x", experienceLevel: "")
        profile.bodyMassKg = 80
        context.insert(profile)
        let done = OnboardingRecord()
        done.answers = answers()
        done.completedAt = .now
        context.insert(done)
        let journal = Journal(context: context)
        journal.tidyStoredData()
        journal.tidyStoredData()
        XCTAssertNil(profile.bodyMassKg)
        XCTAssertEqual(journal.latestBody(fat: false), 80)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BodyMeasurement>()), 1)
        XCTAssertNil(done.answersData)
        XCTAssertNotNil(done.completedAt)
    }

    func testAnswersSurviveARestart() throws {
        let record = OnboardingRecord()
        context.insert(record)
        var a = answers()
        a.step = 3
        record.answers = a
        try context.save()
        let loaded = try XCTUnwrap(context.fetch(FetchDescriptor<OnboardingRecord>()).first)
        XCTAssertEqual(loaded.answers, a)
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
        XCTAssertTrue(errors.contains("pre_workout needs 2 to 8"), errors)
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
