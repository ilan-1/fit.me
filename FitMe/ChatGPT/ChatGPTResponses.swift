import Foundation

/// Anything that can turn coach instructions and a request into the model's JSON text.
/// The app uses ChatGPT; tests use a stub.
@MainActor
protocol CoachModel {
    func complete(instructions: String, input: String, schema: [String: Any]) async throws -> String
}

/// Calls the public Responses API with the signed-in account's token. Sign in with
/// ChatGPT requires `store: false` and `stream: true`, and success only counts once
/// `response.completed` arrives.
@MainActor
struct ChatGPTResponses: CoachModel {
    let account: ChatGPTAccount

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
            "model": account.activeModel,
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

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do { (bytes, response) = try await account.urlSession.bytes(for: request) } catch { throw ChatGPTError.network }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var raw = Data()
            for try await byte in bytes { raw.append(byte); if raw.count > 64 * 1024 { break } }
            let error = ChatGPTError.from(json: try? JSONSerialization.jsonObject(with: raw), status: status)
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
        do {
            for try await line in bytes.lines {
                if let done = try parser.consume(line) { return done }
            }
        } catch let error as ChatGPTError {
            throw error
        } catch {
            throw ChatGPTError.network
        }
        if let done = try parser.finish() { return done }
        throw ChatGPTError.incomplete
    }
}

/// Reads Responses API server-sent events and collects the output text.
struct SSEParser {
    private(set) var text = ""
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
