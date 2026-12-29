import XCTest
@testable import FitMe

final class PlanCardTests: XCTestCase {
    private func spec(cardioSeconds: Int?) -> WeekSessionSpec {
        func lift(_ key: String, _ kg: Double) -> WorkoutItem {
            .init(exerciseKey: key, sets: [.init(loadKg: kg, reps: 8), .init(loadKg: kg, reps: 8)], restSeconds: 90, block: .main)
        }
        let cardio = cardioSeconds.map {
            [WorkoutItem(exerciseKey: "stationary_bike", sets: [.init(loadKg: 0, reps: 0, seconds: $0)], block: .cardio)]
        } ?? []
        return WeekSessionSpec(
            weekStart: .now, phase: "accumulate", focus: "",
            session: .init(date: "2026-12-30", title: "Lower A", summary: "", durationMin: 75,
                           items: [lift("barbell_back_squat", 55), lift("barbell_rdl", 42.5), lift("leg_extension", 40)] + cardio),
            lastLoads: ["barbell_back_squat": 55, "barbell_rdl": 40])
    }

    func testCardsSavedInTheOldFormatStillOpen() throws {
        let old = #"{"date":"2026-12-10","title":"A","summary":"","duration_min":45,"pre_workout":[{"key":"arm_circle","rounds":2,"seconds":30,"rest_seconds":0,"note":"Easy"}],"exercises":[{"key":"barbell_rdl","rest_seconds":90,"warm_up":[{"load_kg":20,"reps":8}],"working":[{"load_kg":40,"reps":8},{"load_kg":40,"reps":8}]}]}"#
        let w = try JSONDecoder().decode(PlannedWorkout.self, from: Data(old.utf8))
        XCTAssertEqual(w.durationMin, 45)
        XCTAssertEqual(w.items.map(\.block), [.preWorkout, .main])
        XCTAssertEqual(w.items[0].seconds, 60)
        XCTAssertEqual(w.lifts[0].warmUps.map(\.loadKg), [20])
        XCTAssertEqual(w.lifts[0].working.count, 2)
        XCTAssertEqual(try JSONDecoder().decode(PlannedWorkout.self, from: JSONEncoder().encode(w)), w)
    }

    func testOnlyLiftsGoingUpAreShown() {
        let ups = spec(cardioSeconds: nil).increases
        XCTAssertEqual(ups.map(\.key), ["barbell_rdl"])
        XCTAssertEqual(ups.first?.from, 40)
        XCTAssertEqual(ups.first?.to, 42.5)
    }

    func testHeadingSaysWhichWeek() {
        let week = [spec(cardioSeconds: nil), spec(cardioSeconds: nil)]   // both on Wed 30 December
        func heading(_ today: String) -> String { WeekSessionSpec.weekHeading(week, now: JournalCalendar.parseDay(today)!) }
        XCTAssertEqual(heading("2026-12-29"), "This week · 2 workouts")
        XCTAssertEqual(heading("2026-12-26"), "Next week · 2 workouts")
        XCTAssertEqual(heading("2026-12-10"), "2 workouts")
    }

    func testLengthLineNamesTheCardioOrSaysThereIsNone() {
        XCTAssertEqual(spec(cardioSeconds: 900).lengthLine, "75 min with 15 min cardio")
        XCTAssertEqual(spec(cardioSeconds: nil).lengthLine, "75 min, no cardio")
    }
}
