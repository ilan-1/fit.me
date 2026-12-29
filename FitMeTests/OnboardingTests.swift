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

    // MARK: Checks on a planned workout

    private func workout(first: String = "db_shoulder_press") -> PlannedWorkout {
        PlannedWorkout(date: "2026-12-10", title: "Full body A", summary: "", durationMin: 45, items: [
            SampleData.extra("arm_circle", .preWorkout, seconds: 30),
            SampleData.extra("leg_swing_front", .preWorkout, reps: 10),
            SampleData.lift(first, warmUp: [(8, 10)], 15, 10, sets: 3, rest: 90),
            SampleData.lift("goblet_squat", 16, 10, sets: 2, rest: 90),
            SampleData.lift("incline_push_up", 5, 12, sets: 2, rest: 60),
            SampleData.extra("jump_rope", .cardio, seconds: 240),
            SampleData.extra("standing_quad_stretch", .postWorkout, seconds: 30),
            SampleData.extra("doorway_chest_stretch", .postWorkout, seconds: 30),
        ])
    }

    private func check(_ w: inout PlannedWorkout) -> String {
        PlanValidator(catalog: ExerciseCatalog.make(), available: ["dumbbells", "bench", "cable", "bodyweight"],
                      restricted: ["db_split_squat"], steps: [LoadStep(equipment: "dumbbells", stepKg: 2)])
            .check(&w, sessionLengthMin: 45).joined(separator: "\n")
    }

    func testValidatorAcceptsAWorkoutAndSnapsLoads() {
        var w = workout()
        XCTAssertEqual(check(&w), "")
        XCTAssertEqual(w.lifts[0].top?.loadKg, 16, "15 kg snaps to the 2 kg dumbbell step")
        XCTAssertEqual(w.lifts[2].top?.loadKg, 0, "bodyweight is 0 kg")
    }

    func testValidatorRejectsEquipmentAndRestrictions() {
        var w = workout(first: "barbell_back_squat")
        w.items.append(SampleData.lift("db_split_squat", 10, 8, sets: 1, rest: 60))
        let errors = check(&w)
        XCTAssertTrue(errors.contains("barbell_back_squat needs"), errors)
        XCTAssertTrue(errors.contains("db_split_squat is restricted"), errors)
    }

    func testValidatorChecksWarmUpsCardioAndStretches() {
        var w = workout()
        w.items = [
            SampleData.extra("arm_circle", .preWorkout, seconds: 30),                       // too few
            SampleData.lift("db_shoulder_press", 15, 10, sets: 3, rest: 90),                // first loaded lift, no warm-up
            SampleData.lift("goblet_squat", warmUp: [(30, 5)], 16, 10, sets: 2, rest: 90),  // heavier than working
            SampleData.extra("pigeon_stretch", .main, seconds: 30),
            SampleData.extra("jump_rope", .cardio, reps: 100),
            SampleData.extra("goblet_squat", .cardio, seconds: 60),
            SampleData.extra("doorway_chest_stretch", .postWorkout, seconds: 30),
            SampleData.extra("treadmill_run", .postWorkout, seconds: 600),
        ]
        let errors = check(&w)
        XCTAssertTrue(errors.contains("db_shoulder_press is the first loaded lift and needs"), errors)
        XCTAssertTrue(errors.contains("goblet_squat has a warm-up set heavier"), errors)
        XCTAssertTrue(errors.contains("pigeon_stretch is stretch and can't go in main"), errors)
        XCTAssertTrue(errors.contains("warm_up needs 2 to 8"), errors)
        XCTAssertTrue(errors.contains("jump_rope is cardio; give seconds"), errors)
        XCTAssertTrue(errors.contains("goblet_squat is strength and can't go in cardio"), errors)
        XCTAssertTrue(errors.contains("treadmill_run is cardio and can't go in stretches"), errors)
        XCTAssertTrue(errors.contains("treadmill_run needs machines"), errors)
    }

    func testCardioOnlyWorkoutIsAllowedAndCounted() {
        var w = workout()
        w.items = w.items.filter { $0.block == .preWorkout || $0.block == .postWorkout }
            + [SampleData.extra("brisk_walk", .cardio, seconds: 30 * 60, note: "Easy")]
        XCTAssertEqual(check(&w), "")
        XCTAssertEqual(w.cardioMinutes, 30)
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
