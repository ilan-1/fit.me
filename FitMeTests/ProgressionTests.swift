import SwiftData
import XCTest
@testable import FitMe

/// Step 3: the progression engine's rules, one behaviour per test, plus the journal reader.
final class ProgressionTests: XCTestCase {
    private let now = ISO8601DateFormatter().date(from: "2026-12-09T12:00:00Z")!

    private func day(_ daysAgo: Int) -> Date { now.addingTimeInterval(-Double(daysAgo) * 86_400) }

    /// One exposure: a load, the reps per set (nil = skipped), the target, and the RIR per set.
    private func ex(_ load: Double, _ reps: [Int?], target: Int, rir: [Int?]? = nil, daysAgo: Int = 3, key: String = "bench") -> Progression.Exposure {
        let rirs = rir ?? Array(repeating: nil, count: reps.count)
        let sets = zip(reps, rirs).map { Progression.SetResult(loadKg: load, targetReps: target, reps: $0, rir: $1) }
        return Progression.Exposure(date: day(daysAgo), ref: "h:\(key):\(daysAgo)", sets: sets)
    }

    private func ctx(step: Double = 2.5, bodyweight: Bool = false, lower: Bool = false, planned: Progression.Planned? = nil,
                     flags: [Metrics.RecoveryFlag] = [], hard: String? = nil, missed: Int = 0, pain: Bool = false) -> Progression.Context {
        Progression.Context(exerciseKey: "bench", exerciseName: "Bench", stepKg: step, isBodyweight: bodyweight, isLowerBody: lower,
                            planned: planned, now: now, recoveryFlags: flags, recoveryRef: flags.isEmpty ? nil : "r:today",
                            recentHardActivity: hard, recentHardActivityRef: hard == nil ? nil : "s:yesterday",
                            missedSince: missed, painRestriction: pain)
    }

    private func next(_ history: [Progression.Exposure], _ c: Progression.Context? = nil) -> Progression.Suggestion {
        Progression.next(history: history, context: c ?? ctx())
    }

    // MARK: First time

    func testNoHistoryUsesThePlan() {
        let s = next([], ctx(planned: .init(loadKg: 40, reps: 8, sets: 3)))
        XCTAssertEqual(s.code, .start)
        XCTAssertEqual([s.loadKg, Double(s.reps), Double(s.sets)], [40, 8, 3])
        XCTAssertEqual(s.direction, .same)
        XCTAssertTrue(s.evidence.isEmpty)
    }

    func testNoHistoryNoPlanGivesDefaults() {
        let s = next([])
        XCTAssertEqual(s.code, .start)
        XCTAssertEqual(s.reps, 8)
        XCTAssertEqual(s.sets, 3)
    }

    // MARK: Going up

    func testAllHitAtRIR2AddsOneStep() {
        let s = next([ex(60, [5, 5, 5], target: 5, rir: [2, 2, 2])])
        XCTAssertEqual(s.code, .progress)
        XCTAssertEqual(s.direction, .up)
        XCTAssertEqual(s.loadKg, 62.5)
        XCTAssertEqual(s.reps, 5)
        XCTAssertEqual(s.principle, "progressive-overload/double-progression")
    }

    func testAllHitAtRIR3AddsOneStep() {
        XCTAssertEqual(next([ex(80, [8, 8, 8], target: 8, rir: [3, 3, 3])]).loadKg, 82.5)
    }

    func testRIR4OrMoreAddsTwoSteps() {
        let s = next([ex(100, [5, 5, 5], target: 5, rir: [4, 4, 5])])
        XCTAssertEqual(s.loadKg, 105)
        XCTAssertEqual(s.principle, "autoregulation/rir-gap")
    }

    func testTwoStepJumpIsCappedAtTenPercent() {
        // 2 × 2.5 on 40 kg would be 12.5%, so only one step.
        XCTAssertEqual(next([ex(40, [5, 5, 5], target: 5, rir: [4, 4, 4])]).loadKg, 42.5)
    }

