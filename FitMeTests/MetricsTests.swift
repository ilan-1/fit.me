import XCTest
@testable import FitMe

final class MetricsTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_765_000_000)

    private func sample(_ key: String = "press", load: Double, reps: Int, type: SetType = .working,
                        status: SetStatus = .done, perSide: Bool = false, bodyweight: Bool = false,
                        date: Date? = nil) -> Metrics.SetSample {
        Metrics.SetSample(exerciseKey: key, date: date ?? day, setType: type, status: status,
                          loadKg: load, reps: reps, isPerSide: perSide, isBodyweight: bodyweight)
    }

    func testEpley() {
        XCTAssertEqual(Metrics.epley(loadKg: 10, reps: 8)!, 12.667, accuracy: 0.001)
        XCTAssertEqual(Metrics.epley(loadKg: 100, reps: 1)!, 103.333, accuracy: 0.001)
        XCTAssertNil(Metrics.epley(loadKg: 50, reps: 13), "Only sets of 12 reps or fewer")
        XCTAssertNil(Metrics.epley(loadKg: 50, reps: 0))
    }

    func testSetsByMuscleCountWorkingSetsOfStrengthOnly() {
        let sets = Metrics.setsByMuscle([
            sample(load: 20, reps: 10), sample(load: 20, reps: 10),
            sample(load: 10, reps: 10, type: .warmUp),
            sample("row", load: 30, reps: 10),
            sample("stretch", load: 0, reps: 1),
        ]) { key in ["press": .shoulders, "row": .back][key] }
        XCTAssertEqual(sets, [.shoulders: 2, .back: 1])
    }

    func testE1RMTrendKeepsTheBestSetEachWeek() {
        let cal = JournalCalendar.calendar
        let nextWeek = cal.date(byAdding: .day, value: 7, to: day)!
        let trend = Metrics.e1RMTrend([
            sample(load: 60, reps: 5), sample(load: 65, reps: 3),
            sample(load: 70, reps: 5, date: nextWeek),
        ], exerciseKey: "press", calendar: cal)
        XCTAssertEqual(trend.count, 2)
        XCTAssertEqual(trend[0].kg, 71.5, accuracy: 0.01, "65 × 3 (71.5) beats 60 × 5 (70)")
        XCTAssertEqual(trend[1].kg, 81.667, accuracy: 0.01)
    }

    func testVolumeSkipsWarmUpsAndSkippedSets() {
        let v = Metrics.volume([
            sample(load: 20, reps: 10),
            sample(load: 10, reps: 10, type: .warmUp),
            sample(load: 20, reps: 10, status: .skipped),
            sample("split", load: 10, reps: 8, perSide: true),
            sample("pushup", load: 0, reps: 12, bodyweight: true),
        ])
        XCTAssertEqual(v.kg, 200 + 160)
        XCTAssertEqual(v.bodyweightReps, 12)
    }

    func testNewRecordNeedsHistoryAndMustBeatIt() {
        let history = [sample(load: 16, reps: 8, date: day.addingTimeInterval(-86_400 * 7))]
        let today = [sample(load: 16, reps: 10), sample(load: 16, reps: 9)]
        let records = Metrics.newRecords(history: history, new: today)
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.reps, 10)

        XCTAssertTrue(Metrics.newRecords(history: [], new: today).isEmpty, "A first session is not a record")
        XCTAssertTrue(Metrics.newRecords(history: today, new: history).isEmpty)
    }

    func testBodyweightRecordsUseReps() {
        let history = [sample("pushup", load: 0, reps: 12, bodyweight: true)]
        let today = [sample("pushup", load: 0, reps: 14, bodyweight: true)]
        XCTAssertEqual(Metrics.newRecords(history: history, new: today).first?.value, 14)
    }

    func testGoalProgress() {
        let sets = [
            sample(load: 20, reps: 7),
            sample(load: 20, reps: 8),
            sample(load: 18, reps: 10),
            sample(load: 20, reps: 12, type: .warmUp),
        ]
        XCTAssertEqual(Metrics.goalProgress(sets, exerciseKey: "press", targetLoadKg: 20, targetReps: 10), 8)
    }

    func testAdherence() {
        let sets = [
            sample(load: 20, reps: 10),
            sample(load: 20, reps: 10, status: .skipped),
            sample(load: 10, reps: 10, type: .warmUp, status: .skipped),
        ]
        XCTAssertEqual(Metrics.adherence(sets)!, 0.5, accuracy: 0.0001)
    }

    func testStreak() {
        XCTAssertEqual(Metrics.streak(sessionsDonePerWeek: [3, 3, 2, 3, 3, 1], weeklyTarget: 3), 2,
                       "Current week in progress doesn't break it")
        XCTAssertEqual(Metrics.streak(sessionsDonePerWeek: [3, 3, 4], weeklyTarget: 3), 3)
        XCTAssertEqual(Metrics.streak(sessionsDonePerWeek: [3, 0, 0], weeklyTarget: 3), 0)
        XCTAssertEqual(Metrics.streak(sessionsDonePerWeek: [], weeklyTarget: 3), 0)
    }

    func testWeeklyLoad() {
        let cal = Calendar.current
        let now = cal.startOfDay(for: day).addingTimeInterval(12 * 3600)
        let samples = (0..<28).map { back in
            Metrics.LoadSample(date: cal.date(byAdding: .day, value: -back, to: cal.startOfDay(for: now))!,
                               minutes: 10, effort: back < 7 ? 2 : 1)
        }
        let load = Metrics.weeklyLoad(samples, now: now, calendar: cal)
        XCTAssertEqual(load.last7Days, 140)
        XCTAssertEqual(load.weeklyAverage28, (140 + 210) / 4)
    }

    func testRecoveryFlags() {
        XCTAssertEqual(
            Metrics.recoveryFlags(sleepHours: 5.5, restingHR: 60, restingHRBaseline: 55, hrv: 40, hrvBaseline: 50),
            [.shortSleep, .highRestingHeartRate, .lowHRV]
        )
        XCTAssertEqual(
            Metrics.recoveryFlags(sleepHours: 7, restingHR: 59, restingHRBaseline: 55, hrv: 46, hrvBaseline: 50), []
        )
        XCTAssertEqual(
            Metrics.recoveryFlags(sleepHours: nil, restingHR: 70, restingHRBaseline: nil, hrv: nil, hrvBaseline: nil), [],
            "Missing data is unknown, never a flag"
        )
    }

    func testSleepIntervalsMergeAcrossSources() {
        let t = day
        let intervals = [
            DateInterval(start: t, duration: 3600 * 4),
            DateInterval(start: t.addingTimeInterval(3600 * 3), duration: 3600 * 3),
            DateInterval(start: t.addingTimeInterval(3600 * 8), duration: 1800),
        ]
        XCTAssertEqual(HealthService.mergedDuration(intervals), 3600 * 6.5)
    }

    func testLoadFormatting() {
        XCTAssertEqual(Load.kg(20), "20 kg")
        XCTAssertEqual(Load.kg(32.5), "32.5 kg")
        XCTAssertEqual(Load.set(0, 12), "12 reps")
        XCTAssertEqual(Load.set(16, 10), "16 kg × 10")
    }
}
