import SwiftData
import XCTest
@testable import FitMe

/// A model that plays back scripted turns and records every request.
final class ScriptedModel: CoachModel {
    struct Request {
        var instructions: String
        var items: [JSONValue]
        var tools: [String]
        var toolChoice: ToolChoice
    }

    var turns: [[AgentEvent]]
    /// Used once the script runs out.
    var fallback: [AgentEvent]?
    var error: Error?
    private(set) var requests: [Request] = []

    init(_ turns: [[AgentEvent]], fallback: [AgentEvent]? = nil) {
        self.turns = turns
        self.fallback = fallback
    }

    func complete(instructions: String, input: String, schema: [String: Any]) async throws -> String { "{}" }

    func respond(instructions: String, items: [JSONValue], tools: [ToolSpec], toolChoice: ToolChoice) -> AsyncThrowingStream<AgentEvent, Error> {
        requests.append(Request(instructions: instructions, items: items, tools: tools.map(\.name), toolChoice: toolChoice))
        let events = turns.isEmpty ? (fallback ?? []) : turns.removeFirst()
        let error = self.error
        return AsyncThrowingStream { continuation in
            if let error { continuation.finish(throwing: error); return }
            for event in events { continuation.yield(event) }
            continuation.finish()
        }
    }

    // MARK: Script helpers

    static func text(_ text: String, usage: ResponseUsage = ResponseUsage(inputTokens: 100, outputTokens: 10)) -> [AgentEvent] {
        let words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        var deltas: [AgentEvent] = []
        for (i, w) in words.enumerated() { deltas.append(.textDelta(i == 0 ? w : " " + w)) }
        return deltas + [.completed(ResponseTurn(text: text, items: [ResponseItem.assistant(text)], toolCalls: [], usage: usage))]
    }

    static func calls(_ calls: [ToolCall], reasoning: String? = "enc", usage: ResponseUsage = ResponseUsage(inputTokens: 100, outputTokens: 5)) -> [AgentEvent] {
        var items: [JSONValue] = []
        if let reasoning { items.append(["type": "reasoning", "id": .string("rs_\(calls.first?.callID ?? "")"), "summary": [], "encrypted_content": .string(reasoning)]) }
        items += calls.map { ["type": "function_call", "call_id": .string($0.callID), "name": .string($0.name), "arguments": .string($0.arguments)] }
        return calls.map { .toolCallStarted(name: $0.name) }
            + [.completed(ResponseTurn(text: "", items: items, toolCalls: calls, usage: usage))]
    }
}

@MainActor
final class ToolLoopTests: XCTestCase {

    private var ran: [String] = []

    private func tool(_ name: String, output: @escaping (ToolCall) throws -> String) -> AgentTool {
        AgentTool(spec: ToolSpec(name: name, description: name, parameters: ["type": "object", "properties": [:]])) { [weak self] call in
            self?.ran.append(name)
            return try output(call)
        }
    }

    private func run(_ loop: ToolLoop, _ text: String = "Hi") async throws -> (ToolLoopResult, [ToolLoopEvent]) {
        var events: [ToolLoopEvent] = []
        var result: ToolLoopResult?
        for try await event in loop.run(history: [ResponseItem.user(text)]) {
            events.append(event)
            if case .finished(let r) = event { result = r }
        }
        return (try XCTUnwrap(result), events)
    }

    func testPlainReplyIsOneCallAndStreams() async throws {
        let model = ScriptedModel([ScriptedModel.text("Rest today and train tomorrow.")])
        let loop = ToolLoop(model: model, instructions: "Coach.", tools: [tool("get_goal") { _ in "{}" }])
        let (result, events) = try await run(loop)
        XCTAssertEqual(result.text, "Rest today and train tomorrow.")
        XCTAssertEqual(result.steps, 1)
        XCTAssertTrue(result.toolCalls.isEmpty)
        XCTAssertFalse(result.hitStepLimit)
        XCTAssertEqual(events.filter { if case .textDelta = $0 { return true }; return false }.count, 5)
        XCTAssertEqual(model.requests.count, 1)
        XCTAssertEqual(model.requests[0].toolChoice, .auto)
        XCTAssertEqual(model.requests[0].tools, ["get_goal"])
        XCTAssertEqual(result.newItems, [ResponseItem.assistant("Rest today and train tomorrow.")])
        XCTAssertTrue(ran.isEmpty)
    }