    func testHitWithoutRIRAddsOneStepAndAsksForRIR() {
        let s = next([ex(60, [5, 5, 5], target: 5)])
        XCTAssertEqual(s.loadKg, 62.5)
        XCTAssertTrue(s.text.contains("reps in reserve"))
    }

    func testHitAtRIR1Repeats() {
        let s = next([ex(60, [5, 5, 5], target: 5, rir: [1, 1, 1])])
        XCTAssertEqual(s.code, .repeat)
        XCTAssertEqual(s.loadKg, 60)
        XCTAssertEqual(s.principle, "autoregulation/rir-target")
    }

    func testHitAtRIR0Repeats() {
        let s = next([ex(60, [5, 5, 5], target: 5, rir: [0, 0, 0])])
        XCTAssertEqual(s.code, .repeat)
        XCTAssertTrue(s.text.contains("nothing"))
    }

    func testLowestRIRDecides() {
        XCTAssertEqual(next([ex(60, [5, 5, 5], target: 5, rir: [3, 2, 1])]).code, .repeat)
    }

    func testEvidenceCitesLastSession() {
        XCTAssertEqual(next([ex(60, [5, 5, 5], target: 5, rir: [2, 2, 2], daysAgo: 3)]).evidence, ["h:bench:3"])
    }

    func testTextQuotesTheLastSets() {
        let s = next([ex(77.5, [5, 5, 5], target: 5, rir: [2, 2, 2])])
        XCTAssertTrue(s.text.contains("77.5 kg × 5, 5, 5 at RIR 2"), s.text)
        XCTAssertTrue(s.text.contains("Up 2.5 kg to 80 kg"), s.text)
    }

    // MARK: Double progression when a step is big

    func testBigDumbbellStepAddsARepFirst() {
        let s = next([ex(16, [10, 10, 10], target: 10, rir: [2, 2, 2])], ctx(step: 2))
        XCTAssertEqual(s.loadKg, 16)
        XCTAssertEqual(s.reps, 11)
        XCTAssertEqual(s.code, .progress)
        XCTAssertEqual(s.direction, .up)
    }

    func testTopOfRepRangeAddsLoadAndResetsReps() {
        let s = next([ex(16, [12, 12, 12], target: 12, rir: [2, 2, 2])], ctx(step: 2, planned: .init(loadKg: 16, reps: 10, sets: 3)))
        XCTAssertEqual(s.loadKg, 18)
        XCTAssertEqual(s.reps, 10)
    }

    func testRepsClimbOneAtATimeInsideTheRange() {
        let s = next([ex(16, [11, 11, 11], target: 11, rir: [2, 2, 2])], ctx(step: 2, planned: .init(loadKg: 16, reps: 10, sets: 3)))
        XCTAssertEqual(s.loadKg, 16)
        XCTAssertEqual(s.reps, 12)
    }

    func testBigStepWithLowRepsStillAddsLoad() {
        // A 2 kg step on 20 kg is 10%, but heavy low-rep work goes up in load.
        XCTAssertEqual(next([ex(20, [5, 5, 5], target: 5, rir: [2, 2, 2])], ctx(step: 2)).loadKg, 22)
    }

    func testPlannedRepsAreTheBase() {
        let s = next([ex(60, [8, 8, 8], target: 8, rir: [2, 2, 2])], ctx(planned: .init(loadKg: 60, reps: 6, sets: 4)))
        XCTAssertEqual(s.reps, 6)
        XCTAssertEqual(s.sets, 4)
    }

    // MARK: Bodyweight

    func testBodyweightAddsARep() {
        let s = next([ex(0, [12, 12], target: 12, rir: [2, 2])], ctx(bodyweight: true))
        XCTAssertEqual(s.loadKg, 0)
        XCTAssertEqual(s.reps, 13)
        XCTAssertEqual(s.principle, "progressive-overload/bodyweight-reps")
    }

