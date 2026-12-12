import XCTest
@testable import FitMe

/// Recorded Responses API streams, parsed without the network.
@MainActor
final class ResponsesStreamTests: XCTestCase {

    private func parse(_ lines: [String]) throws -> [AgentEvent] {
        var parser = ResponsesStreamParser()
        var events: [AgentEvent] = []
        for line in lines { events += try parser.consume(line) }
        events += try parser.finish()
        return events
    }

    private func completedTurn(_ events: [AgentEvent]) -> ResponseTurn? {
        for case .completed(let turn) in events { return turn }
        return nil
    }

    private let usageJSON = #""usage":{"input_tokens":1200,"input_tokens_details":{"cached_tokens":1024},"output_tokens":40,"output_tokens_details":{"reasoning_tokens":12},"total_tokens":1240}"#

    // MARK: Text

    func testPlainTextStreamsDeltasThenCompletes() throws {
        let lines = [
            #"data: {"type":"response.created","response":{"id":"resp_1"}}"#,
            #"data: {"type":"response.output_item.added","output_index":0,"item":{"type":"message","id":"msg_1","role":"assistant","content":[]}}"#,
            #"data: {"type":"response.output_text.delta","item_id":"msg_1","output_index":0,"delta":"Rest "}"#,
            #"data: {"type":"response.output_text.delta","item_id":"msg_1","output_index":0,"delta":"day."}"#,
            #"data: {"type":"response.output_item.done","output_index":0,"item":{"type":"message","id":"msg_1","status":"completed","role":"assistant","content":[{"type":"output_text","text":"Rest day.","annotations":[]}]}}"#,
            #"data: {"type":"response.completed","response":{"id":"resp_1","status":"completed","output":[],"# + usageJSON + "}}",
        ]
        let events = try parse(lines)
        XCTAssertEqual(Array(events.prefix(2)), [.textDelta("Rest "), .textDelta("day.")])
        let turn = try XCTUnwrap(completedTurn(events))
        XCTAssertEqual(events.last, .completed(turn))
        XCTAssertEqual(turn.text, "Rest day.")
        XCTAssertTrue(turn.toolCalls.isEmpty)
        XCTAssertEqual(turn.usage, ResponseUsage(inputTokens: 1200, cachedTokens: 1024, outputTokens: 40, reasoningTokens: 12))
        // The assistant message replays without its server id or status.
        XCTAssertEqual(turn.items, [ResponseItem.assistant("Rest day.")])
    }

    func testEventLinesWithBlankSeparatorsAndEventNames() throws {
        let lines = [
            "event: response.output_text.delta",
            #"data: {"type":"response.output_text.delta","delta":"Hi"}"#,
            "",
            "event: response.completed",
            #"data: {"type":"response.completed","response":{"output":[]}}"#,
            "",
            "data: [DONE]",
        ]
        let events = try parse(lines)
        XCTAssertEqual(events.first, .textDelta("Hi"))
        XCTAssertEqual(completedTurn(events)?.text, "Hi")
        XCTAssertNil(completedTurn(events)?.usage)
    }

    // MARK: Tools and reasoning

