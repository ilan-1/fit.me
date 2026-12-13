import Foundation

/// A tool the app runs on the phone when the model calls it.
struct AgentTool {
    var spec: ToolSpec
    /// Offered to the model only after a tool of this name was called in the same turn
    /// (a write tool that needs its read first), so other turns don't pay for its schema.
    var unlockedBy: String? = nil
    /// Returns the output text the model reads (usually JSON). Thrown errors go back to the
    /// model as `{"error": "..."}` so it can recover.
    var run: @MainActor (ToolCall) async throws -> String
}

/// What one turn of the loop reports, in order.
enum ToolLoopEvent: Equatable {
    case textDelta(String)
    case toolCall(ToolCall)
    case toolResult(callID: String, name: String, output: String)
    /// One model call finished (a turn makes one per step).
    case step(Int, ResponseUsage?)
    case finished(ToolLoopResult)
}

struct ToolLoopResult: Equatable {
    /// The final reply text.
    var text: String
    /// Everything this turn added after the input items: the model's output items (reasoning,
    /// calls, messages) and the tool outputs, ready to append to the history.
    var newItems: [JSONValue]
    var steps: Int
    var toolCalls: [ToolCall]
    var usage: ResponseUsage
    /// True when the step limit forced a text answer.
    var hitStepLimit: Bool
}

/// The function-call loop: call the model, run the tools it asks for, send the outputs back,
/// repeat until it answers in text. After `maxSteps - 1` tool rounds the last call goes out
/// with `tool_choice: none`, so a turn always ends with a reply.
@MainActor
struct ToolLoop {
    var model: CoachModel
    var instructions: String
    var tools: [AgentTool]
    var maxSteps = 8

    func run(history: [JSONValue]) -> AsyncThrowingStream<ToolLoopEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task { @MainActor in
                do {
                    let result = try await loop(history: history) { continuation.yield($0) }
                    continuation.yield(.finished(result))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Runs the whole turn and returns the result; `emit` sees each event as it happens.
    func loop(history: [JSONValue], emit: (ToolLoopEvent) -> Void = { _ in }) async throws -> ToolLoopResult {
        var items = history
        var newItems: [JSONValue] = []
        var calls: [ToolCall] = []
        var usage = ResponseUsage()
        var step = 0
        while step < max(1, maxSteps) {
            step += 1
            try Task.checkCancellation()
            let called = Set(calls.map(\.name))
            let specs = tools.filter { $0.unlockedBy == nil || called.contains($0.unlockedBy!) }.map(\.spec)
            let last = step == max(1, maxSteps)
            let choice: ToolChoice = (last || specs.isEmpty) ? .none : .auto
            var turn: ResponseTurn?
            for try await event in model.respond(instructions: instructions, items: items, tools: specs, toolChoice: choice) {
                switch event {
                case .textDelta(let delta): emit(.textDelta(delta))
                case .toolCallStarted: break
                case .completed(let t): turn = t
                }
            }
            guard let turn else { throw ChatGPTError.incomplete }
            usage = usage + (turn.usage ?? ResponseUsage())
            emit(.step(step, turn.usage))
            items += turn.items
            newItems += turn.items

            // With tool_choice none the model can't call; ignore any stray call on the last step.
            let toRun = last ? [] : turn.toolCalls
            if toRun.isEmpty {
                return ToolLoopResult(text: turn.text, newItems: newItems, steps: step, toolCalls: calls,
                                      usage: usage, hitStepLimit: last && !calls.isEmpty)
            }
            for call in toRun {
                try Task.checkCancellation()
                calls.append(call)
                emit(.toolCall(call))
                let output = await output(for: call)
                emit(.toolResult(callID: call.callID, name: call.name, output: output))
                let item = ResponseItem.functionOutput(callID: call.callID, output: output)
                items.append(item)
                newItems.append(item)
            }
        }
        throw ChatGPTError.incomplete
    }

    private func output(for call: ToolCall) async -> String {
        guard let tool = tools.first(where: { $0.spec.name == call.name }) else {
            return JSONValue.object(["error": .string("Unknown tool \(call.name).")]).jsonText
        }
        do {
            return try await tool.run(call)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            return JSONValue.object(["error": .string(message)]).jsonText
        }
    }
}
