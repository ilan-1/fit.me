import SwiftData
import XCTest
@testable import FitMe

@MainActor
final class HistoryImportTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext!
    private var journal: Journal!
    private let today = JournalCalendar.parseDay("2026-12-15")!.addingTimeInterval(9 * 3600)

    override func setUp() async throws {
        let schema = Schema(JournalSchema.models)
        container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        context = container.mainContext
        journal = Journal(context: context, now: { [today] in today })
        ExerciseCatalog.ensure(in: context)
    }

    private let json = """
    {
      "version": 1,
      "profile": {"name": "Ilan", "height_cm": 183, "weight_kg": 76, "past_bests": "Bench 60 kg x 7"},
      "body": [{"date": "2026-11-29", "weight_kg": 76}],
      "schedule": {"gym_days": [1, 2, 4, 5], "session_length_min": 75, "sports": [{"name": "Indoor climbing", "days": [6]}]},
      "goal": {"statement": "Train 4 gym days a week", "weeks": 12, "user_words": "Bigger arms"},
      "memory": [{"text": "Curl rest 150 s", "category": "preference"}],
      "week": {"start": "2026-12-14", "focus": "Week 3 back"},
      "sessions": [
        {"date": "2026-12-01", "title": "Lower A", "status": "done", "summary": "UNSURE: sets not reported"},
        {"date": "2026-12-05", "kind": "activity", "activity_type": "Indoor climbing", "title": "Climbing"},
        {"date": "2026-12-07", "title": "Upper A", "entries": [
          {"key": "incline_db_curl", "sets": [
            {"load_kg": 20, "reps": 8, "status": "done", "actual_reps": 8},
            {"load_kg": 20, "reps": 8, "status": "done", "actual_reps": 6, "rir": 0}]}]},
        {"date": "2026-12-15", "title": "Lower A", "status": "planned", "entries": [
          {"key": "barbell_back_squat", "note": "3 x 6-8", "sets": [
            {"type": "warm_up", "load_kg": 30, "reps": 5}, {"load_kg": 55, "reps": 6}]},
          {"key": "stationary_bike", "block": "cardio", "sets": [{"seconds": 900}]}]},
        {"date": "2026-12-10", "title": "Old plan", "status": "planned"}
      ],
      "routines": [{"name": "Lower A", "minutes": 75, "entries": [{"key": "barbell_back_squat", "sets": [{"load_kg": 55, "reps": 6}]}]}]
    }
    """

    private func file() throws -> HistoryImport { try HistoryImport.decode(Data(json.utf8)) }

    func testImportWritesProfileScheduleGoalHistoryAndPlan() throws {
        let report = try journal.importHistory(try file())
        XCTAssertEqual(report.sessionsAdded, 3)
        XCTAssertEqual(report.plannedAdded, 1, "a plan for a past day is dropped")
        XCTAssertEqual(report.setsAdded, 2)
        XCTAssertTrue(report.goalSet)

        let profile = try XCTUnwrap(try context.fetch(FetchDescriptor<Profile>()).first)
        XCTAssertEqual(profile.name, "Ilan")
        XCTAssertEqual(profile.heightCm, 183)
        XCTAssertEqual(profile.pastBests, "Bench 60 kg x 7")

        let schedule = try XCTUnwrap(journal.schedule())
        XCTAssertEqual(schedule.preferredDays, [1, 2, 4, 5])
        XCTAssertEqual(schedule.gymDaysPerWeek, 4)
        XCTAssertEqual(schedule.otherSports.first?.usualDays, [6])
        XCTAssertEqual(journal.activeGoal()?.targetWeeks, 12)

        let sessions = try context.fetch(FetchDescriptor<Session>(sortBy: [SortDescriptor(\.date)]))
        let placeholder = try XCTUnwrap(sessions.first { $0.title == "Lower A" && $0.status == .done })
        XCTAssertTrue(placeholder.entries.isEmpty, "unknown sets are never made up")
        XCTAssertEqual(placeholder.summary, "UNSURE: sets not reported")

        let climb = try XCTUnwrap(sessions.first { $0.kind == .activity })
        XCTAssertEqual(climb.activityType, "Indoor climbing")

        let curls = try XCTUnwrap(sessions.first { $0.title == "Upper A" }).allSets
        XCTAssertEqual(curls.map(\.actualReps), [8, 6])
        XCTAssertEqual(curls.map(\.actualLoadKg), [20, 20])
        XCTAssertEqual(curls.last?.repsInReserve, 0)
        XCTAssertTrue(sessions.filter { $0.status == .done }.allSatisfy { $0.source == .plan },
                      "imported history is shown like workouts done in the app, not as logged by hand")
        XCTAssertEqual(Set(curls.map(\.loggedVia)), [.setCard])

        let plan = try XCTUnwrap(sessions.first { $0.status == .planned })
        XCTAssertEqual(plan.blocks, [.main, .cardio])
        XCTAssertEqual(plan.entries(in: .main).first?.orderedSets.map(\.setType), [.warmUp, .working])
        XCTAssertEqual(plan.cardioMinutes, 15)
        XCTAssertEqual(plan.week?.focus, "Week 3 back")

        XCTAssertEqual(try context.fetch(FetchDescriptor<Routine>()).count, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<CoachMemoryFact>()).count, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<BodyMeasurement>()).count, 1)
    }

    func testRunningTwiceAddsNothingNew() throws {
        _ = try journal.importHistory(try file())
        let again = try journal.importHistory(try file())
        XCTAssertEqual(again.sessionsAdded, 0)
        XCTAssertEqual(again.plannedAdded, 0)
        XCTAssertEqual(again.sessionsSkipped, 4)
        XCTAssertEqual(again.memoryFacts, 0)
        XCTAssertEqual(again.routines, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<Session>()).count, 4)
    }

    func testDoneSetWithoutRepsIsRejectedAndNothingIsWritten() throws {
        let bad = """
        {"sessions": [{"date": "2026-12-14", "title": "Upper A", "entries": [
          {"key": "barbell_bench_press", "sets": [{"load_kg": 50, "reps": 6, "status": "done"}]}]}]}
        """
        XCTAssertThrowsError(try journal.importHistory(try HistoryImport.decode(Data(bad.utf8))))
        XCTAssertTrue(try context.fetch(FetchDescriptor<Session>()).isEmpty)
    }

    func testUnknownExerciseIsRejected() throws {
        let bad = """
        {"sessions": [{"date": "2026-12-14", "title": "Upper A", "entries": [{"key": "nope", "sets": []}]}]}
        """
        XCTAssertThrowsError(try journal.importHistory(try HistoryImport.decode(Data(bad.utf8)))) {
            XCTAssertEqual($0 as? HistoryImport.ImportError, .unknownExercise("nope"))
        }
    }

    func testPlannedSessionReplacesAnUntouchedPlanThatDay() throws {
        let old = Session(date: today, kind: .gym, title: "Full body")
        context.insert(old)
        let report = try journal.importHistory(try file())
        XCTAssertEqual(report.plannedReplaced, 1)
        XCTAssertTrue(old.isHidden)
    }

    func testReplacingErasesTheJournalFirst() throws {
        let mine = Session(date: JournalCalendar.parseDay("2026-12-02")!, kind: .gym, title: "Mine", status: .done)
        context.insert(mine)
        context.insert(Routine(name: "Old routine", items: []))
        context.insert(CoachMemoryFact(text: "Old fact", category: "other"))
        _ = try journal.importHistory(try file(), replacing: true)
        let titles = try context.fetch(FetchDescriptor<Session>()).map(\.title)
        XCTAssertFalse(titles.contains("Mine"))
        XCTAssertEqual(try context.fetch(FetchDescriptor<Routine>()).map(\.name), ["Lower A"])
        XCTAssertEqual(try context.fetch(FetchDescriptor<CoachMemoryFact>()).map(\.text), ["Curl rest 150 s"])
    }
}
