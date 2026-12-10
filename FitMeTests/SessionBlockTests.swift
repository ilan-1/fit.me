import SwiftData
import XCTest
@testable import FitMe

/// Pre-workout mobility, warm-up sets, cardio and post-workout stretches in the journal.
@MainActor
final class SessionBlockTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext!
    private var journal: Journal!
    private var catalog: [String: Exercise]!
    private var session: Session!

    override func setUp() async throws {
        let schema = Schema(JournalSchema.models)
        container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        context = container.mainContext
        journal = Journal(context: context)
        catalog = ExerciseCatalog.ensure(in: context)
        session = SampleData.gym(context, catalog, date: .now, title: "Upper", plan: [
            .init(key: "db_shoulder_press", warmUps: [(8, 10)], working: Array(repeating: (16, 10), count: 2), rest: 90),
        ])
        journal.addActivities([.init(key: "arm_circle", rounds: 1, seconds: 30, restSeconds: 0, note: ""),
                               .init(key: "scap_push_up", rounds: 1, reps: 10, restSeconds: 0, note: "")],
                              block: .preWorkout, to: session, catalog: catalog)
        journal.addActivities([.init(key: "rowing_machine", rounds: 1, seconds: 600, restSeconds: 0, note: "Easy")],
                              block: .cardio, to: session, catalog: catalog)
        journal.addActivities([.init(key: "doorway_chest_stretch", rounds: 2, seconds: 30, restSeconds: 0, note: "")],
                              block: .postWorkout, to: session, catalog: catalog)
    }

    func testLibraryHasMobilityStretchesAndCardio() {
        let all = ExerciseCatalog.make().values
        XCTAssertGreaterThanOrEqual(all.filter { $0.kind == .mobility }.count, 15)
        XCTAssertGreaterThanOrEqual(all.filter { $0.kind == .stretch }.count, 15)
        XCTAssertGreaterThanOrEqual(all.filter { $0.kind == .cardio }.count, 10)
        XCTAssertTrue(all.filter { $0.kind != .strength }.allSatisfy(\.isBodyweight), "never loaded")
        let keys = Set(all.map(\.key))
        for e in all { for alt in e.alternativeKeys { XCTAssertTrue(keys.contains(alt), "\(e.key) → \(alt)") } }
    }

    func testEntriesRunInBlockOrder() {
        XCTAssertEqual(session.orderedEntries.map(\.block), [.preWorkout, .preWorkout, .main, .cardio, .postWorkout])
        XCTAssertEqual(session.blocks, SessionBlock.allCases)
        XCTAssertEqual(session.cardioMinutes, 10)
        XCTAssertEqual(session.strengthEntries.count, 1)
        XCTAssertEqual(session.workingSetCount, 2, "stretches and cardio don't count as sets")
        XCTAssertEqual(SessionText.kindLine(session), "Strength + cardio · 45 min")
    }

    func testTimedSetLogsTargetTimeAndDistance() throws {
        let rower = try XCTUnwrap(session.entries(in: .cardio).first?.workingSets.first)
        XCTAssertTrue(rower.isTimed)
        XCTAssertEqual(rower.targetText, "10 min")
        journal.log(rower, loadKg: 0, reps: 0, seconds: 540, distanceKm: 2.1)
        XCTAssertEqual(rower.actualSeconds, 540)
        XCTAssertEqual(rower.actualText, "9 min · 2.1 km")
        XCTAssertTrue(rower.isBelowTarget)
        XCTAssertNil(rower.repsInReserve)

        let stretch = try XCTUnwrap(session.entries(in: .postWorkout).first?.workingSets.first)
        journal.log(stretch, loadKg: 0, reps: 0, repsInReserve: 2)
        XCTAssertEqual(stretch.actualSeconds, 30, "no time given means the target was held")
        XCTAssertNil(stretch.repsInReserve, "reps in reserve is for strength only")

        let change = try XCTUnwrap(context.fetch(FetchDescriptor<ChangeRecord>()).first { $0.targetIDs == [rower.id] })
        XCTAssertEqual(change.after["actualSeconds"], "540")
        XCTAssertEqual(change.after["actualDistanceKm"], "2.1")
    }

    func testStretchesAndCardioDontAffectMetricsOrEndedEarly() {
        journal.start(session)
        for set in session.strengthEntries.flatMap(\.orderedSets) {
            journal.log(set, loadKg: set.targetLoadKg, reps: set.targetReps)
        }
        let volume = Metrics.volume(session.samples)
        XCTAssertEqual(volume.kg, 16 * 10 * 2, "warm-ups, stretches and cardio add no volume")
        journal.finish(session, effort: 6)
        XCTAssertEqual(session.status, .done, "skipped stretches and cardio don't end a workout early")
        XCTAssertTrue(session.entries(in: .postWorkout).flatMap(\.sets).allSatisfy { $0.status == .skipped })
    }

    func testHandBuiltWorkoutFilesItemsByKindWithWarmUps() throws {
        let press = try XCTUnwrap(catalog["db_shoulder_press"])
        var lift = journal.draftItem(for: press)
        lift.sets = [.init(loadKg: 16, reps: 10), .init(loadKg: 16, reps: 10)]
        lift.sets.insert(Journal.warmUpSet(for: lift, step: 2), at: 0)
        XCTAssertEqual(lift.sets[0].loadKg, 8)
        let bike = journal.draftItem(for: try XCTUnwrap(catalog["stationary_bike"]))
        XCTAssertEqual(bike.sets.map(\.seconds), [1200])
        let stretch = journal.draftItem(for: try XCTUnwrap(catalog["childs_pose"]))
        XCTAssertEqual(stretch.sets.map(\.seconds), [30, 30])

        let s = try journal.logWorkout(title: "Mixed", on: .now, minutes: 50, effort: 6, items: [stretch, bike, lift])
        XCTAssertEqual(s.orderedEntries.map(\.block), [.main, .cardio, .postWorkout])
        XCTAssertEqual(s.strengthEntries.first?.orderedSets.map(\.label), ["W1", "1", "2"])
        XCTAssertEqual(s.entries(in: .cardio).first?.sets.first?.actualSeconds, 1200)
        XCTAssertEqual(s.doneSetCount, 2)
        XCTAssertEqual(journal.lastTime(exerciseKey: "stationary_bike", before: .distantFuture), "20 min")
    }

    func testCoachCanOnlyReviseStrengthAndSwapsKeepTime() throws {
        let validator = CoachValidator(session: session, equipment: nil, restrictedKeys: [], catalog: catalog)
        // e1 is the first pre-workout drill; e3 is the press.
        XCTAssertNil(validator.resolve(CoachAction(type: .reviseTargets, entryID: "e1", targetLoadKg: 0, targetReps: 12)))
        XCTAssertNotNil(validator.resolve(CoachAction(type: .reviseTargets, entryID: "e3", targetLoadKg: 14, targetReps: 10)))
        let swap = validator.resolve(CoachAction(type: .swapExercise, entryID: "e4", targetLoadKg: 20, targetReps: 10,
                                                 newExerciseKey: "stationary_bike", scope: "today"))
        guard case .swap(_, let to, let load, let reps, _, _)? = swap else { return XCTFail("bike is a valid swap") }
        XCTAssertEqual(to.key, "stationary_bike")
        XCTAssertNil(load)
        XCTAssertNil(reps)
    }

    func testEstimateCountsPreCardioAndPost() {
        let base = PlanProposal.SessionPart(date: "2026-12-10", title: "A", summary: "", durationMin: 45, exercises: [])
        var withExtras = base
        withExtras.cardio = [.init(key: "stationary_bike", rounds: 1, seconds: 600, restSeconds: 0, note: "")]
        withExtras.postWorkout = [.init(key: "pigeon_stretch", rounds: 2, seconds: 30, restSeconds: 0, note: "")]
        let catalog = ExerciseCatalog.make().mapValues(CatalogItem.init)
        // 600 + 15 for the bike; 2 rounds × 30 s × 2 sides + 15 for the stretch.
        XCTAssertEqual(PlanValidator.estimatedMinutes(withExtras, catalog: catalog) - PlanValidator.estimatedMinutes(base),
                       Int((Double(600 + 15 + 120 + 15) / 60).rounded()))
    }
}
