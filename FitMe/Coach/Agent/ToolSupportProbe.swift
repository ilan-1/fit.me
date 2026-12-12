import Foundation

/// Whether a model can run the agent coach (function calls over streamed Responses).
enum ToolSupport: String, Codable, Equatable {
    case supported
    /// The model answers but refuses tools: it gets the basic coach (today's snapshot path).
    case unsupported
    /// Not checked yet, or the check couldn't reach ChatGPT.
    case unknown

    var label: String {
        switch self {
        case .supported: "Tools"
        case .unsupported: "Basic coach"
        case .unknown: "Not checked"
        }
    }
}

/// One test call per model: ask for a forced call to a tiny echo tool. The answer is kept per
/// model slug, so the picker can mark models without tools as "basic coach".
@MainActor
enum ToolSupportProbe {
    static let toolName = "probe_echo"

    static let tool = ToolSpec(
        name: toolName,
        description: "Connectivity check. Echoes the value back.",
        parameters: ["type": "object",
                     "properties": ["value": ["type": "string"]],
                     "required": ["value"],
                     "additionalProperties": false]
    )

    struct Result: Equatable {
        var support: ToolSupport
        var detail: String
    }

    static func key(_ slug: String) -> String { "coach.toolSupport.\(slug)" }

    static func cached(for slug: String, defaults: UserDefaults = .standard) -> ToolSupport {
        defaults.string(forKey: key(slug)).flatMap(ToolSupport.init(rawValue:)) ?? .unknown
    }

    static func store(_ support: ToolSupport, for slug: String, defaults: UserDefaults = .standard) {
        if support == .unknown { defaults.removeObject(forKey: key(slug)) } else { defaults.set(support.rawValue, forKey: key(slug)) }
    }

    /// Runs the check against `model` and saves a definite answer for `slug`.
    @discardableResult
    static func probe(model: CoachModel, slug: String, defaults: UserDefaults = .standard) async -> Result {
        let result = await check(model)
        store(result.support, for: slug, defaults: defaults)
        return result
    }

    static func check(_ model: CoachModel) async -> Result {
        do {
            var turn: ResponseTurn?
            for try await event in model.respond(
                instructions: "You are a connectivity check. Call the \(toolName) tool with value \"ok\". Do not write anything else.",
                items: [ResponseItem.user("Run the check.")],
                tools: [tool],
                toolChoice: .function(toolName)
            ) {
                if case .completed(let t) = event { turn = t }
            }
            if let call = turn?.toolCalls.first(where: { $0.name == toolName }) {
                return Result(support: .supported, detail: "Called \(toolName) with \(call.arguments).")
            }
            return Result(support: .unsupported, detail: "Answered without calling the tool.")
        } catch ChatGPTError.unsupported(let what) {
            return Result(support: .unsupported, detail: "ChatGPT doesn't support \(what) for this model.")
        } catch let error as ChatGPTError {
            if case .server(_, let message) = error, message.localizedCaseInsensitiveContains("tool") {
                return Result(support: .unsupported, detail: message)
            }
            return Result(support: .unknown, detail: error.localizedDescription)
        } catch {
            return Result(support: .unknown, detail: error.localizedDescription)
        }
    }
}
