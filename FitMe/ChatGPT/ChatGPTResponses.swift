import Foundation

/// Anything that can turn coach instructions and a request into the model's JSON text.
/// The app uses ChatGPT; tests use a stub.
@MainActor
protocol CoachModel {
    func complete(instructions: String, input: String, schema: [String: Any]) async throws -> String

    /// The agent path: streams one model call over a list of input items, with tools the model
    /// may call. The stream ends with `.completed`; running the calls is the caller's job
    /// (see `ToolLoop`).
    func respond(instructions: String, items: [JSONValue], tools: [ToolSpec], toolChoice: ToolChoice) -> AsyncThrowingStream<AgentEvent, Error>
}

extension CoachModel {
    /// Models without the agent path (older stubs) say so instead of answering.
    func respond(instructions: String, items: [JSONValue], tools: [ToolSpec], toolChoice: ToolChoice) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { $0.finish(throwing: ChatGPTError.unsupported("tools")) }
    }
}

/// Calls the public Responses API with the signed-in account's token. Sign in with
/// ChatGPT requires `store: false` and `stream: true`, and success only counts once
/// `response.completed` arrives.
@MainActor
struct ChatGPTResponses: CoachModel {
    let account: ChatGPTAccount
    /// What is asking, for the token log ("chat", "workout", "onboarding", "lab", "probe").
    var mode = "coach"
    /// A model to use instead of the account's active one (the tool-support probe).
    var model: String?

    private var modelSlug: String { model ?? account.activeModel }

    /// Structured output is asked for first; if this connection refuses it, later
    /// calls fall back to plain JSON guided by the instructions (the app validates either way).
    private static var structuredOutputUnsupported = false

    func complete(instructions: String, input: String, schema: [String: Any]) async throws -> String {
        if Self.structuredOutputUnsupported {
            return try await send(instructions: Self.withSchema(instructions, schema), input: input, schema: nil, retryAuth: true)
        }
        do {
            return try await send(instructions: instructions, input: input, schema: schema, retryAuth: true)
        } catch ChatGPTError.unsupported {
            Self.structuredOutputUnsupported = true
            return try await send(instructions: Self.withSchema(instructions, schema), input: input, schema: nil, retryAuth: true)
        }
    }

