import SwiftData
import XCTest
@testable import FitMe

/// Fixes from the second simulator test: changing onboarding answers, added weight on body weight
/// exercises, export dates, and erasing everything.
@MainActor
final class SecondRoundFixesTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext!
    private var journal: Journal!

    override func setUp() async throws {
        let schema = Schema(JournalSchema.models)
        container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        context = container.mainContext
        journal = Journal(context: context)
        ExerciseCatalog.ensure(in: context)
    }

    // MARK: Changing onboarding answers

    private func setupAnswers() -> OnboardingAnswers {
        var a = OnboardingAnswers()
        a.name = "Robin"
        a.gender = .female
        a.heightFeet = 5
        a.heightInches = 8
        a.weightKg = 70
        a.experience = .sixTo24Months
        a.daysPerWeek = 3
        return a
    }

    /// Set up once, then the app learned newer values (an import, a logged weight, the coach's schedule).
    private func setUpThenLearnMore() throws -> (first: OnboardingAnswers, profile: Profile, schedule: Schedule) {
        let first = setupAnswers()
        journal.applyOnboarding(first)
        let profile = try XCTUnwrap(context.fetch(FetchDescriptor<Profile>()).first)
        let schedule = try XCTUnwrap(journal.schedule())
        profile.heightCm = 183
        journal.logBody(weightKg: 76.3, bodyFatPercent: nil)
        schedule.preferredDays = [1, 2, 4, 6]
        return (first, profile, schedule)
    }

    func testChangingAnswersStartsFromWhatTheAppKnowsNow() throws {
        let (_, profile, schedule) = try setUpThenLearnMore()
        let shown = OnboardingAnswers.current(profile: profile, schedule: schedule, weightKg: journal.latestBody(fat: false))
        XCTAssertEqual([shown.heightFeet, shown.heightInches], [6, 0])
        XCTAssertEqual(shown.weightKg, 76.3)
        XCTAssertEqual(shown.daysPerWeek, 4)
        XCTAssertEqual(shown.name, "Robin")
        XCTAssertEqual(shown.gender, .female)
        XCTAssertEqual(shown.experience, .sixTo24Months)
        XCTAssertEqual(shown.step, 0)
    }

    func testTappingThroughWithoutAChangeWritesNothing() throws {
        let (_, profile, schedule) = try setUpThenLearnMore()
        let about = profile.aboutYou
        let changes = try context.fetchCount(FetchDescriptor<ChangeRecord>())
        let shown = OnboardingAnswers.current(profile: profile, schedule: schedule, weightKg: journal.latestBody(fat: false))
        var answers = shown
        answers.step = 5
        journal.applyOnboarding(answers, shown: shown)
        XCTAssertEqual(profile.heightCm, 183, "not rounded to 6 ft 0 in")
        XCTAssertEqual(journal.latestBody(fat: false), 76.3)
        XCTAssertEqual(profile.aboutYou, about)
        XCTAssertEqual(schedule.gymDaysPerWeek, 4)
        XCTAssertEqual(schedule.preferredDays, [1, 2, 4, 6])
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ChangeRecord>()), changes)
    }

    func testOnlyTheChangedAnswerIsWritten() throws {
        let (_, profile, schedule) = try setUpThenLearnMore()
        let shown = OnboardingAnswers.current(profile: profile, schedule: schedule, weightKg: journal.latestBody(fat: false))
        var answers = shown
        answers.weightKg = 77
        journal.applyOnboarding(answers, shown: shown)
        XCTAssertEqual(journal.latestBody(fat: false), 77)
        XCTAssertEqual(profile.heightCm, 183)
        XCTAssertEqual(schedule.preferredDays, [1, 2, 4, 6])
        XCTAssertTrue(profile.aboutYou.contains("77 kg"), profile.aboutYou)

        let again = OnboardingAnswers.current(profile: profile, schedule: schedule, weightKg: journal.latestBody(fat: false))
        var fewer = again
        fewer.daysPerWeek = 2
        journal.applyOnboarding(fewer, shown: again)
        XCTAssertEqual(schedule.preferredDays, [1, 4])
        XCTAssertEqual(journal.latestBody(fat: false), 77)
    }

    // MARK: Added weight

    private func pullUps(_ loads: [Double], daysAgo: Int = 0) throws -> Session {
        let day = JournalCalendar.calendar.date(byAdding: .day, value: -daysAgo, to: .now)!
        let item = WorkoutDraftItem(exerciseKey: "pull_up", sets: loads.map { .init(loadKg: $0, reps: 8) })
        return try journal.planWorkout(title: "Pull", on: day, minutes: 30, items: [item])
    }

    func testAddedWeightCountsInVolume() throws {
        let s = try pullUps([10, 0])
        journal.log(s.allSets[0], loadKg: 10, reps: 8)
        journal.log(s.allSets[1], loadKg: 0, reps: 9)
        let volume = Metrics.volume(s.samples)
        XCTAssertEqual(volume.kg, 80)
        XCTAssertEqual(volume.bodyweightReps, 9)
    }

    func testAddedWeightSetsRecords() {
        func set(_ load: Double, _ reps: Int) -> Metrics.SetSample {
            .init(exerciseKey: "pull_up", date: .now, setType: .working, status: .done, loadKg: load, reps: reps,
                  isPerSide: false, isBodyweight: true)
        }
        XCTAssertEqual(Metrics.newRecords(history: [set(0, 12)], new: [set(10, 6)]).first?.loadKg, 10, "first time with weight")
        XCTAssertEqual(Metrics.newRecords(history: [set(0, 12), set(10, 6)], new: [set(12.5, 6)]).first?.loadKg, 12.5)
        XCTAssertTrue(Metrics.newRecords(history: [set(0, 12), set(10, 6)], new: [set(10, 5), set(0, 12)]).isEmpty)
        XCTAssertEqual(Metrics.newRecords(history: [set(0, 12), set(10, 6)], new: [set(0, 14)]).first?.reps, 14,
                       "most reps without weight is still a record")
        XCTAssertEqual(Metrics.bests([set(0, 20), set(5, 5)])["pull_up"]?.loadKg, 5)
    }

    func testNextSetStartsAtTheWeightJustAdded() throws {
        let s = try pullUps([0, 0])
        XCTAssertEqual(s.allSets[0].startingLoadKg, 0)
        journal.log(s.allSets[0], loadKg: 7.5, reps: 8)
        XCTAssertEqual(s.allSets[1].startingLoadKg, 7.5)
        let planned = try pullUps([10, 12.5])
        journal.log(planned.allSets[0], loadKg: 15, reps: 8)
        XCTAssertEqual(planned.allSets[1].startingLoadKg, 12.5, "a planned weight wins")
    }

    func testSuggestionsKeepTheAddedWeight() throws {
        let s = try pullUps([10, 10])
        let first = s.allSets[0]
        journal.log(first, loadKg: 10, reps: 8, repsInReserve: 4)
        let easier = try XCTUnwrap(WorkoutNudge.evaluate(after: first, step: 2.5, holdIncrease: false))
        XCTAssertEqual(easier.loadKg, 12.5)
        XCTAssertEqual(easier.reps, 8)
        journal.edit(first, loadKg: 10, reps: 5, repsInReserve: 0)
        XCTAssertEqual(WorkoutNudge.evaluate(after: first, step: 2.5, holdIncrease: false)?.loadKg, 7.5)

        let last = Progression.Exposure(date: .now, ref: "h:pull_up", sets: [.init(loadKg: 40, targetReps: 5, reps: 5, rir: 2)])
        let next = Progression.next(history: [last], context: .init(exerciseKey: "pull_up", exerciseName: "Pull-up", isBodyweight: true))
        XCTAssertEqual(next.loadKg, 42.5)
    }

    // MARK: Export

    func testExportUsesThePhonesDay() throws {
        let india = try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = india
        let midnight = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 23)))
        XCTAssertEqual(TrainingExport.day(midnight, timeZone: india), "2026-12-23")
        XCTAssertEqual(TrainingExport.day(midnight.addingTimeInterval(86_399), timeZone: india), "2026-12-23")
        let newYork = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        XCTAssertEqual(TrainingExport.day(midnight, timeZone: newYork), "2026-12-22")
    }

    // MARK: Erase

    func testEraseLeavesOnlyTheExerciseLibrary() throws {
        journal.applyOnboarding(setupAnswers())
        let s = try pullUps([0])
        journal.log(s.allSets[0], loadKg: 0, reps: 8)
        journal.logBody(weightKg: 71, bodyFatPercent: 20)
        context.insert(Routine(name: "Pull day", items: [.init(exerciseKey: "pull_up", sets: [.init(loadKg: 0, reps: 8)])]))
        context.insert(CoachMemoryFact(text: "Trains before work.", category: "other", createdAt: .now))
        let record = OnboardingRecord()
        record.completedAt = .now
        context.insert(record)
        try context.save()
        let exercises = try context.fetchCount(FetchDescriptor<Exercise>())

        journal.eraseTrainingData()

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Routine>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BodyMeasurement>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Session>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<WorkoutSet>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Profile>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Goal>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<CoachMemoryFact>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<OnboardingRecord>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Exercise>()), exercises)
    }
}
