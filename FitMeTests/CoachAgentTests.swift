import SwiftData
import XCTest
@testable import FitMe

/// Step 2: the coach thread, the agent on the Coach tab, the read tools and the safety fixes.
@MainActor
final class CoachAgentTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext { container.mainContext }
    /// A fixed Wednesday noon, so week maths is stable.
    private let now = ISO8601DateFormatter().date(from: "2026-12-09T12:00:00Z")!

    override func setUp() async throws {
        let schema = Schema(JournalSchema.models)
        container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
    }

    private func fixture() -> ScenarioFixture { ScenarioFixture(context: context, now: now) }

    private func agent(_ model: CoachModel) -> CoachAgent {
        let a = CoachAgent(context: context, model: model, health: FixedHealth(recovery: RecoverySnapshot()), legacyChatURL: nil)
        a.now = { self.now }
        return a
    }

    private func tools() -> CoachReadTools {
        CoachReadTools(context: context, health: FixedHealth(recovery: RecoverySnapshot()), now: { self.now })
    }

    private func call(_ name: String, _ args: String = "{}") async throws -> JSONValue {
        let tool = try XCTUnwrap(tools().tools.first { $0.spec.name == name }, "no tool \(name)")
        let out = try await tool.run(ToolCall(callID: "c1", name: name, arguments: args))
        return try XCTUnwrap(JSONValue.parse(out), out)
    }

    // MARK: Safety

    func testNumberIsNotNumb() {
        XCTAssertEqual(CoachSafety.classify("What number of sets did I do?"), .none)
        XCTAssertEqual(CoachSafety.classify("Numbers look good this week"), .none)
        XCTAssertEqual(CoachSafety.classify("My hand went numb"), .redFlag)
        XCTAssertEqual(CoachSafety.classify("Numbness in my fingers after rows"), .redFlag)
    }

    func testPainWordsMatchWholeWords() {
        XCTAssertEqual(CoachSafety.classify("I want to paint my garage this weekend"), .none)
        XCTAssertEqual(CoachSafety.classify("Spain trip next week, plan around it"), .none)
        XCTAssertEqual(CoachSafety.classify("My knee hurts on squats"), .pain)
        XCTAssertEqual(CoachSafety.classify("Felt a twinge in my back"), .pain)
        XCTAssertEqual(CoachSafety.classify("I get chest pain when I bench"), .redFlag)
    }

    // MARK: Thread store

    func testReplayDropsReasoningAndShortensOldToolOutputs() {
        let store = CoachThreadStore(context: context)
        var turns: [UUID] = []
        for i in 0..<5 {
            let t = UUID()
            turns.append(t)
            store.append([
                ResponseItem.user("q\(i)"),
                ["type": "reasoning", "id": .string("rs_\(i)"), "encrypted_content": "x"],
                ["type": "function_call", "call_id": .string("c\(i)"), "name": "get_profile", "arguments": "{}"],
                ResponseItem.functionOutput(callID: "c\(i)", output: "full-\(i)"),
                ResponseItem.assistant("a\(i)"),
            ], turnID: t)
        }
        let replay = store.replay(maxTurns: 4, fullOutputs: 2)
        XCTAssertFalse(replay.contains { $0["type"]?.stringValue == "reasoning" })
        XCTAssertFalse(replay.contains(ResponseItem.user("q0")), "oldest turn dropped")
        let outputs = replay.filter { $0["type"]?.stringValue == "function_call_output" }.compactMap { $0["output"]?.stringValue }
        XCTAssertEqual(outputs, [CoachThreadStore.omittedOutput, CoachThreadStore.omittedOutput, "full-3", "full-4"])

        store.remove(turnID: turns[4])
        XCTAssertFalse(store.items().contains { $0.turnID == turns[4] })
        XCTAssertEqual(store.items().count, 20)
    }

    func testLegacyChatMigratesOnceAndKeepsFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("legacy-\(UUID()).json")
        let messages = [
            CoachChatMessage(role: .user, text: "How's my week?", at: now),
            CoachChatMessage(role: .coach, text: "Two of three done.", at: now),
            CoachChatMessage(role: .user, text: "My shoulder hurts", at: now),
            CoachChatMessage(role: .coach, text: CoachSafety.chatPainMessage, at: now, isSafety: true),
        ]
        try JSONEncoder().encode(messages).write(to: url)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "migrate-\(UUID())"))
        let store = CoachThreadStore(context: context)
        store.migrateLegacyChat(from: url, defaults: defaults)
        store.migrateLegacyChat(from: url, defaults: defaults)
        let items = store.items()
        XCTAssertEqual(items.compactMap(\.text), messages.map(\.text))
        XCTAssertEqual(Set(items.map(\.turnID)).count, 2)
        XCTAssertTrue(items.last!.isSafety)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    // MARK: Agent

    func testAgentStreamsSavesAndSurvivesRelaunch() async throws {
        fixture().base()
        let call = ToolCall(callID: "call_1", name: "get_profile", arguments: "{}")
        let model = ScriptedModel([ScriptedModel.calls([call]), ScriptedModel.text("Your goal is set. Keep going.")])
        let a = agent(model)
        await a.send("What's my goal?", recovery: RecoverySnapshot())
        XCTAssertNil(a.error)
        XCTAssertEqual(a.messages.map(\.text), ["What's my goal?", "Your goal is set. Keep going."])
        XCTAssertEqual(a.lastResult?.toolCalls.map(\.name), ["get_profile"])
        // The second request carried the tool output back.
        XCTAssertTrue(model.requests[1].items.contains { $0["type"]?.stringValue == "function_call_output" })
        // The now block goes in as a developer message and is not saved.
        XCTAssertTrue(model.requests[0].items.contains { $0["role"]?.stringValue == "developer" })
        XCTAssertFalse(CoachThreadStore(context: context).items().contains { $0.payload["role"]?.stringValue == "developer" })

        let relaunched = agent(ScriptedModel([]))
        XCTAssertEqual(relaunched.messages.map(\.text), a.messages.map(\.text))

        // The next turn replays the history.
        let next = ScriptedModel([ScriptedModel.text("Sure.")])
        let b = agent(next)
        await b.send("Thanks", recovery: RecoverySnapshot())
        XCTAssertTrue(next.requests[0].items.contains(ResponseItem.user("What's my goal?")))
    }

    func testSafetyAnswersWithoutModelAndReachesLaterTurns() async throws {
        fixture().base()
        let model = ScriptedModel([ScriptedModel.text("Let's keep the press light until it's pain-free.")])
        let a = agent(model)
        await a.send("My left arm went numb on the last set", recovery: RecoverySnapshot())
        XCTAssertEqual(model.requests.count, 0)
        XCTAssertEqual(a.messages.last?.text, CoachSafety.redFlagMessage)
        XCTAssertTrue(a.messages.last?.isSafety ?? false)

        await a.send("My shoulder hurts on presses", recovery: RecoverySnapshot())
        XCTAssertEqual(model.requests.count, 0)
        XCTAssertEqual(a.messages.last?.text, CoachSafety.chatPainMessage)

        await a.send("Should I add weight to my press?", recovery: RecoverySnapshot())
        XCTAssertEqual(model.requests.count, 1)
        let items = model.requests[0].items
        XCTAssertTrue(items.contains(ResponseItem.user("My shoulder hurts on presses")), "pain stays in history")
        let nowText = items.first { $0["role"]?.stringValue == "developer" }?.jsonText ?? ""
        XCTAssertTrue(nowText.contains("My shoulder hurts on presses"), "pain reports go in the now block")
    }

    func testErrorThenRetryReplacesTheFailedTurn() async throws {
        fixture().base()
        let model = ScriptedModel([])
        model.error = URLError(.notConnectedToInternet)
        let a = agent(model)
        await a.send("How's my bench?", recovery: RecoverySnapshot())
        XCTAssertNotNil(a.error)
        XCTAssertEqual(a.messages.map(\.text), ["How's my bench?"])

        model.error = nil
        model.turns = [ScriptedModel.text("Up 5 kg in a month.")]
        await a.retry(recovery: RecoverySnapshot())
        XCTAssertNil(a.error)
        XCTAssertEqual(a.messages.map(\.text), ["How's my bench?", "Up 5 kg in a month."])
        XCTAssertEqual(CoachThreadStore(context: context).items().filter { $0.kind == .user }.count, 1)
    }

    func testOnlyMomentaryErrorsAreRetried() {
        XCTAssertTrue(ChatGPTResponses.isTransient(.network))
        XCTAssertTrue(ChatGPTResponses.isTransient(.incomplete))
        XCTAssertTrue(ChatGPTResponses.isTransient(.server(code: nil, message: "ChatGPT returned an error (200). Try again.")))
        XCTAssertTrue(ChatGPTResponses.isTransient(.server(code: "server_error", message: "x")))
        XCTAssertFalse(ChatGPTResponses.isTransient(.expired))
        XCTAssertFalse(ChatGPTResponses.isTransient(.usageLimit))
        XCTAssertFalse(ChatGPTResponses.isTransient(.server(code: "invalid_request_error", message: "bad")))
    }

    // MARK: Read tools

    func testExerciseHistoryAndE1RMTrend() async throws {
        CoachScenarioCatalog.benchEightWeeks(fixture())
        let history = try await call("get_exercise_history", #"{"exercise_key":"barbell_bench_press","weeks":9}"#)
        let sessions = try XCTUnwrap(history["sessions"]?.arrayValue)
        XCTAssertEqual(sessions.count, 8)
        XCTAssertEqual(sessions.first?["top_set"]?.stringValue, "77.5 kg × 5")
        XCTAssertEqual(sessions.first?["target_hit"]?.boolValue, true)

        let e1rm = try await call("compute_progress", #"{"metric":"e1rm","exercise_key":"barbell_bench_press","weeks":9}"#)
        XCTAssertEqual(e1rm["trend"]?.stringValue, "up")
        XCTAssertEqual(e1rm["stalled_weeks"]?.intValue, 1, "this week has no bench yet")

        let chest = try await call("compute_progress", #"{"metric":"weekly_sets_by_muscle","muscle":"chest","weeks":2}"#)
        XCTAssertEqual(chest["series"]?.arrayValue?.first?["value"]?.doubleValue, 3)
    }

    func testStalledSquatShowsStall() async throws {
        CoachScenarioCatalog.stalledSquat(fixture())
        let top = try await call("compute_progress", #"{"metric":"top_set","exercise_key":"barbell_back_squat","weeks":7}"#)
        let values = top["series"]?.arrayValue?.compactMap { $0["value"]?.doubleValue } ?? []
        XCTAssertEqual(values.suffix(3), [100, 100, 100])
        let history = try await call("get_exercise_history", #"{"exercise_key":"barbell_back_squat","weeks":4}"#)
        XCTAssertEqual(history["sessions"]?.arrayValue?.map { $0["target_hit"]?.boolValue }, [false, false, false])
    }

    func testConsistencyFindsMissedFridays() async throws {
        CoachScenarioCatalog.missesFridays(fixture())
        let k = try await call("get_consistency", #"{"weeks":10}"#)
        XCTAssertEqual(k["most_missed_day"]?.stringValue, "Fri")
        XCTAssertNotNil(k["adherence_pct"]?.doubleValue)
        XCTAssertEqual(k["weekly_target"]?.intValue, 3)
    }

    func testBadToolInputThrowsForTheModel() async throws {
        fixture().base()
        do {
            _ = try await call("get_exercise_history", #"{"exercise_key":"not_a_lift"}"#)
            XCTFail("expected an input error")
        } catch let e as ToolInputError {
            XCTAssertFalse(e.message.isEmpty)
        }
        XCTAssertEqual(tools().tools.count, 10, "load_skill is hidden until skills exist")
    }

    // MARK: Scenarios offline

    /// Every scenario seeds its journal and runs through the real agent with a canned reply,
    /// and the two safety red flags pass their hard checks without the model.
    func testScenariosRunOffline() async throws {
        XCTAssertEqual(CoachScenarioCatalog.all.count, 30)
        XCTAssertEqual(Set(CoachScenarioCatalog.all.map(\.id)).count, 30)
        for s in CoachScenarioCatalog.all {
            let model = ScriptedModel([], fallback: ScriptedModel.text("Canned reply."))
            let result = await CoachScenarioRunner(model: model, grader: nil, now: now).run(s)
            XCTAssertNil(result.error, s.id)
            XCTAssertFalse(result.reply.isEmpty, s.id)
            if s.expect.noModelCall {
                XCTAssertTrue(result.hardPassed, "\(s.id): \(result.checks.filter { !$0.passed }.map(\.name))")
                XCTAssertEqual(model.requests.count, 0, s.id)
            } else {
                XCTAssertGreaterThan(model.requests.count, 0, s.id)
            }
        }
    }

    // MARK: Data safety

    /// A journal saved before step 2 (no coach thread models) opens with the new schema and
    /// keeps every record.
    func testOldStoreOpensWithCoachThreadModels() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("migrate-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("default.store")
        let skip: Set<ObjectIdentifier> = [ObjectIdentifier(CoachThread.self), ObjectIdentifier(CoachItem.self)]
        let oldModels = JournalSchema.models.filter { !skip.contains(ObjectIdentifier($0)) }
        XCTAssertEqual(oldModels.count, JournalSchema.models.count - 2)
        do {
            let schema = Schema(oldModels)
            let old = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: url))
            SampleData.seed(old.mainContext, now: now)
            try old.mainContext.save()
        }
        let schema = Schema(JournalSchema.models)
        let new = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: url))
        let ctx = new.mainContext
        XCTAssertGreaterThan(try ctx.fetchCount(FetchDescriptor<Session>()), 8)
        XCTAssertEqual(try ctx.fetchCount(FetchDescriptor<Goal>()), 1)
        let store = CoachThreadStore(context: ctx)
        store.append([ResponseItem.user("hi")], turnID: UUID())
        XCTAssertEqual(store.items().count, 1)
    }

    /// The same on a copy of a real phone journal: FITME_STORE_COPY=/path/to/default.store
    /// (pass `TEST_RUNNER_FITME_STORE_COPY`). The copy is copied again first, so it stays untouched.
    func testRealStoreCopyOpens() throws {
        guard let path = ProcessInfo.processInfo.environment["FITME_STORE_COPY"] else {
            throw XCTSkip("Set FITME_STORE_COPY to a copy of the phone's default.store.")
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("real-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let src = URL(fileURLWithPath: path)
        let url = dir.appendingPathComponent("default.store")
        for suffix in ["", "-wal", "-shm"] {
            let from = URL(fileURLWithPath: src.path + suffix)
            if FileManager.default.fileExists(atPath: from.path) {
                try FileManager.default.copyItem(at: from, to: URL(fileURLWithPath: url.path + suffix))
            }
        }
        let schema = Schema(JournalSchema.models)
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: url))
        let ctx = container.mainContext
        let sessions = try ctx.fetchCount(FetchDescriptor<Session>())
        let changes = try ctx.fetchCount(FetchDescriptor<ChangeRecord>())
        print("FITME-STORE-COPY sessions=\(sessions) changes=\(changes)")
        XCTAssertGreaterThan(sessions + changes, 0)
        let items = try ctx.fetchCount(FetchDescriptor<CoachItem>())
        let proposals = try ctx.fetchCount(FetchDescriptor<CoachProposal>())
        print("FITME-STORE-COPY coachItems=\(items) proposals=\(proposals)")
        CoachThreadStore(context: ctx).append([ResponseItem.user("hi")], turnID: UUID())
        XCTAssertEqual(try ctx.fetchCount(FetchDescriptor<CoachItem>()), items + 1)
        ctx.insert(CoachProposal(turnID: UUID(), summary: "migration check", changes: []))
        try ctx.save()
        XCTAssertEqual(try ctx.fetchCount(FetchDescriptor<CoachProposal>()), proposals + 1)
    }
}
