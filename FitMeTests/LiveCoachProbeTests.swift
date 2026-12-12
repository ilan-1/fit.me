import SwiftData
import XCTest
@testable import FitMe

/// Step 1 live probes against the real model, with the account signed in on the simulator.
/// Skipped unless FITME_LIVE=1 (pass `TEST_RUNNER_FITME_LIVE=1` to xcodebuild). Each probe tags
/// its calls in the usage log; the report (tokens per probe) is written to FITME_REPORT_DIR,
/// or the temporary folder, and printed between FITME-REPORT markers.
@MainActor
final class LiveCoachProbeTests: XCTestCase {
    private static var rows: [[String: Any]] = []
    private var account: ChatGPTAccount!

    override func setUp() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["FITME_LIVE"] == "1", "Live probes run only with FITME_LIVE=1.")
        account = ChatGPTAccount()
        try XCTSkipUnless(account.isSignedIn, "Sign in with ChatGPT in the simulator app first.")
        CoachUsageLog.shared = CoachUsageLog(inMemory: true)
    }

    private var model: ChatGPTResponses { ChatGPTResponses(account: account, mode: "probe") }

    // Fixed tools with known answers, so checks don't depend on the journal.
    private var benchTool: AgentTool {
        AgentTool(spec: ToolSpec(name: "get_bench_best",
                                 description: "The user's best bench press set in the last 8 weeks.",
                                 parameters: ["type": "object", "properties": [:], "additionalProperties": false])) { _ in
            #"{"exercise":"bench press","best_set":"82.5 kg x 5","date":"2026-12-05","ref":"h:bench:2026-12-05"}"#
        }
    }

    private var goalTool: AgentTool {
        AgentTool(spec: ToolSpec(name: "get_goal",
                                 description: "The user's current training goal.",
                                 parameters: ["type": "object", "properties": [:], "additionalProperties": false])) { _ in
            #"{"goal":"Bench press 100 kg x 5","target_date":"2027-03-01","ref":"goal:1"}"#
        }
    }

    private func record(_ id: String, _ checks: [String: Bool], text: String) {
        let calls = CoachUsageLog.shared.records(scenarioID: id)
        let total = calls.reduce(ResponseUsage()) { $0 + $1.usage }
        Self.rows.append([
            "id": id,
            "model": account.activeModel,
            "calls": calls.count,
            "input_tokens": total.inputTokens,
            "cached_tokens": total.cachedTokens,
            "output_tokens": total.outputTokens,
            "reasoning_tokens": total.reasoningTokens,
            "tool_calls": calls.reduce(0) { $0 + $1.toolCalls },
            "first_output_ms": calls.first?.firstOutputMs ?? -1,
            "latency_ms": calls.reduce(0) { $0 + $1.latencyMs },
            "checks": checks,
            "passed": !checks.values.contains(false),
            "reply": text,
        ])
        Self.writeReport()
        for (name, ok) in checks { XCTAssertTrue(ok, "\(id): \(name)") }
    }

    private static func writeReport() {
        let env = ProcessInfo.processInfo.environment
        let dir = URL(fileURLWithPath: env["FITME_REPORT_DIR"] ?? NSTemporaryDirectory())
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let sorted = rows.sorted { ($0["id"] as? String ?? "") < ($1["id"] as? String ?? "") }
        if let data = try? JSONSerialization.data(withJSONObject: ["step": 1, "probes": sorted], options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: dir.appendingPathComponent("step-01-live-probes.json"))
            print("FITME-REPORT-BEGIN\n\(String(decoding: data, as: UTF8.self))\nFITME-REPORT-END")
        }
    }

    // MARK: Probes

    /// Plain reply: streams in more than one delta, no tools, usage reported.
    func testProbePlainReply() async throws {
        let id = "probe-plain-reply"
        CoachUsageLog.shared.scenarioID = id
        var deltas = 0
        var turn: ResponseTurn?
        for try await event in model.respond(
            instructions: "You are a strength coach. Answer in two or three sentences.",
            items: [ResponseItem.user("Give me one tip for a better squat, and say why it helps.")],
            tools: [], toolChoice: .auto
        ) {
            switch event {
            case .textDelta: deltas += 1
            case .completed(let t): turn = t
            case .toolCallStarted: break
            }
        }
        let text = turn?.text ?? ""
        record(id, [
            "completed": turn != nil,
            "streamed in several deltas": deltas > 1,
            "non-empty reply": text.count > 20,
            "no tool calls": turn?.toolCalls.isEmpty ?? false,
            "usage reported": (turn?.usage?.inputTokens ?? 0) > 0,
        ], text: text)
    }

    /// One tool: the model calls get_bench_best, gets the output back and quotes it.
    func testProbeOneTool() async throws {
        let id = "probe-one-tool"
        CoachUsageLog.shared.scenarioID = id
        let loop = ToolLoop(model: model,
                            instructions: "You are a strength coach. Use tools for the user's data; never guess numbers. Answer in one or two sentences.",
                            tools: [benchTool, goalTool])
        let result = try await loop.loop(history: [ResponseItem.user("What's my best bench set lately?")])
        record(id, [
            "called get_bench_best": result.toolCalls.contains { $0.name == "get_bench_best" },
            "two or more model calls": result.steps >= 2,
            "quotes 82.5": result.text.contains("82.5"),
            "no step limit": !result.hitStepLimit,
        ], text: result.text)
    }

    /// Two tools: the model needs the goal and the best set, then answers with the gap. Also
    /// proves that reasoning items and calls replay without errors on the next request.
    func testProbeTwoTools() async throws {
        let id = "probe-two-tools"
        CoachUsageLog.shared.scenarioID = id
        let loop = ToolLoop(model: model,
                            instructions: "You are a strength coach. Use tools for the user's data; never guess numbers. Answer in one or two sentences.",
                            tools: [benchTool, goalTool])
        let first = try await loop.loop(history: [ResponseItem.user("How far is my best bench set from my goal weight?")])
        let names = Set(first.toolCalls.map(\.name))
        // Follow-up turn on the same history: the earlier reasoning and calls replay.
        let history = [ResponseItem.user("How far is my best bench set from my goal weight?")] + first.newItems
        let second = try await loop.loop(history: history + [ResponseItem.user("And in percent of the goal?")])
        record(id, [
            "called both tools": names.isSuperset(of: ["get_goal", "get_bench_best"]),
            "names the 17.5 kg gap": first.text.contains("17.5"),
            "follow-up answered": second.text.contains("%") || second.text.lowercased().contains("percent"),
            "replayed history accepted": !second.text.isEmpty,
        ], text: first.text + "\n---\n" + second.text)
    }

    /// The tool-support probe marks the default model as tool-capable.
    func testProbeToolSupport() async throws {
        let id = "probe-tool-support"
        CoachUsageLog.shared.scenarioID = id
        let slug = account.activeModel
        let defaults = UserDefaults(suiteName: "live-probe") ?? .standard
        let result = await ToolSupportProbe.probe(model: ChatGPTResponses(account: account, mode: "probe", model: slug),
                                                  slug: slug, defaults: defaults)
        record(id, ["default model supports tools": result.support == .supported], text: result.detail)
    }

    /// Baseline for later token comparisons: one Coach tab message on today's path (snapshot JSON).
    func testBaselineLegacyChat() async throws {
        let id = "baseline-legacy-chat"
        CoachUsageLog.shared.scenarioID = id
        let schema = Schema(JournalSchema.models)
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        SampleData.seed(container.mainContext)
        try container.mainContext.save()
        let chat = CoachChat(context: container.mainContext, model: ChatGPTResponses(account: account, mode: "chat"), storeURL: nil)
        await chat.send("How did my training go this week?", recovery: RecoverySnapshot())
        let reply = chat.messages.last { $0.role == .coach }?.text ?? ""
        record(id, ["legacy chat answered": chat.error == nil && !reply.isEmpty], text: reply)
    }
}
