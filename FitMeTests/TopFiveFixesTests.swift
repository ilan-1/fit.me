import SwiftData
import XCTest
@testable import FitMe

/// Fixes from the first simulator test: nothing-done workouts, moving and deleting, the kept place
/// and rest timer, routine sections, and the name staying on the phone.
@MainActor
final class TopFiveFixesTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext!
    private var journal: Journal!
    private var cal: Calendar { JournalCalendar.calendar }

    override func setUp() async throws {
        let schema = Schema(JournalSchema.models)
        container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        context = container.mainContext
        journal = Journal(context: context)
        ExerciseCatalog.ensure(in: context)
    }

    private func press(warmUp: Bool = true) -> WorkoutDraftItem {
        var sets: [WorkoutDraftItem.Set] = [.init(loadKg: 20, reps: 10), .init(loadKg: 20, reps: 10)]
        if warmUp { sets.insert(.init(loadKg: 10, reps: 8, isWarmUp: true), at: 0) }
        return WorkoutDraftItem(exerciseKey: "db_bench_press", sets: sets)
    }

    private func bike(_ minutes: Int, _ block: SessionBlock? = nil) -> WorkoutDraftItem {
        WorkoutDraftItem(exerciseKey: "stationary_bike", sets: [.init(loadKg: 0, reps: 0, seconds: minutes * 60)], block: block)
    }

    private func planned(_ title: String = "Push", days: Int = 0) throws -> Session {
        try journal.planWorkout(title: title, on: cal.date(byAdding: .day, value: days, to: .now)!, minutes: 45, items: [press()])
    }

    // MARK: Nothing done

    func testAWorkoutWithOnlyAWarmUpDoesNotCountTowardTheWeek() throws {
        let s = try planned()
        journal.start(s)
        let sets = s.allSets
        journal.log(sets[0], loadKg: 10, reps: 8)
        XCTAssertFalse(s.hasTraining, "one warm-up set isn't a workout")
        journal.finish(s, effort: nil)
        XCTAssertFalse(s.countsTowardWeek)
        XCTAssertEqual(journal.sessionsDonePerWeek(weeks: 1, now: .now), [0])
    }

    func testOneWorkingSetOrCardioAloneCounts() throws {
        let s = try planned()
        journal.log(s.allSets[1], loadKg: 20, reps: 10)
        journal.finish(s, effort: nil)
        XCTAssertTrue(s.countsTowardWeek)
        let ride = try journal.planWorkout(title: "Ride", on: .now, minutes: 20, items: [bike(20)])
        XCTAssertFalse(ride.hasTraining)
        journal.log(ride.allSets[0], loadKg: 0, reps: 0)
        XCTAssertTrue(ride.hasTraining)
        XCTAssertTrue(Session(date: .now, kind: .gym, title: "Kept without sets", status: .done).countsTowardWeek)
    }

    func testDiscardPutsTheWorkoutBackInThePlan() throws {
        let s = try planned()
        journal.start(s)
        journal.log(s.allSets[0], loadKg: 12, reps: 5)
        journal.pause(s)
        journal.discard(s)
        XCTAssertEqual(s.status, .planned)
        XCTAssertNil(s.startedAt)
        XCTAssertFalse(s.isPaused)
        XCTAssertTrue(s.allSets.allSatisfy { $0.status == .toDo && $0.actualReps == nil && $0.loggedAt == nil })
        journal.start(s)
        XCTAssertEqual(s.status, .inProgress, "it can be started again")
    }

    // MARK: Move and delete

    func testTheUserCanMoveAMissedWorkoutButTheCoachCannot() throws {
        let s = try planned()
        s.date = cal.date(byAdding: .day, value: -3, to: cal.startOfDay(for: .now))!
        s.status = .missed
        XCTAssertFalse(journal.moveSession(s, to: .now, actor: .coach, reason: ""))
        XCTAssertTrue(journal.moveSession(s, to: .now, actor: .user, reason: ""))
        XCTAssertEqual(s.status, .planned)
        XCTAssertTrue(cal.isDateInToday(s.date))
        journal.log(s.allSets[1], loadKg: 20, reps: 10)
        XCTAssertFalse(journal.moveSession(s, to: .now, actor: .user, reason: ""), "a workout under way stays")
    }

    func testADeletedWorkoutLeavesHistoryRecordsAndTheWeek() throws {
        let yesterday = cal.date(byAdding: .day, value: -1, to: .now)!
        let s = try journal.logWorkout(title: "Push", on: yesterday, minutes: 40, effort: 7, items: [press(warmUp: false)])
        XCTAssertNotNil(journal.lastTime(exerciseKey: "db_bench_press", before: .now))
        journal.deleteSession(s)
        XCTAssertNil(journal.lastTime(exerciseKey: "db_bench_press", before: .now))
        XCTAssertTrue(journal.samples(before: .now).isEmpty)
        XCTAssertFalse(s.countsTowardWeek)
        XCTAssertNil(s.loadSample)
        XCTAssertTrue(try context.fetch(FetchDescriptor<ChangeRecord>()).contains { $0.journalAction == .deleteSession })
    }

    // MARK: Place and rest

    func testPlaceAndRestSurviveLeavingAndBelongToOneWorkout() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "TopFiveFixesTests"))
        defer { defaults.removePersistentDomain(forName: "TopFiveFixesTests") }
        // Whole seconds, so the date is the same after JSON.
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let id = UUID(), entry = UUID()
        WorkoutPlace(sessionID: id, entryID: entry, restEnd: now + 60, restLength: 90).save(to: defaults)
        let back = WorkoutPlace.load(for: id, now: now, from: defaults)
        XCTAssertEqual(back?.entryID, entry)
        XCTAssertEqual(back?.restEnd, now + 60)
        XCTAssertNil(WorkoutPlace.load(for: UUID(), now: now, from: defaults))
        let late = WorkoutPlace.load(for: id, now: now + 61, from: defaults)
        XCTAssertEqual(late?.entryID, entry, "the place stays")
        XCTAssertNil(late?.restEnd, "a rest that ran out is dropped")
        WorkoutPlace.clear(for: id, in: defaults)
        XCTAssertNil(WorkoutPlace.load(for: id, now: now, from: defaults))
    }

    // MARK: Routine sections

    func testSchedulingARoutineKeepsWarmUpsInTheWarmUp() throws {
        var pull = WorkoutDraftItem(exerciseKey: "band_pull_apart", sets: [.init(loadKg: 0, reps: 15)])
        pull.block = .preWorkout
        let made = try journal.planWorkout(title: "Upper", on: .now, minutes: 60, items: [bike(5, .preWorkout), pull, press(), bike(20)])
        XCTAssertEqual(made.orderedEntries.map(\.block), [.preWorkout, .preWorkout, .main, .cardio])

        let routine = try journal.saveRoutine(name: "Upper", items: journal.routineItems(from: made), minutes: 60)
        let s = try journal.schedule(routine, on: .now)
        XCTAssertEqual(s.orderedEntries.map(\.block), [.preWorkout, .preWorkout, .main, .cardio])
        XCTAssertEqual(s.orderedEntries.map { $0.performedExercise?.key }, ["stationary_bike", "band_pull_apart", "db_bench_press", "stationary_bike"])
        XCTAssertEqual(s.strengthEntries.count, 1)
    }

    func testAnOlderRoutineTakesItsSectionsFromTheWorkoutOfTheSameName() throws {
        let pull = WorkoutDraftItem(exerciseKey: "band_pull_apart", sets: [.init(loadKg: 0, reps: 15)])
        var warm = pull
        warm.block = .preWorkout
        let original = try journal.planWorkout(title: "Upper B", on: .now, minutes: 60, items: [bike(5, .preWorkout), warm, press(), bike(20, .cardio)])
        original.source = .plan

        let old = try journal.saveRoutine(name: "Upper B", items: [bike(5), pull, press(), bike(20)], minutes: 60)
        XCTAssertTrue(old.items.allSatisfy { $0.block == nil })
        let s = try journal.schedule(old, on: .now)
        XCTAssertEqual(s.orderedEntries.map(\.block), [.preWorkout, .preWorkout, .main, .cardio])
        XCTAssertEqual(old.items.map(\.block), [.preWorkout, .preWorkout, .main, .cardio], "and keeps them")

        let unknown = try journal.saveRoutine(name: "Other", items: [bike(5), press()], minutes: 60)
        XCTAssertEqual(try journal.schedule(unknown, on: .now).orderedEntries.map(\.block), [.main, .cardio], "by kind, as before")
    }

    func testRoutinesSavedBeforeSectionsStillOpen() throws {
        let json = #"[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","exerciseKey":"push_up","sets":[],"restSeconds":60}]"#
        let items = try JSONDecoder().decode([WorkoutDraftItem].self, from: Data(json.utf8))
        XCTAssertEqual(items.first?.restSeconds, 60)
        XCTAssertNil(items.first?.block)
    }

    // MARK: Name

    func testTheNameIsNeverInWhatTheCoachReads() throws {
        var a = OnboardingAnswers()
        a.name = "Robin"
        a.gender = .male
        XCTAssertFalse(a.aboutYou.contains("Robin"), a.aboutYou)

        let profile = Profile(aboutYou: "Robin, male. 5 ft 9 in. Robin's knee aches; likes robins.", experienceLevel: "")
        profile.name = "Robin"
        profile.preferences = "Call me Robin."
        profile.pastBests = "Robin benched 60 kg"
        profile.medicalFlag = true
        profile.medicalNote = "Robin had surgery"
        context.insert(profile)
        journal.updateAboutYou("Robin trains before work.")

        let tools = CoachReadTools(context: context)
        let sent = tools.profile().jsonText
        XCTAssertFalse(sent.contains("Robin"), sent)
        XCTAssertNil(tools.profile()["name"])
        let day = CoachReadTools.ymd.string(from: .now)
        let changes = try tools.changes(["from": .string(day), "to": .string(day), "limit": 50]).jsonText
        XCTAssertTrue(changes.contains("trains before work"), changes)
        XCTAssertFalse(changes.contains("Robin"), changes)
        XCTAssertEqual(profile.withoutName("Robin, male. Robin's knee; robins."), "male. the user's knee; robins.")
    }

    func testChangingOnboardingAnswersRefreshesAboutYouThatStillHasTheName() throws {
        var before = OnboardingAnswers()
        before.name = "Robin"
        before.gender = .male
        journal.applyOnboarding(before)
        let profile = try XCTUnwrap(context.fetch(FetchDescriptor<Profile>()).first)
        profile.aboutYou = "Robin, male" + before.aboutYou.dropFirst("Male".count)
        var after = before
        after.weightKg = 81
        journal.applyOnboarding(after, previous: before)
        XCTAssertEqual(profile.aboutYou, after.aboutYou)
    }

    // MARK: Rest alert

    func testRestAlertSoundsInAppUnlessTheAppWasAway() {
        XCTAssertTrue(RestAlert.alertsInApp(late: 0.05, inBackground: false))
        XCTAssertTrue(RestAlert.alertsInApp(late: 3, inBackground: false), "a late wake still alerts")
        XCTAssertFalse(RestAlert.alertsInApp(late: 0, inBackground: true))
        XCTAssertFalse(RestAlert.alertsInApp(late: 60, inBackground: false), "the app was suspended when rest ended")
    }

    func testRestCountdownMovesAndCancels() {
        let alert = RestAlert.shared
        let end = Date.now.addingTimeInterval(60)
        alert.countDown(to: end)
        XCTAssertEqual(alert.countingTo, end)
        let later = end.addingTimeInterval(15)
        alert.countDown(to: later)
        XCTAssertEqual(alert.countingTo, later)
        alert.cancel()
        XCTAssertNil(alert.countingTo)
        alert.countDown(to: .now.addingTimeInterval(-1))
        XCTAssertNil(alert.countingTo)
    }

    func testRestChimeIsInTheApp() {
        XCTAssertNotNil(Bundle.main.url(forResource: "RestOver", withExtension: "wav"))
    }
}
