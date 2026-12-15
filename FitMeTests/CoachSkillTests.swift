import SwiftData
import XCTest
@testable import FitMe

/// Step 5: skills, the layered prompt, load_skill, plan tools only when useful, replay of
/// skill outputs, and calibration of tool output sizes against history length.
@MainActor
final class CoachSkillTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext { container.mainContext }
    /// A fixed Wednesday noon, so week maths is stable.
    private let now = ISO8601DateFormatter().date(from: "2026-12-09T12:00:00Z")!

    override func setUp() async throws {
        let schema = Schema(JournalSchema.models)
        container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
    }

    private func fixture() -> ScenarioFixture { ScenarioFixture(context: context, now: now) }
    private func read() -> CoachReadTools { CoachReadTools(context: context, health: FixedHealth(recovery: RecoverySnapshot()), now: { self.now }) }

    // MARK: Skills and prompt

    func testSkillsAreWellFormed() {
        let names = CoachSkillLibrary.skills.map(\.name)
        XCTAssertEqual(Set(names).count, names.count)
        XCTAssertGreaterThanOrEqual(names.count, 8)
        for s in CoachSkillLibrary.skills {
            XCTAssertNotNil(s.name.range(of: #"^[a-z]+(-[a-z]+)*$"#, options: .regularExpression), s.name)
            XCTAssertLessThanOrEqual(s.description.count, 110, s.name)
            XCTAssertTrue(s.body.contains("Principle names"), s.name)
            XCTAssertTrue(s.body.contains("Sources"), s.name)
            // About 4 characters a token: each skill stays under about 700 tokens.
            XCTAssertLessThan(s.text.count, 2_800, s.name)
        }
    }

    func testPromptHasLayersAndSkillIndex() {
        let text = CoachAgentPrompt.instructions(mode: .chat, tone: .direct)
        for s in CoachSkillLibrary.skills { XCTAssertTrue(text.contains("- \(s.name): "), s.name) }
        XCTAssertTrue(text.contains("Mode: chat"))
        XCTAssertTrue(text.contains(CoachTone.direct.promptLine.trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertEqual(CoachAgentPrompt.version, "agent-v10")
        // Stable across calls, so prompt caching hits.
        XCTAssertEqual(text, CoachAgentPrompt.instructions(mode: .chat, tone: .direct))
    }

    func testLoadSkill() async throws {
        let tool = try XCTUnwrap(read().tools.first { $0.spec.name == "load_skill" })
        let out = try await tool.run(ToolCall(callID: "c", name: "load_skill", arguments: #"{"name":"nutrition"}"#))
        XCTAssertTrue(out.contains("1.6-2.2 g"), out)
        do {
            _ = try await tool.run(ToolCall(callID: "c", name: "load_skill", arguments: #"{"name":"keto"}"#))
            XCTFail("unknown skill should throw")
        } catch is ToolInputError {}
    }

    func testProfileCarriesBodyMass() {
        fixture().base()
        let tools = CoachReadTools(context: context, health: FixedHealth(recovery: RecoverySnapshot(bodyMassKg: 80.4)), now: { self.now })
        XCTAssertEqual(tools.profile()["body_mass_kg"]?.doubleValue, 80.4)
    }

    // MARK: Plan tools only when useful

    func testPlanToolsOfferedOnlyWithAChangeableSession() async throws {
        let f = fixture()
        f.base()
        f.session(f.daysAgo(2), "Upper", [.init(key: "barbell_bench_press", sets: ScenarioFixture.sets(60, [5, 5, 5], target: 5))])
        f.save()
        let plan = { CoachPlanTools(context: self.context, now: { self.now }, ledger: TurnLedger(), turnID: UUID()) }
        XCTAssertFalse(plan().hasChangeableSession)

        let model = ScriptedModel([ScriptedModel.text("Fine.")])
        let agent = CoachAgent(context: context, model: model, health: FixedHealth(recovery: RecoverySnapshot()), legacyChatURL: nil)
        agent.now = { self.now }
        await agent.send("How was my week?", recovery: RecoverySnapshot())
        XCTAssertFalse(model.requests[0].tools.contains("propose_plan_changes"))
        XCTAssertTrue(model.requests[0].tools.contains("load_skill"))

        let far = JournalCalendar.calendar.date(byAdding: .day, value: CoachPlanTools.horizonDays + 2, to: f.today)!
        f.session(far, "Upper", [.init(key: "barbell_bench_press", sets: ScenarioFixture.sets(60, [5, 5, 5], target: 5))], status: .planned)
        f.save()
        XCTAssertFalse(plan().hasChangeableSession, "beyond the horizon")

        let soon = JournalCalendar.calendar.date(byAdding: .day, value: 2, to: f.today)!
        f.session(soon, "Upper", [.init(key: "barbell_bench_press", sets: ScenarioFixture.sets(60, [5, 5, 5], target: 5))], status: .planned)
        f.save()
        XCTAssertTrue(plan().hasChangeableSession)
        let model2 = ScriptedModel([ScriptedModel.text("Fine.")])
        let agent2 = CoachAgent(context: context, model: model2, health: FixedHealth(recovery: RecoverySnapshot()), legacyChatURL: nil)
        agent2.now = { self.now }
        await agent2.send("Should I go heavier on Friday?", recovery: RecoverySnapshot())
        XCTAssertTrue(model2.requests[0].tools.contains("propose_plan_changes"))
        XCTAssertTrue(model2.requests[0].tools.contains("get_next_targets"))
    }

    // MARK: Readiness

    /// Yesterday's hard run reaches the model twice: the engine holds the squat, and the now
    /// block names the run (step 5 live run: the model raised the squat without seeing it).
    func testHardRunYesterdayHoldsSquatAndShowsInNowBlock() throws {
        let s = try XCTUnwrap(CoachScenarioCatalog.recovery.first { $0.id == "recovery-hard-run-before-legs" })
        for hour in [9, 14, 20] {
            try setUp2()
            let local = JournalCalendar.calendar.date(bySettingHour: hour, minute: 0, second: 0, of: now)!
            s.seed(ScenarioFixture(context: context, now: local))
            let tools = CoachPlanTools(context: context, now: { local }, ledger: TurnLedger(), turnID: UUID())
            let ref = "s:" + CoachReadTools.ymd.string(from: JournalCalendar.calendar.startOfDay(for: local))
            let out = try tools.nextTargets(["session": .string(ref)])
            let squat = try XCTUnwrap(out["lifts"]?.arrayValue?.first { $0["exercise_key"]?.stringValue == "barbell_back_squat" }, out.jsonText)
            XCTAssertEqual(squat["suggested"]?["code"]?.stringValue, "recovery", "at \(hour):00 \(squat.jsonText)")
            XCTAssertNotEqual(squat["suggested"]?["direction"]?.stringValue, "up", "at \(hour):00")
            let block = CoachAgentPrompt.nowBlock(context: context, now: local, painReports: []).jsonText
            XCTAssertTrue(block.contains("Readiness: hard Running 60 min, effort 8"), block)
        }
    }

    private func setUp2() throws {
        let schema = Schema(JournalSchema.models)
        container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
    }

    func testRecoveryFlagsShowInNowBlock() {
        fixture().base()
        let block = CoachAgentPrompt.nowBlock(context: context, now: now, painReports: [],
                                              recovery: RecoverySnapshot(sleepHours: 5, restingHR: 63, restingHRBaseline: 55)).jsonText
        XCTAssertTrue(block.contains("Readiness: recovery flags today"), block)
    }

    // MARK: Replay

    func testEarlierSkillOutputsAreLeftOutOfReplay() {
        let store = CoachThreadStore(context: context)
        let turn = UUID()
        store.append([
            ResponseItem.user("How much protein?"),
            ["type": "function_call", "call_id": "s1", "name": "load_skill", "arguments": #"{"name":"nutrition"}"#],
            ["type": "function_call_output", "call_id": "s1", "output": .string(CoachSkills.all["nutrition"]!)],
            ["type": "function_call", "call_id": "p1", "name": "get_profile", "arguments": "{}"],
            ["type": "function_call_output", "call_id": "p1", "output": #"{"ref":"profile"}"#],
            ResponseItem.assistant("About 130-175 g a day."),
        ], turnID: turn)
        let replay = store.replay()
        let outputs = replay.filter { $0["type"]?.stringValue == "function_call_output" }
        XCTAssertEqual(outputs.first { $0["call_id"]?.stringValue == "s1" }?["output"]?.stringValue, CoachThreadStore.omittedSkill)
        XCTAssertEqual(outputs.first { $0["call_id"]?.stringValue == "p1" }?["output"]?.stringValue, #"{"ref":"profile"}"#,
                       "recent ordinary outputs stay whole")
    }

    // MARK: Calibration

    /// Tool output sizes for 4, 12, 26 and 52 weeks of history (three sessions a week, about
    /// seven lifts). Prints FITME-CALIBRATION lines for the token study and keeps each output
    /// under about 3,000 tokens even for a full year.
    func testToolOutputSizesStayBoundedWithHistoryLength() async throws {
        CoachScenarioCatalog.fullYear(fixture())
        let tools = read()
        func size(_ name: String, _ args: String) async throws -> Int {
            let tool = try XCTUnwrap(tools.tools.first { $0.spec.name == name })
            return try await tool.run(ToolCall(callID: "c", name: name, arguments: args)).count
        }
        let from62 = CoachReadTools.ymd.string(from: fixture().daysAgo(60))
        let to = CoachReadTools.ymd.string(from: fixture().today)
        var rows: [String] = []
        for weeks in [4, 12, 26, 52] {
            let history = try await size("get_exercise_history", #"{"exercise_key":"barbell_bench_press","weeks":\#(weeks)}"#)
            let e1rm = try await size("compute_progress", #"{"metric":"e1rm","exercise_key":"barbell_bench_press","muscle":null,"weeks":\#(weeks)}"#)
            let consistency = try await size("get_consistency", #"{"weeks":\#(weeks)}"#)
            rows.append("weeks=\(weeks) history=\(history) e1rm=\(e1rm) consistency=\(consistency)")
            for (name, n) in [("get_exercise_history", history), ("compute_progress", e1rm), ("get_consistency", consistency)] {
                XCTAssertLessThan(n, 12_000, "\(name) at \(weeks) weeks: \(n) chars")
            }
        }
        let yearTool = try XCTUnwrap(tools.tools.first { $0.spec.name == "get_exercise_history" })
        let yearText = try await yearTool.run(ToolCall(callID: "c", name: "get_exercise_history",
                                                       arguments: #"{"exercise_key":"barbell_bench_press","weeks":52}"#))
        let year = try XCTUnwrap(JSONValue.parse(yearText)?["sessions"]?.arrayValue)
        XCTAssertNotNil(year.first?["sets"], "newest sessions list their sets")
        XCTAssertNil(year.last?["sets"], "older sessions are condensed")
        XCTAssertNotNil(year.last?["top_set"])
        let calendar = try await size("get_calendar", #"{"from":"\#(from62)","to":"\#(to)"}"#)
        let profile = try await size("get_profile", "{}")
        let changes = try await size("get_changes", #"{"from":"\#(from62)","to":"\#(to)","limit":50}"#)
        rows.append("calendar62d=\(calendar) profile=\(profile) changes62d=\(changes)")
        XCTAssertLessThan(calendar, 12_000)
        XCTAssertLessThan(profile, 4_000)
        let skills = CoachSkillLibrary.skills.map { "\($0.name)=\($0.text.count)" }.joined(separator: " ")
        rows.append("skills " + skills)
        rows.append("prompt=\(CoachAgentPrompt.instructions(mode: .chat, tone: .direct).count)")
        for r in rows { print("FITME-CALIBRATION " + r) }
    }
}
