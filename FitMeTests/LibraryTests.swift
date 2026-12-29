import SwiftData
import XCTest
@testable import FitMe

@MainActor
final class LibraryTests: XCTestCase {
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

    private func item(_ key: String, _ sets: [(Double, Int)]) -> WorkoutDraftItem {
        WorkoutDraftItem(exerciseKey: key, sets: sets.map { .init(loadKg: $0.0, reps: $0.1) })
    }

    // MARK: Catalog

    func testLibraryHasAtLeast150UniqueExercisesWithValidAlternatives() {
        let all = ExerciseCatalog.entries()
        XCTAssertGreaterThanOrEqual(all.count, 150)
        let keys = all.map(\.key)
        XCTAssertEqual(Set(keys).count, keys.count, "keys are unique")
        XCTAssertEqual(Set(all.map { $0.name.lowercased() }).count, all.count, "names are unique")
        let known = Set(keys)
        for e in all {
            XCTAssertFalse(e.muscleRaw.isEmpty, "\(e.key) has a muscle")
            XCTAssertTrue(Set(e.equipment).isSubset(of: ExerciseCatalogVocabulary.equipment), "\(e.key) equipment")
            for alt in e.alternativeKeys { XCTAssertTrue(known.contains(alt), "\(e.key) → \(alt)") }
        }
        for m in MuscleGroup.allCases {
            XCTAssertGreaterThanOrEqual(all.filter { $0.muscleGroup == m }.count, 4, "\(m) has exercises")
        }
    }

    func testLibraryHasCalisthenicsAndWeightedBodyweightMoves() {
        let all = Dictionary(uniqueKeysWithValues: ExerciseCatalog.entries().map { ($0.key, $0) })
        for key in ["push_up", "pike_push_up", "pull_up", "chin_up", "bodyweight_split_squat", "bodyweight_step_up",
                    "weighted_pull_up", "weighted_chin_up", "parallel_bar_dip", "weighted_dip", "pistol_squat",
                    "archer_push_up", "wall_handstand_push_up", "muscle_up", "l_sit", "shrimp_squat"] {
            XCTAssertNotNil(all[key], key)
        }
        XCTAssertEqual(all["weighted_pull_up"]?.isBodyweight, true, "load is the added weight")
    }

    // MARK: Several workouts in a day

    func testTwoWorkoutsInADayRunOneAtATimeAndBothCount() throws {
        let a = try journal.planWorkout(title: "Morning", on: .now, minutes: 45, items: [item("db_bench_press", [(60, 8)])])
        let b = try journal.planWorkout(title: "Evening", on: .now, minutes: 45, items: [item("barbell_back_squat", [(80, 5)])])
        journal.start(a)
        journal.start(b)
        XCTAssertTrue(a.isPaused, "starting the second pauses the first")
        XCTAssertFalse(b.isPaused)
        XCTAssertEqual(Session.upFront(of: [a, b])?.id, b.id, "the running one comes first")
        journal.resume(a)
        XCTAssertFalse(a.isPaused)
        XCTAssertTrue(b.isPaused, "resuming one pauses the other")

        for s in [a, b] {
            for set in s.allSets { journal.log(set, loadKg: set.targetLoadKg, reps: set.targetReps) }
            if s.id == a.id {
                journal.finish(s, effort: nil)
                XCTAssertEqual(Session.upFront(of: [a, b])?.id, b.id, "then the one left to do")
            } else {
                journal.finish(s, effort: nil)
            }
        }
        XCTAssertEqual(journal.sessionsDonePerWeek(weeks: 1, now: .now), [2])
    }

    func testRoutineStartedNowIsTodaysWorkout() throws {
        let r = try journal.saveRoutine(name: "Push", items: [item("db_bench_press", [(60, 8)])], minutes: 30)
        let s = try journal.schedule(r, on: .now)
        journal.start(s)
        XCTAssertEqual(s.status, .inProgress)
        XCTAssertTrue(JournalCalendar.calendar.isDateInToday(s.date))
        XCTAssertEqual(r.timesUsed, 1)
    }

    // MARK: Goals set by hand

