import SwiftData
import XCTest
@testable import FitMe

/// Missed workouts: when Home asks to re-plan, what the review shows, and what a re-plan may not do.
@MainActor
final class CoachMissedTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext { container.mainContext }
    /// Thursday 10 December 2026, 17:00 in India: Upper done on Monday, Lower missed on Wednesday, Full body on Friday.
    private let now = ISO8601DateFormatter().date(from: "2026-12-10T11:30:00Z")!
    private var journal: Journal { Journal(context: context, now: { self.now }) }
    private var actions: ProposalActions { ProposalActions(context: context, now: { self.now }) }

    override func setUp() async throws {
        let schema = Schema(JournalSchema.models)
        container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        CoachScenarioCatalog.missedLegDay(ScenarioFixture(context: context, now: now))
    }

    private func tools() -> CoachWeekTools {
        CoachWeekTools(context: context, health: nil, now: { self.now }, ledger: TurnLedger(), turnID: UUID(), applyMode: .askFirst)
    }

    private func review(_ t: CoachWeekTools) async -> JSONValue {
        let out = await t.review(restOfWeek: true)
        t.ledger.add(out.jsonText)
        return out
    }

    private func workout(_ day: String, _ title: String, _ key: String, _ load: Double, replaces: [String] = [], code: String = "time") -> JSONValue {
        let reason: JSONValue = ["code": .string(code), "text": "Makes up for the missed day.", "evidence": ["w:2026-12-07"], "principle": "schedule"]
        let sets: JSONValue = ["count": 3, "load_kg": .number(load), "reps": 10, "seconds": .null, "warm_up": false]
        let exercise: JSONValue = ["key": .string(key), "part": "main", "rest_seconds": 120, "note": .null, "sets": [sets], "reason": reason]
        return ["date": .string(day), "routine": .null, "replaces": .array(replaces.map { .string($0) }), "title": .string(title), "summary": "",
                "minutes": .null, "no_cardio": false, "reason": reason, "exercises": [exercise]]
    }

    private func plan(_ t: CoachWeekTools, _ sessions: [JSONValue]) throws -> JSONValue {
        try t.propose(["summary": "Rest of the week", "block_phase": "accumulate", "focus": "Keep climbing.", "sessions": .array(sessions)])
    }

    func testHomeAsksUntilTheWeekIsPlannedAgain() async throws {
        XCTAssertEqual(journal.missedToReplan().map(\.title), ["Lower"])
        let week = TrainingWeek(startDate: JournalCalendar.weekStart(for: now), focus: "Old plan")
        week.plannedAt = JournalCalendar.parseDay("2026-12-07")
        context.insert(week)
        XCTAssertEqual(journal.missedToReplan().count, 1, "planned before it was missed")
        XCTAssertEqual(CoachRequest.replan(journal.missedToReplan()), "I missed Lower on Wednesday. Re-plan the rest of my week.")

        let t = tools()
        _ = await review(t)
        let result = try plan(t, [workout("2026-12-10", "Lower", "goblet_squat", 20, replaces: ["s:2026-12-09"]),
                                  workout("2026-12-12", "Full body", "goblet_squat", 20, replaces: ["s:2026-12-11"])])
        XCTAssertEqual(result["accepted"]?.arrayValue?.count, 2, result.jsonText)
        let p = try XCTUnwrap(actions.proposals(turn: t.turnID).last)
        XCTAssertEqual(journal.missedToReplan().count, 1, "nothing changes before Apply")
        actions.apply(p, ids: nil)
        XCTAssertTrue(journal.missedToReplan().isEmpty)
        XCTAssertEqual(journal.gymThisWeek().map(\.title), ["Upper", "Lower", "Full body"], "each workout once")
        XCTAssertTrue(actions.undo(p, change: p.changes[0].id))
        XCTAssertTrue(journal.gymThisWeek().contains { $0.title == "Lower" && $0.isMissed(on: now) })
    }

    func testTheReviewShowsTheDaysLeft() async throws {
        let s = try journal.planWorkout(title: "Arms", on: JournalCalendar.parseDay("2026-12-12")!, minutes: 30, items: [
            .init(exerciseKey: "db_lateral_raise", sets: [.init(loadKg: 8, reps: 12)], block: .main)])
        XCTAssertTrue(journal.isUsersOwn(s))
        let reviewed = await review(tools())
        let week = try XCTUnwrap(reviewed["plan_week"])
        XCTAssertEqual(week["start"]?.stringValue, "2026-12-07")
        XCTAssertEqual(week["dates"]?.arrayValue?.count, 4, "Thursday to Sunday")
        XCTAssertEqual(week["gym_days_left"]?.doubleValue, 1, "3 days, less Monday's and the user's own")
        let planned = week["already_planned"]?.jsonText ?? ""
        XCTAssertTrue(planned.contains("Lower (missed)"), planned)
        XCTAssertTrue(planned.contains("Arms (planned by the user)"), planned)
        XCTAssertTrue(planned.contains("Full body (planned)"), planned)
    }

    func testTheSameMusclesAreNeverPlannedTwoDaysInARow() async throws {
        let t = tools()
        _ = await review(t)
        let beside = try plan(t, [workout("2026-12-10", "Lower", "goblet_squat", 20, replaces: ["s:2026-12-09"])])
        XCTAssertTrue(beside.jsonText.contains("two days in a row (Full body"), beside.jsonText)
        let asked = try plan(t, [workout("2026-12-10", "Lower", "goblet_squat", 20, replaces: ["s:2026-12-09"], code: "preference")])
        XCTAssertEqual(asked["accepted"]?.arrayValue?.count, 1, "fine when the user chose the day: \(asked.jsonText)")
    }

    func testAMovedOrAddedWorkoutIsLeftAlone() async throws {
        let full = try XCTUnwrap(journal.gymThisWeek().first { $0.title == "Full body" })
        XCTAssertFalse(journal.isUsersOwn(full))
        XCTAssertNotNil(journal.moveSession(full, to: JournalCalendar.parseDay("2026-12-12")!, actor: .user))
        XCTAssertTrue(journal.isUsersOwn(full))
        let t = tools()
        _ = await review(t)
        for replaces in [["s:2026-12-12"], []] {
            let out = try plan(t, [workout("2026-12-12", "Lower", "goblet_squat", 20, replaces: replaces)])
            XCTAssertTrue(out.jsonText.contains("themselves"), out.jsonText)
        }
    }

    func testARePlanDoesntCram() async throws {
        let t = tools()
        _ = await review(t)
        XCTAssertThrowsError(try plan(t, ["2026-12-10", "2026-12-12", "2026-12-13"].map { workout($0, "Shoulders", "db_lateral_raise", 8) })) {
            XCTAssertTrue(($0 as? ToolInputError)?.message.contains("5 gym days") ?? false, "\($0)")
        }
    }
}
