import XCTest
@testable import FitMe

final class PlanCardTests: XCTestCase {
    private func spec(cardioSeconds: Int?) -> WeekSessionSpec {
        func lift(_ key: String, _ kg: Double) -> PlanProposal.ExercisePart {
            .init(key: key, restSeconds: 90, warmUp: [], working: [.init(loadKg: kg, reps: 8), .init(loadKg: kg, reps: 8)])
        }
        let cardio = cardioSeconds.map {
            [PlanProposal.ActivityPart(key: "stationary_bike", rounds: 1, reps: nil, seconds: $0, restSeconds: 0, note: "")]
        } ?? []
        return WeekSessionSpec(
            weekStart: .now, phase: "accumulate", focus: "",
            session: .init(date: "2026-12-30", title: "Lower A", summary: "", durationMin: 75, preWorkout: [],
                           exercises: [lift("barbell_back_squat", 55), lift("barbell_rdl", 42.5), lift("leg_extension", 40)],
                           cardio: cardio, postWorkout: []),
            lastLoads: ["barbell_back_squat": 55, "barbell_rdl": 40])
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

    func testLengthLineNamesCardioOnlyWhenPlanned() {
        XCTAssertEqual(spec(cardioSeconds: 900).lengthLine, "75 min with 15 min cardio")
        XCTAssertEqual(spec(cardioSeconds: nil).lengthLine, "75 min")
    }
}