    func testFunctionCallWithReasoningIsReplayable() throws {
        let lines = [
            #"data: {"type":"response.output_item.added","output_index":0,"item":{"type":"reasoning","id":"rs_1","summary":[]}}"#,
            #"data: {"type":"response.output_item.done","output_index":0,"item":{"type":"reasoning","id":"rs_1","summary":[],"encrypted_content":"gAAAA-secret"}}"#,
            #"data: {"type":"response.output_item.added","output_index":1,"item":{"type":"function_call","id":"fc_1","call_id":"call_A","name":"get_bench","arguments":"","status":"in_progress"}}"#,
            #"data: {"type":"response.function_call_arguments.delta","item_id":"fc_1","output_index":1,"delta":"{\"weeks\":"}"#,
            #"data: {"type":"response.function_call_arguments.delta","item_id":"fc_1","output_index":1,"delta":"8}"}"#,
            #"data: {"type":"response.function_call_arguments.done","item_id":"fc_1","output_index":1,"arguments":"{\"weeks\":8}"}"#,
            #"data: {"type":"response.output_item.done","output_index":1,"item":{"type":"function_call","id":"fc_1","call_id":"call_A","name":"get_bench","arguments":"{\"weeks\":8}","status":"completed"}}"#,
            #"data: {"type":"response.completed","response":{"output":[],"# + usageJSON + "}}",
        ]
        let events = try parse(lines)
        XCTAssertEqual(events.first, .toolCallStarted(name: "get_bench"))
        let turn = try XCTUnwrap(completedTurn(events))
        XCTAssertEqual(turn.text, "")
        XCTAssertEqual(turn.toolCalls, [ToolCall(callID: "call_A", name: "get_bench", arguments: #"{"weeks":8}"#)])
        XCTAssertEqual(turn.toolCalls.first?.args["weeks"]?.intValue, 8)
        XCTAssertEqual(turn.items, [
            ["type": "reasoning", "id": "rs_1", "summary": [], "encrypted_content": "gAAAA-secret"],
            ["type": "function_call", "call_id": "call_A", "name": "get_bench", "arguments": #"{"weeks":8}"#],
        ])
    }

    func testTwoParallelCallsKeepOutputOrder() throws {
        let lines = [
            #"data: {"type":"response.output_item.done","output_index":1,"item":{"type":"function_call","call_id":"c2","name":"b","arguments":"{}"}}"#,
            #"data: {"type":"response.output_item.done","output_index":0,"item":{"type":"function_call","call_id":"c1","name":"a","arguments":"{}"}}"#,
            #"data: {"type":"response.completed","response":{"output":[]}}"#,
        ]
        let turn = try XCTUnwrap(completedTurn(try parse(lines)))
        XCTAssertEqual(turn.toolCalls.map(\.name), ["a", "b"])
    }

    func testReasoningWithoutEncryptedContentIsDropped() {
        XCTAssertNil(ResponseItem.replayable(["type": "reasoning", "id": "rs_9", "summary": []]))
        XCTAssertNil(ResponseItem.replayable(["type": "web_search_call", "id": "ws_1"]))
    }

    func testCompletedResponseOutputIsUsedWhenItemEventsAreMissing() throws {
        let lines = [
            #"data: {"type":"response.completed","response":{"output":[{"type":"function_call","id":"fc_2","call_id":"call_B","name":"get_goal","arguments":"{}"},{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Checking."}]}]}}"#,
        ]
        let turn = try XCTUnwrap(completedTurn(try parse(lines)))
        XCTAssertEqual(turn.text, "Checking.")
        XCTAssertEqual(turn.toolCalls.map(\.callID), ["call_B"])
        XCTAssertEqual(turn.items.count, 2)
    }

    func testBadArgumentsParseToEmptyObject() {
        XCTAssertEqual(ToolCall(callID: "x", name: "y", arguments: "not json").args, .object([:]))
        XCTAssertEqual(ToolCall(callID: "x", name: "y", arguments: "").args, .object([:]))
    }

    // MARK: Failures

    func testFailedIncompleteAndErrorEventsThrow() {
        XCTAssertThrowsError(try parse([#"data: {"type":"response.incomplete","response":{"incomplete_details":{"reason":"max_output_tokens"}}}"#])) {
            XCTAssertEqual($0 as? ChatGPTError, .incomplete)
        }
        XCTAssertThrowsError(try parse([#"data: {"type":"error","code":"subscription_sharing_usage_limit_exceeded","message":"limit"}"#])) {
            XCTAssertEqual($0 as? ChatGPTError, .usageLimit)
        }
        XCTAssertThrowsError(try parse([#"data: {"type":"response.failed","response":{"error":{"code":"server_error","message":"Boom"}}}"#])) {
            XCTAssertEqual($0 as? ChatGPTError, .server(code: "server_error", message: "Boom"))
        }
        XCTAssertThrowsError(try parse([#"data: {"type":"response.refusal.delta","delta":"no"}"#])) {
            XCTAssertEqual($0 as? ChatGPTError, .badReply)
        }
    }

    func testStreamWithoutCompletedHasNoTurn() throws {
        var parser = ResponsesStreamParser()
        let events = try parser.consume(#"data: {"type":"response.output_text.delta","delta":"Half"}"#)
        XCTAssertEqual(events, [.textDelta("Half")])
        XCTAssertFalse(parser.isComplete)
    }

    // MARK: Legacy parser usage

    func testLegacyParserRecordsUsage() throws {
        var parser = SSEParser()
        _ = try parser.consume(#"data: {"type":"response.output_text.delta","delta":"{}"}"#)
        let done = try parser.consume(#"data: {"type":"response.completed","response":{"output":[],"# + usageJSON + "}}")
        XCTAssertEqual(done, "{}")
        XCTAssertEqual(parser.usage?.cachedTokens, 1024)
        XCTAssertEqual(parser.usage?.reasoningTokens, 12)
    }

    // MARK: Request body

    func testAgentBodyWithTools() {
        let spec = ToolSpec(name: "get_goal", description: "The goal.", parameters: ["type": "object", "properties": [:]])
        let body = ChatGPTResponses.agentBody(model: "gpt-test", instructions: "Coach.", items: [ResponseItem.user("Hi")],
                                              tools: [spec], toolChoice: .auto, encryptedReasoning: true)
        XCTAssertEqual(body["store"], false)
        XCTAssertEqual(body["stream"], true)
        XCTAssertEqual(body["model"], "gpt-test")
        XCTAssertEqual(body["include"], ["reasoning.encrypted_content"])
        XCTAssertEqual(body["tool_choice"], "auto")
        XCTAssertEqual(body["tools"]?.arrayValue?.first?["type"], "function")
        XCTAssertEqual(body["tools"]?.arrayValue?.first?["name"], "get_goal")
        XCTAssertEqual(body["input"]?.arrayValue?.first?["role"], "user")
        // Serializable as-is.
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: body.any))
    }

    func testAgentBodyWithoutToolsOmitsToolChoice() {
        let body = ChatGPTResponses.agentBody(model: "m", instructions: "", items: [], tools: [],
                                              toolChoice: .none, encryptedReasoning: false)
        XCTAssertNil(body["tools"])
        XCTAssertNil(body["tool_choice"])
        XCTAssertNil(body["include"])
        XCTAssertEqual(ToolChoice.function("x").json, ["type": "function", "name": "x"])
    }

    // MARK: JSONValue

    func testJSONValueKeepsBoolsAndNumbersApart() throws {
        let value = try XCTUnwrap(JSONValue.parse(#"{"a":true,"b":1,"c":2.5,"d":null,"e":["x"]}"#))
        XCTAssertEqual(value["a"], .bool(true))
        XCTAssertEqual(value["b"], .number(1))
        XCTAssertEqual(value["c"], .number(2.5))
        XCTAssertEqual(value["d"], .null)
        XCTAssertEqual(value.jsonText, #"{"a":true,"b":1,"c":2.5,"d":null,"e":["x"]}"#)
        let coded = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(coded, value)
    }
}