    func testBodyweightRIR4AddsTwoReps() {
        XCTAssertEqual(next([ex(0, [10, 10], target: 10, rir: [4, 4])], ctx(bodyweight: true)).reps, 12)
    }

    func testBodyweightAtRepCapAsksForHarderVariation() {
        let s = next([ex(0, [20, 20], target: 20, rir: [3, 3])], ctx(bodyweight: true))
        XCTAssertEqual(s.code, .repeat)
        XCTAssertTrue(s.text.contains("harder variation"))
    }

    func testBodyweightTwoMissesLowersReps() {
        let s = next([ex(0, [10, 8], target: 12, daysAgo: 3), ex(0, [11, 9], target: 12, daysAgo: 7)], ctx(bodyweight: true))
        XCTAssertEqual(s.code, .reduce)
        XCTAssertEqual(s.reps, 10)
    }

    // MARK: Misses

    func testOneSmallMissRepeats() {
        let s = next([ex(80, [5, 5, 4], target: 5, rir: [1, 0, 0])])
        XCTAssertEqual(s.code, .repeat)
        XCTAssertEqual(s.loadKg, 80)
        XCTAssertEqual(s.principle, "progressive-overload/repeat-after-miss")
    }

    func testOneBigMissDropsOneStep() {
        let s = next([ex(80, [5, 3, 2], target: 5)])
        XCTAssertEqual(s.code, .reduce)
        XCTAssertEqual(s.loadKg, 77.5)
        XCTAssertEqual(s.principle, "autoregulation/large-shortfall")
    }

    func testSkippedSetCountsAsAMiss() {
        let s = next([ex(80, [5, 5, nil], target: 5)])
        XCTAssertNotEqual(s.direction, .up)
    }

    func testTwoMissesInARowDropAboutTenPercent() {
        let s = next([ex(100, [5, 4, 3], target: 5, daysAgo: 3), ex(100, [5, 4, 4], target: 5, daysAgo: 7)])
        XCTAssertEqual(s.code, .reduce)
        XCTAssertEqual(s.loadKg, 90)
        XCTAssertEqual(s.evidence, ["h:bench:3", "h:bench:7"])
    }

    func testStalledThreeWeeksStillResets() {
        let h = [ex(100, [5, 4, 3], target: 5, daysAgo: 7), ex(100, [5, 4, 3], target: 5, daysAgo: 14),
                 ex(100, [5, 4, 3], target: 5, daysAgo: 20), ex(97.5, [5, 5, 5], target: 5, daysAgo: 27)]
        let s = next(h)
        XCTAssertEqual(s.code, .reduce)
        XCTAssertEqual(s.loadKg, 90)
        XCTAssertEqual(s.evidence.count, 3)
    }

    func testFourMissesInARowDeload() {
        let h = (0..<4).map { ex(100, [5, 4, 3], target: 5, daysAgo: 3 + $0 * 4) }
        let s = next(h, ctx(planned: .init(loadKg: 100, reps: 5, sets: 4)))
        XCTAssertEqual(s.code, .deload)
        XCTAssertEqual(s.loadKg, 85)
        XCTAssertEqual(s.sets, 3)
    }

    func testMissAtALighterLoadDoesNotChain() {
        let s = next([ex(100, [5, 5, 4], target: 5, daysAgo: 3), ex(95, [5, 4, 4], target: 5, daysAgo: 7)])
        XCTAssertEqual(s.code, .repeat)
    }

    func testAHitBreaksTheMissChain() {
        let h = [ex(100, [5, 5, 4], target: 5, daysAgo: 3), ex(100, [5, 5, 5], target: 5, daysAgo: 7), ex(100, [5, 4, 4], target: 5, daysAgo: 10)]
        XCTAssertEqual(Progression.consecutiveMisses(h), 1)
        XCTAssertEqual(next(h).code, .repeat)
    }

