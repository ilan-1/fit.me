import Foundation

// The agent path of the Responses API: streamed text, function calls and reasoning items
// that replay on the next request. Sign in with ChatGPT requires `store: false`, so the app
// keeps every item itself and sends the history again each turn.

/// A function the model may call, as sent in the request's `tools` list.
struct ToolSpec: Equatable, Sendable {
    var name: String
    var description: String
    /// JSON schema of the arguments object.
    var parameters: JSONValue

    var json: JSONValue {
        ["type": "function", "name": .string(name), "description": .string(description),
         "parameters": parameters, "strict": false]
    }
}

/// How the model may use tools on one request.
enum ToolChoice: Equatable, Sendable {
    case auto
    case none
    case required
    case function(String)

    var json: JSONValue {
        switch self {
        case .auto: return .string("auto")
        case .none: return .string("none")
        case .required: return .string("required")
        case .function(let name): return .object(["type": .string("function"), "name": .string(name)])
        }
    }
}

/// One function call the model made.
struct ToolCall: Equatable, Sendable {
    var callID: String
    var name: String
    /// The raw JSON arguments text, as the model wrote it.
    var arguments: String

    /// Parsed arguments; an empty object when the text is empty or not JSON.
    var args: JSONValue {
        if let parsed = JSONValue.parse(arguments), case .object = parsed { return parsed }
        return .object([:])
    }
}

/// Token counts from a finished response's `usage` object.
struct ResponseUsage: Equatable, Sendable, Codable {
    var inputTokens = 0
    var cachedTokens = 0
    var outputTokens = 0
    var reasoningTokens = 0

    init(inputTokens: Int = 0, cachedTokens: Int = 0, outputTokens: Int = 0, reasoningTokens: Int = 0) {
        self.inputTokens = inputTokens
        self.cachedTokens = cachedTokens
        self.outputTokens = outputTokens
        self.reasoningTokens = reasoningTokens
    }

    init?(json: JSONValue?) {
        guard let json, case .object = json else { return nil }
        inputTokens = json["input_tokens"]?.intValue ?? 0
        cachedTokens = json["input_tokens_details"]?["cached_tokens"]?.intValue ?? 0
        outputTokens = json["output_tokens"]?.intValue ?? 0
        reasoningTokens = json["output_tokens_details"]?["reasoning_tokens"]?.intValue ?? 0
    }

    static func + (a: ResponseUsage, b: ResponseUsage) -> ResponseUsage {
        ResponseUsage(inputTokens: a.inputTokens + b.inputTokens, cachedTokens: a.cachedTokens + b.cachedTokens,
                      outputTokens: a.outputTokens + b.outputTokens, reasoningTokens: a.reasoningTokens + b.reasoningTokens)
    }
}

/// Everything one model call produced, once `response.completed` arrives.
struct ResponseTurn: Equatable, Sendable {
    var text: String
    /// Output items ready to send back on the next request (see `ResponseItem.replayable`).
    var items: [JSONValue]
    var toolCalls: [ToolCall]
    var usage: ResponseUsage?
    /// Milliseconds from sending the request to the first streamed output, and to completion.
    var firstOutputMs: Int?
    var totalMs: Int?
}

/// What a streaming agent call reports as it goes.
enum AgentEvent: Equatable, Sendable {
    /// A piece of the visible reply, as soon as it arrives.
    case textDelta(String)
    /// The model started writing a call to this tool (arguments still streaming).
    case toolCallStarted(name: String)
    /// The call finished. Always the last event of a successful stream.
    case completed(ResponseTurn)
}

/// Builders for Responses API input items.
enum ResponseItem {
    static func user(_ text: String) -> JSONValue {
        ["type": "message", "role": "user", "content": [["type": "input_text", "text": .string(text)]]]
    }

    static func assistant(_ text: String) -> JSONValue {
        ["type": "message", "role": "assistant", "content": [["type": "output_text", "text": .string(text)]]]
    }

    static func functionOutput(callID: String, output: String) -> JSONValue {
        ["type": "function_call_output", "call_id": .string(callID), "output": .string(output)]
    }