    func testOneToolCallFeedsOutputBackWithReasoning() async throws {
        let call = ToolCall(callID: "call_1", name: "get_bench", arguments: #"{"weeks":8}"#)
        let model = ScriptedModel([ScriptedModel.calls([call]), ScriptedModel.text("Best is 80 kg × 5.")])
        var seenWeeks: Int?
        let loop = ToolLoop(model: model, instructions: "Coach.", tools: [
            tool("get_bench") { c in seenWeeks = c.args["weeks"]?.intValue; return #"{"best":"80 kg x 5"}"# },
        ])
        let (result, events) = try await run(loop)
        XCTAssertEqual(seenWeeks, 8)
        XCTAssertEqual(result.text, "Best is 80 kg × 5.")
        XCTAssertEqual(result.steps, 2)
        XCTAssertEqual(result.toolCalls, [call])
        XCTAssertTrue(events.contains(.toolCall(call)))
        XCTAssertTrue(events.contains(.toolResult(callID: "call_1", name: "get_bench", output: #"{"best":"80 kg x 5"}"#)))

        // Second request: user message, then reasoning, the call and its output, in that order.
        let second = model.requests[1].items
        XCTAssertEqual(second.count, 4)
        XCTAssertEqual(second[0]["role"], "user")
        XCTAssertEqual(second[1]["type"], "reasoning")
        XCTAssertEqual(second[1]["encrypted_content"], "enc")
        XCTAssertEqual(second[2]["type"], "function_call")
        XCTAssertEqual(second[3], ResponseItem.functionOutput(callID: "call_1", output: #"{"best":"80 kg x 5"}"#))
        XCTAssertEqual(result.newItems.count, 4) // reasoning, call, output, reply
        XCTAssertEqual(result.usage.inputTokens, 200)
    }

    func testTwoToolsInARow() async throws {
        let a = ToolCall(callID: "a1", name: "get_goal", arguments: "{}")
        let b = ToolCall(callID: "b1", name: "get_bench", arguments: "{}")
        let model = ScriptedModel([ScriptedModel.calls([a]), ScriptedModel.calls([b]), ScriptedModel.text("20 kg to go.")])
        let loop = ToolLoop(model: model, instructions: "Coach.", tools: [
            tool("get_goal") { _ in #"{"goal":"100 kg"}"# },
            tool("get_bench") { _ in #"{"best":"80 kg"}"# },
        ])
        let (result, _) = try await run(loop)
        XCTAssertEqual(ran, ["get_goal", "get_bench"])
        XCTAssertEqual(result.steps, 3)
        XCTAssertEqual(result.toolCalls.map(\.name), ["get_goal", "get_bench"])
        XCTAssertEqual(model.requests[2].items.filter { $0["type"] == "function_call_output" }.count, 2)
        XCTAssertEqual(model.requests[2].items.filter { $0["type"] == "reasoning" }.count, 2)
    }

    func testParallelCallsAllRunBeforeNextRequest() async throws {
        let a = ToolCall(callID: "a1", name: "get_goal", arguments: "{}")
        let b = ToolCall(callID: "b1", name: "get_bench", arguments: "{}")
        let model = ScriptedModel([ScriptedModel.calls([a, b]), ScriptedModel.text("Done.")])
        let loop = ToolLoop(model: model, instructions: "", tools: [
            tool("get_goal") { _ in "{}" }, tool("get_bench") { _ in "{}" },
        ])
        let (result, _) = try await run(loop)
        XCTAssertEqual(result.steps, 2)
        let outputs = model.requests[1].items.filter { $0["type"] == "function_call_output" }.compactMap { $0["call_id"]?.stringValue }
        XCTAssertEqual(outputs, ["a1", "b1"])
    }

    func testUnknownToolAndThrowingToolReturnErrorsToTheModel() async throws {
        struct Boom: LocalizedError { var errorDescription: String? { "No data yet." } }
        let model = ScriptedModel([
            ScriptedModel.calls([ToolCall(callID: "u", name: "nope", arguments: "{}"),
                                 ToolCall(callID: "t", name: "get_goal", arguments: "{}")]),
            ScriptedModel.text("Sorry."),
        ])
        let loop = ToolLoop(model: model, instructions: "", tools: [tool("get_goal") { _ in throw Boom() }])
        _ = try await run(loop)
        let outputs = model.requests[1].items.filter { $0["type"] == "function_call_output" }
        XCTAssertEqual(outputs.first?["output"], .string(#"{"error":"Unknown tool nope."}"#))
        XCTAssertEqual(outputs.last?["output"], .string(#"{"error":"No data yet."}"#))
    }

    func testStepLimitForcesATextAnswer() async throws {
        let call = ToolCall(callID: "x", name: "get_goal", arguments: "{}")
        let model = ScriptedModel([ScriptedModel.calls([call]), ScriptedModel.calls([call])],
                                  fallback: ScriptedModel.text("Here is what I have."))
        var loop = ToolLoop(model: model, instructions: "", tools: [tool("get_goal") { _ in "{}" }])
        loop.maxSteps = 3
        let (result, _) = try await run(loop)
        XCTAssertEqual(model.requests.map(\.toolChoice), [.auto, .auto, .none])
        XCTAssertEqual(result.steps, 3)
        XCTAssertTrue(result.hitStepLimit)
        XCTAssertEqual(result.text, "Here is what I have.")
    }

    func testNoToolsSendsToolChoiceNone() async throws {
        let model = ScriptedModel([ScriptedModel.text("Hello.")])
        let (result, _) = try await run(ToolLoop(model: model, instructions: "", tools: []))
        XCTAssertEqual(result.text, "Hello.")
        XCTAssertEqual(model.requests.first?.toolChoice, ToolChoice.none)
    }

    func testModelErrorEndsTheStream() async throws {
        let model = ScriptedModel([])
        model.error = ChatGPTError.usageLimit
        do {
            _ = try await run(ToolLoop(model: model, instructions: "", tools: []))
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? ChatGPTError, .usageLimit)
        }
    }

    func testStreamWithoutCompletedIsIncomplete() async throws {
        let model = ScriptedModel([[.textDelta("Half")]])
        do {
            _ = try await run(ToolLoop(model: model, instructions: "", tools: []))
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? ChatGPTError, .incomplete)
        }
    }

    func testLegacyModelsSayToolsAreUnsupported() async throws {
        final class Legacy: CoachModel {
            func complete(instructions: String, input: String, schema: [String: Any]) async throws -> String { "{}" }
        }
        do {
            for try await _ in Legacy().respond(instructions: "", items: [], tools: [], toolChoice: .auto) {}
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? ChatGPTError, .unsupported("tools"))
        }
    }

    // MARK: Tool-support probe

    func testProbeMarksModelsBySupport() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "probe-tests"))
        defaults.removePersistentDomain(forName: "probe-tests")

        let yes = ScriptedModel([ScriptedModel.calls([ToolCall(callID: "p", name: ToolSupportProbe.toolName, arguments: #"{"value":"ok"}"#)])])
        let r1 = await ToolSupportProbe.probe(model: yes, slug: "m-tools", defaults: defaults)
        XCTAssertEqual(r1.support, .supported)
        XCTAssertEqual(yes.requests.first?.toolChoice, .function(ToolSupportProbe.toolName))
        XCTAssertEqual(ToolSupportProbe.cached(for: "m-tools", defaults: defaults), .supported)

        let no = ScriptedModel([ScriptedModel.text("ok")])
        let r2 = await ToolSupportProbe.probe(model: no, slug: "m-plain", defaults: defaults)
        XCTAssertEqual(r2.support, .unsupported)
        XCTAssertEqual(ToolSupportProbe.cached(for: "m-plain", defaults: defaults), .unsupported)

        let refused = ScriptedModel([])
        refused.error = ChatGPTError.unsupported("tools")
        let r3 = await ToolSupportProbe.probe(model: refused, slug: "m-refused", defaults: defaults)
        XCTAssertEqual(r3.support, .unsupported)

        let offline = ScriptedModel([])
        offline.error = ChatGPTError.network
        let r4 = await ToolSupportProbe.probe(model: offline, slug: "m-tools", defaults: defaults)
        XCTAssertEqual(r4.support, .unknown)
        // A failed check forgets the earlier answer rather than keeping a stale one.
        XCTAssertEqual(ToolSupportProbe.cached(for: "m-tools", defaults: defaults), .unknown)
    }

    // MARK: Usage log

    func testUsageLogRecordsAndFilters() throws {
        let log = CoachUsageLog(inMemory: true)
        let turn = ResponseTurn(text: "", items: [], toolCalls: [ToolCall(callID: "c", name: "n", arguments: "{}")],
                                usage: ResponseUsage(inputTokens: 900, cachedTokens: 512, outputTokens: 30, reasoningTokens: 8),
                                firstOutputMs: 400, totalMs: 1200)
        log.record(mode: "lab", model: "gpt-test", turn: turn)
        log.scenarioID = "probe-one-tool"
        log.record(mode: "probe", model: "gpt-test", turn: turn)
        // A turn without usage is not recorded.
        log.record(mode: "lab", model: "gpt-test", turn: ResponseTurn(text: "", items: [], toolCalls: [], usage: nil))

        XCTAssertEqual(log.sinceLaunch.count, 2)
        XCTAssertEqual(log.recent().count, 2)
        XCTAssertEqual(log.recent(mode: "lab").count, 1)
        let tagged = log.records(scenarioID: "probe-one-tool")
        XCTAssertEqual(tagged.count, 1)
        XCTAssertEqual(tagged.first?.usage, turn.usage)
        XCTAssertEqual(tagged.first?.toolCalls, 1)
        XCTAssertEqual(tagged.first?.latencyMs, 1200)
        XCTAssertEqual(tagged.first?.firstOutputMs, 400)
    }

    // MARK: Lab tools

    func testLabToolsReadTheJournal() async throws {
        let schema = Schema(JournalSchema.models)
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        let context = container.mainContext
        SampleData.seed(context)
        try context.save()
        let tools = CoachLabTools.tools(context: context)
        XCTAssertEqual(tools.map(\.spec.name), ["get_local_time", "count_sessions"])

        let time = try await tools[0].run(ToolCall(callID: "t", name: "get_local_time", arguments: "{}"))
        XCTAssertNotNil(JSONValue.parse(time)?["weekday"]?.stringValue)

        let count = try await tools[1].run(ToolCall(callID: "c", name: "count_sessions", arguments: #"{"days":30}"#))
        let parsed = try XCTUnwrap(JSONValue.parse(count))
        XCTAssertEqual(parsed["days"]?.intValue, 30)
        let finished = Journal(context: context).allSessions().filter {
            $0.status.isFinished && !$0.isHidden && $0.date >= Calendar.current.date(byAdding: .day, value: -30, to: Calendar.current.startOfDay(for: .now))!
        }.count
        XCTAssertEqual(parsed["finished"]?.intValue, finished)
    }
}