    func testReductionLandsOnALoadStep() {
        // 87.5 × 0.9 = 78.75 → 77.5
        let s = next([ex(87.5, [5, 4, 3], target: 5, daysAgo: 3), ex(87.5, [5, 4, 3], target: 5, daysAgo: 7)])
        XCTAssertEqual(s.loadKg, 77.5)
    }

    func testReductionIsAtLeastOneStep() {
        // 10 × 0.9 = 9 rounds to 7.5 with 2.5 kg steps, still lighter.
        let s = next([ex(10, [10, 8], target: 10, daysAgo: 3), ex(10, [10, 8], target: 10, daysAgo: 7)])
        XCTAssertEqual(s.loadKg, 7.5)
    }

    // MARK: Breaks

    func testThreeWeekBreakComesBackLighter() {
        let s = next([ex(100, [5, 5, 5], target: 5, rir: [2, 2, 2], daysAgo: 22)])
        XCTAssertEqual(s.code, .reduce)
        XCTAssertEqual(s.loadKg, 90)
        XCTAssertEqual(s.principle, "detraining/return-after-break")
    }

    func testTwentyDaysIsNotABreak() {
        XCTAssertEqual(next([ex(100, [5, 5, 5], target: 5, rir: [2, 2, 2], daysAgo: 20)]).code, .progress)
    }

    func testBodyweightBreakLowersReps() {
        let s = next([ex(0, [15, 15], target: 15, daysAgo: 30)], ctx(bodyweight: true))
        XCTAssertEqual(s.reps, 12)
        XCTAssertEqual(s.loadKg, 0)
    }

    // MARK: Readiness and missed sessions

    func testShortSleepHoldsAnIncrease() {
        let s = next([ex(60, [5, 5, 5], target: 5, rir: [2, 2, 2])], ctx(flags: [.shortSleep]))
        XCTAssertEqual(s.code, .recovery)
        XCTAssertEqual(s.loadKg, 60)
        XCTAssertEqual(s.direction, .same)
        XCTAssertTrue(s.evidence.contains("r:today"))
        XCTAssertTrue(s.text.contains("under 6 hours of sleep"), s.text)
    }

    func testTwoFlagsHoldAndTakeASetOff() {
        let s = next([ex(60, [5, 5, 5], target: 5, rir: [2, 2, 2])], ctx(flags: [.shortSleep, .highRestingHeartRate]))
        XCTAssertEqual(s.sets, 2)
        XCTAssertEqual(s.direction, .down)
        XCTAssertEqual(s.loadKg, 60)
    }

    func testRecoveryNeverCutsARepeat() {
        let s = next([ex(60, [5, 5, 4], target: 5)], ctx(flags: [.lowHRV]))
        XCTAssertEqual(s.code, .repeat)
        XCTAssertEqual(s.sets, 3)
    }

    func testHardActivityHoldsLowerBody() {
        let s = next([ex(100, [5, 5, 5], target: 5, rir: [2, 2, 2])], ctx(lower: true, hard: "Run, 50 min, effort 8"))
        XCTAssertEqual(s.code, .recovery)
        XCTAssertEqual(s.loadKg, 100)
        XCTAssertTrue(s.evidence.contains("s:yesterday"))
    }

    func testHardActivityDoesNotHoldUpperBody() {
        XCTAssertEqual(next([ex(60, [5, 5, 5], target: 5, rir: [2, 2, 2])], ctx(hard: "Run, 50 min, effort 8")).code, .progress)
    }

    func testTwoMissedSessionsHoldAnIncrease() {
        let s = next([ex(60, [5, 5, 5], target: 5, rir: [2, 2, 2])], ctx(missed: 2))
        XCTAssertEqual(s.code, .repeat)
        XCTAssertEqual(s.loadKg, 60)
        XCTAssertEqual(s.principle, "consistency/rebuild-before-adding")
    }

    func testOneMissedSessionDoesNotHold() {
        XCTAssertEqual(next([ex(60, [5, 5, 5], target: 5, rir: [2, 2, 2])], ctx(missed: 1)).code, .progress)
    }