    func testHandSetGoalsAddUpToFiveAndCanBeReplacedRemovedAndReordered() throws {
        let first = try journal.setGoal(.consistency(weeksInARow: 8), weeks: 8)
        let goal = try journal.setGoal(.lift(exerciseKey: "weighted_pull_up", loadKg: 20, reps: 5), weeks: 12)
        XCTAssertEqual(journal.activeGoals().map(\.id), [first.id, goal.id], "added after the main goal")
        XCTAssertEqual(goal.statement, "Weighted pull-up 20 kg × 5")
        for w in [4, 6, 10] { try journal.setGoal(.consistency(weeksInARow: w), weeks: 12) }
        XCTAssertThrowsError(try journal.setGoal(.consistency(weeksInARow: 3), weeks: 12), "five at most")

        let swapped = try journal.setGoal(.lift(exerciseKey: "weighted_dip", loadKg: 30, reps: 5), weeks: 12, replacing: goal)
        XCTAssertEqual(goal.status, .replaced)
        XCTAssertEqual(journal.activeGoals()[1].id, swapped.id, "takes the replaced goal's place")

        journal.makeMainGoal(swapped)
        XCTAssertEqual(journal.activeGoal()?.id, swapped.id)
        journal.removeGoal(swapped)
        XCTAssertEqual(journal.activeGoal()?.id, first.id)
        XCTAssertEqual(journal.activeGoals().count, 4)
        XCTAssertTrue(try context.fetch(FetchDescriptor<ChangeRecord>()).contains { $0.journalAction == .removeGoal })
    }

    func testHandSetBodyGoalNeedsAValueAndStoresTheChange() throws {
        XCTAssertThrowsError(try journal.setGoal(.bodyFat(targetPercent: 15), weeks: 12))
        let goal = try journal.setGoal(.bodyFat(targetPercent: 15), weeks: 12, currentBody: 19)
        XCTAssertEqual(goal.bodyMetric, "body_fat")
        XCTAssertEqual(goal.targetChange ?? 0, -4, accuracy: 0.001)
        XCTAssertEqual(journal.latestBody(fat: true), 19)
        let r = GoalRoadmap(context: context)
        XCTAssertEqual(r.current(for: goal)?.value, 19, "the logged value counts without Apple Health")
    }

    func testEnsureBackfillsMuscleOnOldRows() throws {
        let squat = try XCTUnwrap(journal.allExercises().first { $0.key == "goblet_squat" })
        squat.muscleRaw = ""
        ExerciseCatalog.ensure(in: context)
        XCTAssertEqual(squat.muscleRaw, MuscleGroup.quads.rawValue)
    }

    // MARK: Custom exercises

    func testCustomExerciseNeedsAUniqueName() throws {
        let made = try journal.addCustomExercise(name: "  Landmine press ", muscle: .shoulders, equipment: ["barbell"])
        XCTAssertEqual(made.name, "Landmine press")
        XCTAssertTrue(made.isCustom)
        XCTAssertEqual(made.muscleGroup, .shoulders)
        XCTAssertThrowsError(try journal.addCustomExercise(name: "landmine PRESS", muscle: .chest, equipment: []))
        XCTAssertThrowsError(try journal.addCustomExercise(name: "Goblet squat", muscle: .quads, equipment: []))
        XCTAssertThrowsError(try journal.addCustomExercise(name: "   ", muscle: .quads, equipment: []))
        let plain = try journal.addCustomExercise(name: "Sandbag hold", muscle: .core, equipment: [])
        XCTAssertEqual(plain.equipment, ["bodyweight"])
    }

    func testCustomExerciseCanBeDeletedOnlyWhenUnused() throws {
        let unused = try journal.addCustomExercise(name: "Sled push", muscle: .fullBody, equipment: [])
        XCTAssertTrue(journal.deleteCustomExercise(unused))

        let used = try journal.addCustomExercise(name: "Landmine row", muscle: .back, equipment: ["barbell"])
        try journal.logWorkout(title: "Back", on: .now, minutes: 30, effort: 6, items: [item(used.key, [(40, 8)])])
        XCTAssertFalse(journal.deleteCustomExercise(used), "deleting would break history")

        let library = try XCTUnwrap(journal.allExercises().first { $0.key == "push_up" })
        XCTAssertFalse(journal.deleteCustomExercise(library), "library exercises stay")
    }

    // MARK: Plan and log