    /// An output item reduced to what can be sent back with `store: false`: server-side ids of
    /// messages and calls are dropped (they were never stored), reasoning keeps its id with the
    /// encrypted content, and items that can't be replayed are left out.
    static func replayable(_ item: JSONValue) -> JSONValue? {
        guard let type = item["type"]?.stringValue else { return nil }
        switch type {
        case "reasoning":
            guard let encrypted = item["encrypted_content"]?.stringValue, !encrypted.isEmpty else { return nil }
            var out: [String: JSONValue] = ["type": "reasoning", "encrypted_content": .string(encrypted),
                                            "summary": item["summary"] ?? .array([])]
            if let id = item["id"]?.stringValue { out["id"] = .string(id) }
            return .object(out)
        case "function_call":
            guard let callID = item["call_id"]?.stringValue, let name = item["name"]?.stringValue else { return nil }
            return ["type": "function_call", "call_id": .string(callID), "name": .string(name),
                    "arguments": .string(item["arguments"]?.stringValue ?? "{}")]
        case "message":
            let parts = (item["content"]?.arrayValue ?? []).compactMap { part -> JSONValue? in
                guard part["type"]?.stringValue == "output_text", let text = part["text"]?.stringValue else { return nil }
                return ["type": "output_text", "text": .string(text)]
            }
            guard !parts.isEmpty else { return nil }
            return ["type": "message", "role": "assistant", "content": .array(parts)]
        default:
            return nil
        }
    }

    static func toolCall(_ item: JSONValue) -> ToolCall? {
        guard item["type"]?.stringValue == "function_call",
              let callID = item["call_id"]?.stringValue,
              let name = item["name"]?.stringValue else { return nil }
        return ToolCall(callID: callID, name: name, arguments: item["arguments"]?.stringValue ?? "")
    }

    /// The visible text of a message item.
    static func text(_ item: JSONValue) -> String? {
        guard item["type"]?.stringValue == "message" else { return nil }
        let parts = (item["content"]?.arrayValue ?? []).compactMap { part -> String? in
            part["type"]?.stringValue == "output_text" ? part["text"]?.stringValue : nil
        }
        return parts.isEmpty ? nil : parts.joined()
    }
}

/// Reads the server-sent events of a streamed agent call and turns them into `AgentEvent`s.
/// Pure, so recorded streams can be replayed in tests.
struct ResponsesStreamParser {
    private(set) var text = ""
    private(set) var isComplete = false
    /// Finished output items by output index, as `response.output_item.done` delivers them.
    private var doneItems: [Int: JSONValue] = [:]
    private var data = ""

    /// Feed one line of the stream.
    mutating func consume(_ line: String) throws -> [AgentEvent] {
        if line.isEmpty { return try flush() }
        if line.hasPrefix("data:") {
            let value = line.dropFirst(5).drop { $0 == " " }
            data += data.isEmpty ? String(value) : "\n" + value
            // URLSession's `lines` drops blank lines, so each data line is handled as a whole event.
            return try flush()
        }
        return []
    }

    mutating func finish() throws -> [AgentEvent] { try flush() }

    private mutating func flush() throws -> [AgentEvent] {
        defer { data = "" }
        guard !data.isEmpty, data != "[DONE]", let event = JSONValue.parse(data),
              let type = event["type"]?.stringValue else { return [] }
        switch type {
        case "response.output_text.delta":
            let delta = event["delta"]?.stringValue ?? ""
            text += delta
            return delta.isEmpty ? [] : [.textDelta(delta)]
        case "response.output_item.added":
            if let item = event["item"], item["type"]?.stringValue == "function_call" {
                return [.toolCallStarted(name: item["name"]?.stringValue ?? "")]
            }
            return []
        case "response.output_item.done":
            if let item = event["item"] {
                doneItems[event["output_index"]?.intValue ?? doneItems.count] = item
            }
            return []
        case "response.refusal.delta", "response.refusal.done":
            throw ChatGPTError.badReply
        case "response.completed":
            isComplete = true
            return [.completed(turn(response: event["response"]))]
        case "response.failed":
            #if DEBUG
            print("FITME-STREAM response.failed: \((event["response"]?["error"] ?? event).jsonText.prefix(500))")
            #endif
            throw ChatGPTError.from(json: (event["response"] ?? event).any, status: 200)
        case "error":
            #if DEBUG
            print("FITME-STREAM error event: \(event.jsonText.prefix(500))")
            #endif
            throw ChatGPTError.from(json: ["error": (event["error"] ?? event).any], status: 200)
        case "response.incomplete":
            throw ChatGPTError.incomplete
        default:
            return []
        }
    }

    /// The finished turn. Items come from `output_item.done` events; if none arrived, from the
    /// completed response's own `output` list.
    private func turn(response: JSONValue?) -> ResponseTurn {
        var raw = doneItems.keys.sorted().compactMap { doneItems[$0] }
        if raw.isEmpty { raw = response?["output"]?.arrayValue ?? [] }
        var finalText = text
        if finalText.isEmpty { finalText = raw.compactMap(ResponseItem.text).joined() }
        return ResponseTurn(
            text: finalText,
            items: raw.compactMap(ResponseItem.replayable),
            toolCalls: raw.compactMap(ResponseItem.toolCall),
            usage: ResponseUsage(json: response?["usage"])
        )
    }
}