    // MARK: Pain

    func testPainRestrictionBlocksAnyIncrease() {
        let s = next([ex(16, [10, 10, 10], target: 10, rir: [3, 3, 3])], ctx(step: 2, pain: true))
        XCTAssertEqual(s.code, .avoidDiscomfort)
        XCTAssertEqual(s.loadKg, 16)
        XCTAssertNotEqual(s.direction, .up)
    }

    func testPainTakesTheLowerOfPlanAndLast() {
        let s = next([ex(16, [10, 10, 10], target: 10)], ctx(step: 2, planned: .init(loadKg: 14, reps: 10, sets: 3), pain: true))
        XCTAssertEqual(s.loadKg, 14)
        XCTAssertEqual(s.direction, .down)
    }

    func testPainBeatsABreak() {
        XCTAssertEqual(next([ex(60, [5, 5, 5], target: 5, daysAgo: 40)], ctx(pain: true)).code, .avoidDiscomfort)
    }

    // MARK: Helpers

    func testRoundDown() {
        XCTAssertEqual(Progression.roundDown(78.75, step: 2.5, below: 87.5), 77.5)
        XCTAssertEqual(Progression.roundDown(99, step: 2.5, below: 100), 97.5)
        XCTAssertEqual(Progression.roundDown(1, step: 2.5, below: 2.5), 0)
    }

    func testBaseTargetIsTheMostCommonRecentTarget() {
        XCTAssertEqual(Progression.baseTarget([ex(60, [6], target: 6), ex(60, [5], target: 5), ex(60, [5], target: 5)]), 5)
        XCTAssertEqual(Progression.baseTarget([]), 8)
    }

    func testNoHistoryHasNoMisses() {
        XCTAssertEqual(Progression.consecutiveMisses([]), 0)
    }

    func testDescribeShowsSkippedSets() {
        XCTAssertEqual(Progression.describe(ex(80, [5, 5, nil], target: 5, rir: [2, 1, nil])), "80 kg × 5, 5, – at RIR 1")
    }

    func testSameInputSameAnswer() {
        let h = [ex(100, [5, 4, 3], target: 5, daysAgo: 7), ex(97.5, [5, 5, 5], target: 5, rir: [2, 2, 2], daysAgo: 14)]
        XCTAssertEqual(next(h), next(h))
    }

    func testTargetFormat() {
        XCTAssertEqual(next([ex(60, [5, 5, 5], target: 5, rir: [2, 2, 2])]).target, "3 × 62.5 kg × 5")
    }

    func testEveryCodeHasARawValueForChangeRecords() {
        XCTAssertEqual(Progression.Code.avoidDiscomfort.rawValue, "avoid_discomfort")
        XCTAssertEqual(Progression.Code.allCases.count, 7)
    }
}