    func testPlannedWorkoutIsAManualPlannedSession() throws {
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: .now)!
        let s = try journal.planWorkout(title: "Push", on: tomorrow, minutes: 50, items: [
            item("db_bench_press", [(20, 10), (20, 10), (20, 8)]),
            item("push_up", []),
        ])
        XCTAssertEqual(s.status, .planned)
        XCTAssertEqual(s.source, .manual)
        XCTAssertEqual(s.orderedEntries.count, 1, "exercises with no sets are left out")
        XCTAssertEqual(s.allSets.map(\.targetReps), [10, 10, 8])
        XCTAssertTrue(s.allSets.allSatisfy { $0.status == .toDo })
    }

    // MARK: Routines

    func testRoutineKeepsOrderAndRestAndSchedulesAPlannedSession() throws {
        var press = item("db_bench_press", [(20, 10), (20, 10)])
        press.restSeconds = 120
        let squat = item("goblet_squat", [(16, 10)])
        let routine = try journal.saveRoutine(name: "  Push day ", items: [squat, press, item("push_up", [])], minutes: 50)
        XCTAssertEqual(routine.name, "Push day")
        XCTAssertEqual(routine.items.map(\.exerciseKey), ["goblet_squat", "db_bench_press"], "order kept, empty items left out")
        XCTAssertEqual(routine.setCount, 3)

        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: .now)!
        let s = try journal.schedule(routine, on: tomorrow)
        XCTAssertEqual(s.title, "Push day")
        XCTAssertEqual(s.status, .planned)
        XCTAssertEqual(s.plannedDurationMin, 50)
        XCTAssertEqual(s.orderedEntries.map(\.restSeconds), [90, 120], "the default rest, then the routine's own")
        XCTAssertEqual(routine.timesUsed, 1)

        let again = try journal.saveRoutine(name: "Push", items: [press], minutes: 40, existing: routine)
        XCTAssertEqual(again.id, routine.id)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Routine>()), 1)
        let actions = try context.fetch(FetchDescriptor<ChangeRecord>()).compactMap(\.journalAction)
        XCTAssertTrue(actions.contains(.saveRoutine))

        journal.deleteRoutine(routine)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Routine>()), 0)
        XCTAssertNotNil(try context.fetch(FetchDescriptor<Session>()).first, "planned sessions stay")
    }

    func testAFinishedWorkoutBecomesRoutineItemsAtWhatWasDone() throws {
        let s = try journal.logWorkout(title: "Legs", on: .now, minutes: 40, effort: 7, items: [
            item("goblet_squat", [(16, 10), (18, 8)]),
        ])
        let items = journal.routineItems(from: s)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].sets.map(\.loadKg), [16, 18])
        XCTAssertEqual(items[0].sets.map(\.reps), [10, 8])
        XCTAssertEqual(items[0].restSeconds, 90)
    }

    func testRestChipCyclesThroughTheSteps() {
        XCTAssertEqual(WorkoutBuilderView.nextRest(90), 120)
        XCTAssertEqual(WorkoutBuilderView.nextRest(180), 0)
        XCTAssertEqual(WorkoutBuilderView.nextRest(0), 45)
    }

    func testLoggedWorkoutIsDoneAndCountsTowardTheWeek() throws {
        let s = try journal.logWorkout(title: "", on: .now, minutes: 40, effort: 12, items: [
            item("goblet_squat", [(16, 10), (16, 9)]),
        ])
        XCTAssertEqual(s.title, "Workout")
        XCTAssertEqual(s.status, .done)
        XCTAssertEqual(s.effort, 10, "effort is clamped to 10")
        XCTAssertEqual(s.durationMin, 40)
        XCTAssertTrue(s.countsTowardWeek)
        XCTAssertEqual(s.allSets.compactMap(\.actualReps), [10, 9])
        XCTAssertTrue(s.allSets.allSatisfy { $0.loggedVia == .manual })
        XCTAssertEqual(journal.lastTime(exerciseKey: "goblet_squat", before: .distantFuture), "16 kg × 10, 9")
        let records = try context.fetch(FetchDescriptor<ChangeRecord>()).compactMap(\.journalAction)
        XCTAssertTrue(records.contains(.logWorkout))
    }

    func testCannotLogTheFutureOrAnEmptyWorkout() {
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: .now)!
        XCTAssertThrowsError(try journal.logWorkout(title: "x", on: tomorrow, minutes: 30, effort: nil,
                                                    items: [item("push_up", [(0, 10)])]))
        XCTAssertThrowsError(try journal.logWorkout(title: "x", on: .now, minutes: 30, effort: nil, items: []))
    }

    func testDraftStartsFromLastSession() throws {
        let squat = try XCTUnwrap(journal.allExercises().first { $0.key == "goblet_squat" })
        XCTAssertEqual(journal.draftItem(for: squat).sets.map(\.reps), [10, 10, 10])
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: .now)!
        try journal.logWorkout(title: "Legs", on: yesterday, minutes: 30, effort: nil,
                               items: [item("goblet_squat", [(18, 8), (18, 7)])])
        let draft = journal.draftItem(for: squat)
        XCTAssertEqual(draft.sets.map(\.loadKg), [18, 18])
        XCTAssertEqual(draft.sets.map(\.reps), [8, 7])
    }
}
