import SwiftData
import XCTest
@testable import FitMe

@MainActor
final class JournalTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext!
    private var journal: Journal!
    private var session: Session!
    private var entry: ExerciseEntry!

    override func setUp() async throws {
        let schema = Schema(JournalSchema.models)
        container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        context = container.mainContext
        journal = Journal(context: context)
        // A clock that ticks one second per call keeps change records in a stable order.
        let clock = TestClock()
        journal.now = { clock.tick() }

        let catalog = SampleData.makeCatalog()
        for exercise in catalog.values { context.insert(exercise) }
        session = SampleData.gym(context, catalog, date: .now, title: "Upper", plan: [
            .init(key: "db_shoulder_press", warmUps: [(8, 10)], working: Array(repeating: (20, 10), count: 3), rest: 90),
        ])
        entry = session.orderedEntries.first
    }

    private func changes() throws -> [ChangeRecord] {
        try context.fetch(FetchDescriptor<ChangeRecord>(sortBy: [SortDescriptor(\.at)]))
    }

    func testPausedTimeIsLeftOutOfTheDuration() throws {
        var t = Date(timeIntervalSince1970: 1_800_000_000)
        journal.now = { t }
        journal.start(session)
        t += 10 * 60
        journal.pause(session)
        XCTAssertTrue(session.isPaused)
        XCTAssertEqual(session.activeSeconds(at: t + 300), 600, "the clock stops while paused")
        t += 5 * 60
        journal.resume(session)
        XCTAssertFalse(session.isPaused)
        XCTAssertEqual(session.pausedSeconds, 300)
        t += 20 * 60
        journal.pause(session)
        t += 2 * 60
        journal.finish(session, effort: 7)
        XCTAssertEqual(session.durationMin, 30, "40 minutes from start, 7 of them paused, rounds down to whole minutes")
        XCTAssertNil(session.pausedAt)
        let actions = try changes().compactMap(\.journalAction)
        XCTAssertTrue(actions.contains(.pauseSession) && actions.contains(.resumeSession))
    }

    func testHomeNoteSaysWhatIsNextWithoutTheModel() throws {
        let tomorrow = JournalCalendar.calendar.date(byAdding: .day, value: 1, to: .now)!
        let next = Session(date: tomorrow, kind: .gym, title: "Lower")
        context.insert(next)
        let rest = HomeNoteFacts.make(session: nil, next: next, recovery: RecoverySnapshot(sleepHours: 5), context: context)
        XCTAssertEqual(rest.moment, .rest)
        XCTAssertFalse(rest.asksModel)
        XCTAssertTrue(rest.localNote.hasPrefix("Rest today. Next up is Lower on"), rest.localNote)
        XCTAssertTrue(rest.localNote.contains("sleep"), rest.localNote)

        let before = HomeNoteFacts.make(session: session, next: next, recovery: RecoverySnapshot(), context: context)
        XCTAssertEqual(before.moment, .before)
        XCTAssertTrue(before.asksModel)
        XCTAssertTrue(before.localNote.contains("Dumbbell shoulder press") || before.localNote.contains("Upper"), before.localNote)
        XCTAssertEqual(before.lifts.count, 1)

        for set in entry.workingSets { journal.log(set, loadKg: 20, reps: 10) }
        journal.finish(session, effort: 7)
        let after = HomeNoteFacts.make(session: session, next: next, recovery: RecoverySnapshot(), context: context)
        XCTAssertEqual(after.moment, .after)
        XCTAssertTrue(after.localNote.hasPrefix("Done: 3 sets"), after.localNote)
        XCTAssertTrue(after.localNote.contains("600 kg"), after.localNote)
        XCTAssertNotEqual(after.cacheKey, before.cacheKey, "one note before and one after")

        XCTAssertEqual(HomeNoteFacts.parse(#"{"note":"  Add 2 kg on the press.  "}"#), "Add 2 kg on the press.")
        XCTAssertNil(HomeNoteFacts.parse("{}"))
    }

    func testSetsAreOrderedWarmUpsFirst() {
        XCTAssertEqual(entry.orderedSets.map(\.label), ["W1", "1", "2", "3"])
    }

    func testLoggingKeepsPlannedTargetAndActualApartAndStartsSession() throws {
        let set = entry.workingSets[1]
        journal.log(set, loadKg: 20, reps: 7, repsInReserve: 0)

        XCTAssertEqual(set.plannedReps, 10)
        XCTAssertEqual(set.targetReps, 10)
        XCTAssertEqual(set.actualReps, 7)
        XCTAssertEqual(set.repsInReserve, 0)
        XCTAssertTrue(set.isBelowTarget)
        XCTAssertEqual(set.loggedVia, .setCard)
        XCTAssertEqual(session.status, .inProgress)

        let log = try changes().last
        XCTAssertEqual(log?.journalAction, .logSet)
        XCTAssertEqual(log?.after["actualReps"], "7")
        XCTAssertNil(log?.before["actualReps"])
        XCTAssertEqual(log?.scope, .thisSet)
    }

    func testRepsInReserveIsWorkingSetsOnlyAndClamped() {
        journal.log(entry.orderedSets[0], loadKg: 8, reps: 10, repsInReserve: 3)
        XCTAssertNil(entry.orderedSets[0].repsInReserve)
        journal.log(entry.workingSets[0], loadKg: 20, reps: 10, repsInReserve: 9)
        XCTAssertEqual(entry.workingSets[0].repsInReserve, 4)
    }

    func testLaterEditIsRecordedAndUndoable() throws {
        let set = entry.workingSets[0]
        journal.log(set, loadKg: 20, reps: 8)
        journal.edit(set, loadKg: 20, reps: 9, repsInReserve: 1, reason: "Miscounted")
        XCTAssertEqual(set.actualReps, 9)
        XCTAssertEqual(set.loggedVia, .laterEdit)

        let edit = try XCTUnwrap(changes().last)
        XCTAssertEqual(edit.journalAction, .editSet)
        XCTAssertEqual(edit.before["actualReps"], "8")
        XCTAssertEqual(edit.after["actualReps"], "9")
        XCTAssertEqual(edit.reason, "Miscounted")

        XCTAssertTrue(journal.undo(edit))
        XCTAssertEqual(set.actualReps, 8)
        XCTAssertNil(set.repsInReserve)
        XCTAssertEqual(set.loggedVia, .setCard)
        let undo = try XCTUnwrap(changes().last)
        XCTAssertEqual(undo.reverts, edit.id)
        XCTAssertEqual(try changes().count, 4, "start, log, edit, undo: nothing is deleted")
    }

    func testReviseTargetsTouchesOnlyOpenSetsAndNeverPlanned() throws {
        journal.log(entry.workingSets[0], loadKg: 20, reps: 7)
        journal.reviseTargets(entry.workingSets, loadKg: 18, reps: 10, reason: "felt too hard")

        XCTAssertEqual(entry.workingSets[0].targetLoadKg, 20)
        XCTAssertEqual(entry.workingSets[1].targetLoadKg, 18)
        XCTAssertEqual(entry.workingSets[1].plannedLoadKg, 20)
        XCTAssertTrue(entry.workingSets[1].targetsRevised)

        let revise = try XCTUnwrap(changes().last)
        XCTAssertEqual(revise.targetIDs.count, 2)
        XCTAssertTrue(journal.undo(revise))
        XCTAssertEqual(entry.workingSets[1].targetLoadKg, 20)
    }

    func testFinishingEarlySkipsRemainingSets() {
        journal.log(entry.orderedSets[0], loadKg: 8, reps: 10)
        journal.log(entry.workingSets[0], loadKg: 20, reps: 10)
        journal.finish(session, effort: 6, skipRemainingAs: .shortOnTime)

        XCTAssertEqual(session.status, .endedEarly)
        XCTAssertEqual(session.effort, 6)
        XCTAssertEqual(entry.workingSets.filter { $0.status == .skipped }.count, 2)
        XCTAssertEqual(entry.workingSets.last?.skipReason, .shortOnTime)
        XCTAssertTrue(session.countsTowardWeek)
    }

    func testAddAndDeleteSet() throws {
        let added = journal.addSet(to: entry)
        XCTAssertEqual(added.label, "4")
        XCTAssertEqual(added.plannedLoadKg, 20)
        journal.delete(added)
        try context.save()
        XCTAssertEqual(entry.workingSets.count, 3)
        XCTAssertEqual(try changes().map(\.journalAction), [.addSet, .deleteSet])
    }

    func testHealthImportCreatesOnceAndMergesOverlaps() throws {
        let start = Date.now.addingTimeInterval(-7200)
        session.startedAt = start
        session.endedAt = start.addingTimeInterval(3000)
        let gymWatch = ImportedWorkout(healthKitID: "A", activityName: "Strength training", start: start.addingTimeInterval(60),
                                       end: start.addingTimeInterval(2900), durationMin: 47, avgHeartRate: 120, maxHeartRate: 160)
        let run = ImportedWorkout(healthKitID: "B", activityName: "Running", start: start.addingTimeInterval(-86_400),
                                  end: start.addingTimeInterval(-86_400 + 1800), durationMin: 30)

        XCTAssertEqual(journal.importWorkouts([gymWatch, run]), 1, "The watch workout merges into the gym session")
        XCTAssertEqual(session.avgHeartRate, 120)
        XCTAssertEqual(session.healthKitWorkoutIDs, ["A"])

        XCTAssertEqual(journal.importWorkouts([gymWatch, run]), 0, "A re-import never duplicates")
        let activities = try context.fetch(FetchDescriptor<Session>()).filter { $0.kind == .activity }
        XCTAssertEqual(activities.count, 1)
        XCTAssertEqual(activities.first?.source, .appleHealth)
    }

    func testSampleDataSeedsOnce() throws {
        let schema = Schema(JournalSchema.models)
        let c = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        SampleData.seedIfNeeded(c.mainContext)
        let count = try c.mainContext.fetchCount(FetchDescriptor<Session>())
        SampleData.seedIfNeeded(c.mainContext)
        XCTAssertEqual(try c.mainContext.fetchCount(FetchDescriptor<Session>()), count)
        XCTAssertNotNil(Journal(context: c.mainContext).activeGoal())
    }
}

private final class TestClock {
    private var t = Date.now
    func tick() -> Date {
        t = t.addingTimeInterval(1)
        return t
    }
}