/// The journal reader on real SwiftData fixtures.
@MainActor
final class ProgressionAdvisorTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext { container.mainContext }
    private let now = ISO8601DateFormatter().date(from: "2026-12-09T12:00:00Z")!

    override func setUp() async throws {
        let schema = Schema(JournalSchema.models)
        container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
    }

    private func advisor(_ recovery: RecoverySnapshot? = nil) -> ProgressionAdvisor {
        ProgressionAdvisor(context: context, now: now, recovery: recovery)
    }

    private func exercise(_ key: String) throws -> Exercise {
        try XCTUnwrap(try context.fetch(FetchDescriptor<Exercise>(predicate: #Predicate { $0.key == key })).first)
    }

    func testBenchClimbingGoesUp() throws {
        CoachScenarioCatalog.benchEightWeeks(ScenarioFixture(context: context, now: now))
        let s = advisor().suggestion(for: try exercise("barbell_bench_press"), planned: nil)
        XCTAssertEqual(s.code, .progress)
        XCTAssertEqual(s.loadKg, 80)
        XCTAssertEqual(s.reps, 5)
        XCTAssertTrue(s.evidence.first?.hasPrefix("h:barbell_bench_press:") ?? false)
    }

    func testStalledSquatResets() throws {
        CoachScenarioCatalog.stalledSquat(ScenarioFixture(context: context, now: now))
        let s = advisor().suggestion(for: try exercise("barbell_back_squat"), planned: nil)
        XCTAssertEqual(s.code, .reduce)
        XCTAssertEqual(s.loadKg, 90)
        XCTAssertEqual(s.evidence.count, 3)
    }

    func testPainRestrictionIsRead() throws {
        CoachScenarioCatalog.benchEightWeeks(ScenarioFixture(context: context, now: now))
        context.insert(Restriction(exerciseKey: "barbell_bench_press", startDate: now))
        try context.save()
        let s = advisor().suggestion(for: try exercise("barbell_bench_press"), planned: nil)
        XCTAssertEqual(s.code, .avoidDiscomfort)
        XCTAssertEqual(s.loadKg, 77.5)
    }

    func testMissedSessionsAreCounted() throws {
        CoachScenarioCatalog.missesFridays(ScenarioFixture(context: context, now: now))
        let squat = try exercise("barbell_back_squat")
        let lastDone = advisor().exposures(of: squat.key).first?.date
        XCTAssertEqual(advisor().inputs(for: squat, planned: nil, lastDone: lastDone).missedSince, 2)
        XCTAssertEqual(advisor().suggestion(for: squat, planned: nil).code, .repeat)
    }

    func testRecoveryFlagsReachTheRules() throws {
        CoachScenarioCatalog.benchEightWeeks(ScenarioFixture(context: context, now: now))
        let s = advisor(RecoverySnapshot(sleepHours: 5)).suggestion(for: try exercise("barbell_bench_press"), planned: nil)
        XCTAssertEqual(s.code, .recovery)
        XCTAssertEqual(s.loadKg, 77.5)
    }

    func testDumbbellStepComesFromEquipment() throws {
        let f = ScenarioFixture(context: context, now: now)
        f.base()
        f.session(f.daysAgo(3), "Upper", [.init(key: "db_shoulder_press", sets: ScenarioFixture.sets(16, [10, 10, 10], target: 10))])
        f.save()
        let s = advisor().suggestion(for: try exercise("db_shoulder_press"), planned: nil)
        XCTAssertEqual(s.loadKg, 16, "2 kg on 16 kg is a big step: reps first")
        XCTAssertEqual(s.reps, 11)
    }

    func testOnlyStrengthEntriesGetSuggestions() throws {
        let f = ScenarioFixture(context: context, now: now)
        f.base()
        let session = f.session(f.today, "Upper", [.init(key: "barbell_bench_press", sets: ScenarioFixture.sets(60, [5, 5, 5], target: 5))], status: .planned)
        f.save()
        let entry = try XCTUnwrap(session.orderedEntries.first)
        XCTAssertNotNil(advisor().suggestion(for: entry))
        entry.blockRaw = SessionBlock.postWorkout.rawValue
        XCTAssertNil(advisor().suggestion(for: entry))
    }

    func testTodaysOwnSessionIsNotHistory() throws {
        let f = ScenarioFixture(context: context, now: now)
        f.base()
        f.session(f.daysAgo(4), "Upper", [.init(key: "barbell_bench_press", sets: ScenarioFixture.sets(60, [5, 5, 5], target: 5))])
        let today = f.session(f.today, "Upper", [.init(key: "barbell_bench_press", sets: ScenarioFixture.sets(62.5, [5, 5, 5], target: 5))], status: .planned)
        f.save()
        let s = try XCTUnwrap(advisor().suggestion(for: try XCTUnwrap(today.orderedEntries.first)))
        XCTAssertEqual(s.loadKg, 62.5)
        XCTAssertEqual(s.evidence.count, 1)
    }
}