    /// Without structured output, the schema goes into the instructions so the reply keeps its shape.
    static func withSchema(_ instructions: String, _ schema: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return instructions }
        return instructions + "\n\nReply with only a JSON object, no code fence, that matches this JSON schema:\n" + text
    }

    private func send(instructions: String, input: String, schema: [String: Any]?, retryAuth: Bool) async throws -> String {
        let token = try await account.accessToken()
        var body: [String: Any] = [
            "model": modelSlug,
            "instructions": instructions,
            "input": [["role": "user", "content": input]],
            "store": false,
            "stream": true,
        ]
        if let schema {
            body["text"] = ["format": ["type": "json_schema", "name": "coach_reply", "strict": true, "schema": schema]]
        }
        var request = URLRequest(url: URL(string: "\(ChatGPTAccount.resource)/responses")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let started = Date()
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do { (bytes, response) = try await account.urlSession.bytes(for: request) } catch { throw ChatGPTError.network }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let error = await Self.readError(bytes, status: status)
            if error == .expired, retryAuth {
                account.markAccessTokenStale()
                return try await send(instructions: instructions, input: input, schema: schema, retryAuth: false)
            }
            if schema != nil, status == 400, case .server(_, let message) = error,
               message.localizedCaseInsensitiveContains("text.format") || message.localizedCaseInsensitiveContains("json_schema") {
                throw ChatGPTError.unsupported("structured output")
            }
            throw error
        }

        var parser = SSEParser()
        var firstOutput: Date?
        func finished(_ text: String) -> String {
            let turn = ResponseTurn(text: text, items: [], toolCalls: [], usage: parser.usage,
                                    firstOutputMs: firstOutput.map { Self.ms(started, $0) }, totalMs: Self.ms(started, Date()))
            CoachUsageLog.shared.record(mode: mode, model: modelSlug, turn: turn)
            return text
        }
        do {
            for try await line in bytes.lines {
                if firstOutput == nil, !parser.text.isEmpty { firstOutput = Date() }
                if let done = try parser.consume(line) { return finished(done) }
            }
        } catch let error as ChatGPTError {
            throw error
        } catch {
            throw ChatGPTError.network
        }
        if let done = try parser.finish() { return finished(done) }
        throw ChatGPTError.incomplete
    }

    // MARK: Agent path

    /// Some connections may refuse `include: reasoning.encrypted_content`; later calls then
    /// go without it (reasoning is simply not replayed).
    private static var encryptedReasoningUnsupported = false

    func respond(instructions: String, items: [JSONValue], tools: [ToolSpec], toolChoice: ToolChoice) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task { @MainActor in
                do {
                    try await stream(instructions: instructions, items: items, tools: tools, toolChoice: toolChoice,
                                     retryAuth: true, continuation: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Task.isCancelled ? CancellationError() : error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The request body of an agent call. Static and pure, for tests.
    nonisolated static func agentBody(model: String, instructions: String, items: [JSONValue], tools: [ToolSpec],
                          toolChoice: ToolChoice, encryptedReasoning: Bool) -> JSONValue {
        var body: [String: JSONValue] = [
            "model": .string(model),
            "instructions": .string(instructions),
            "input": .array(items),
            "store": false,
            "stream": true,
        ]
        if !tools.isEmpty {
            body["tools"] = .array(tools.map(\.json))
            body["tool_choice"] = toolChoice.json
            body["parallel_tool_calls"] = true
        }
        if encryptedReasoning {
            body["include"] = ["reasoning.encrypted_content"]
        }
        return .object(body)
    }

    /// Opens the stream. A connection that drops before any byte arrives (nothing was streamed
    /// yet) is tried once more after a short pause; no connection at all fails at once.
    private static func connect(_ session: URLSession, _ request: URLRequest) async throws -> (URLSession.AsyncBytes, URLResponse) {
        for attempt in 1...2 {
            do {
                return try await session.bytes(for: request)
            } catch let error as URLError where attempt == 1 && error.code != .notConnectedToInternet && error.code != .cancelled {
                #if DEBUG
                print("FITME-NETWORK retry after \(error.code.rawValue): \(error.localizedDescription)")
                #endif
                try await Task.sleep(nanoseconds: 800_000_000)
            } catch {
                #if DEBUG
                print("FITME-NETWORK failed: \(error)")
                #endif
                throw ChatGPTError.network
            }
        }
        throw ChatGPTError.network
    }

    private func stream(instructions: String, items: [JSONValue], tools: [ToolSpec], toolChoice: ToolChoice,
                        retryAuth: Bool, retryTransient: Bool = true,
                        continuation: AsyncThrowingStream<AgentEvent, Error>.Continuation) async throws {
        let token = try await account.accessToken()
        let withReasoning = !Self.encryptedReasoningUnsupported
        let body = Self.agentBody(model: modelSlug, instructions: instructions, items: items, tools: tools,
                                  toolChoice: toolChoice, encryptedReasoning: withReasoning)
        var request = URLRequest(url: URL(string: "\(ChatGPTAccount.resource)/responses")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: body.any)

        let started = Date()
        let (bytes, response) = try await Self.connect(account.urlSession, request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let error = await Self.readError(bytes, status: status)
            if error == .expired, retryAuth {
                account.markAccessTokenStale()
                return try await stream(instructions: instructions, items: items, tools: tools, toolChoice: toolChoice,
                                        retryAuth: false, continuation: continuation)
            }
            if status == 400, case .server(_, let message) = error {
                if withReasoning, message.localizedCaseInsensitiveContains("encrypted_content") || message.localizedCaseInsensitiveContains("include") {
                    Self.encryptedReasoningUnsupported = true
                    return try await stream(instructions: instructions, items: items.filter { $0["type"]?.stringValue != "reasoning" },
                                            tools: tools, toolChoice: toolChoice, retryAuth: retryAuth, continuation: continuation)
                }
                if !tools.isEmpty, message.localizedCaseInsensitiveContains("tool") {
                    throw ChatGPTError.unsupported("tools")
                }
            }
            throw error
        }

        var parser = ResponsesStreamParser()
        var firstOutput: Date?
        do {
            for try await line in bytes.lines {
                try Task.checkCancellation()
                for event in try parser.consume(line) {
                    if case .completed(var turn) = event {
                        turn.firstOutputMs = firstOutput.map { Self.ms(started, $0) }
                        turn.totalMs = Self.ms(started, Date())
                        CoachUsageLog.shared.record(mode: mode, model: modelSlug, turn: turn)
                        continuation.yield(.completed(turn))
                        return
                    }
                    if firstOutput == nil { firstOutput = Date() }
                    continuation.yield(event)
                }
            }
            for event in try parser.finish() {
                if case .completed(var turn) = event {
                    turn.firstOutputMs = firstOutput.map { Self.ms(started, $0) }
                    turn.totalMs = Self.ms(started, Date())
                    CoachUsageLog.shared.record(mode: mode, model: modelSlug, turn: turn)
                    continuation.yield(.completed(turn))
                    return
                }
                continuation.yield(event)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let mapped = (error as? ChatGPTError) ?? .network
            // A stream that failed before anything reached the screen is tried once more: the
            // server's own "failed" events and dropped connections are usually momentary.
            if retryTransient, firstOutput == nil, Self.isTransient(mapped) {
                #if DEBUG
                print("FITME-NETWORK stream retry after \(mapped)")
                #endif
                try await Task.sleep(nanoseconds: 1_000_000_000)
                return try await stream(instructions: instructions, items: items, tools: tools, toolChoice: toolChoice,
                                        retryAuth: retryAuth, retryTransient: false, continuation: continuation)
            }
            throw mapped
        }
        throw ChatGPTError.incomplete
    }

    /// Errors worth one more try: connection drops, cut-off streams and generic server failures
    /// (not sign-in, usage limits, refusals or unsupported features).
    nonisolated static func isTransient(_ error: ChatGPTError) -> Bool {
        switch error {
        case .network, .incomplete: return true
        case .server(let code, _):
            return code == nil || ["server_error", "internal_error", "server_is_overloaded", "rate_limit_exceeded"].contains(code!)
        default: return false
        }
    }

    // MARK: Helpers

    private static func readError(_ bytes: URLSession.AsyncBytes, status: Int) async -> ChatGPTError {
        var raw = Data()
        do {
            for try await byte in bytes { raw.append(byte); if raw.count > 64 * 1024 { break } }
        } catch {}
        return ChatGPTError.from(json: try? JSONSerialization.jsonObject(with: raw), status: status)
    }

    private static func ms(_ from: Date, _ to: Date) -> Int { Int((to.timeIntervalSince(from) * 1000).rounded()) }
}

/// Reads Responses API server-sent events and collects the output text.
struct SSEParser {
    private(set) var text = ""
    /// Token counts from `response.completed`, when the server sent them.
    private(set) var usage: ResponseUsage?
    private var data = ""

    /// Feed one line. Returns the full text once `response.completed` arrives.
    mutating func consume(_ line: String) throws -> String? {
        if line.isEmpty { return try flush() }
        if line.hasPrefix("data:") {
            let value = line.dropFirst(5).drop { $0 == " " }
            data += data.isEmpty ? String(value) : "\n" + value
            // URLSession's `lines` drops blank lines, so handle each data line as a whole event.
            return try flush()
        }
        return nil
    }

    mutating func finish() throws -> String? { try flush() }

    private mutating func flush() throws -> String? {
        defer { data = "" }
        guard !data.isEmpty, data != "[DONE]",
              let obj = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any],
              let type = obj["type"] as? String else { return nil }
        switch type {
        case "response.output_text.delta":
            text += (obj["delta"] as? String) ?? ""
        case "response.refusal.delta", "response.refusal.done":
            throw ChatGPTError.badReply
        case "response.completed":
            if text.isEmpty, let full = Self.outputText(obj["response"]) { text = full }
            usage = ResponseUsage(json: JSONValue(any: (obj["response"] as? [String: Any])?["usage"]))
            return text
        case "response.failed":
            let detail = (obj["response"] as? [String: Any]) ?? obj
            throw ChatGPTError.from(json: detail, status: 200)
        case "error":
            throw ChatGPTError.from(json: ["error": obj], status: 200)
        case "response.incomplete":
            throw ChatGPTError.incomplete
        default:
            break
        }
        return nil
    }

    /// Output text from a full response object, if the deltas were missed.
    static func outputText(_ response: Any?) -> String? {
        guard let output = (response as? [String: Any])?["output"] as? [[String: Any]] else { return nil }
        let parts = output.flatMap { ($0["content"] as? [[String: Any]]) ?? [] }
            .filter { $0["type"] as? String == "output_text" }
            .compactMap { $0["text"] as? String }
        return parts.isEmpty ? nil : parts.joined()
    }
}
