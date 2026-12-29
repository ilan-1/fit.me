import Foundation

/// Tokens and timing of one model call made by a scenario or live probe.
struct CoachUsage {
    var scenarioID: String
    var model: String
    var usage: ResponseUsage
    /// Function calls the model made in this call.
    var toolCalls: Int
    /// Milliseconds to the first streamed output, and to completion.
    var firstOutputMs: Int?
    var latencyMs: Int
}

/// Token use of model calls, kept in memory while a scenario or live probe runs. The app itself
/// records nothing.
@MainActor
final class CoachUsageLog {
    static var shared = CoachUsageLog()

    /// Calls are recorded only while set, under this id.
    var scenarioID: String?
    private var all: [CoachUsage] = []

    func record(model: String, turn: ResponseTurn) {
        guard let scenarioID, let usage = turn.usage else { return }
        all.append(CoachUsage(scenarioID: scenarioID, model: model, usage: usage, toolCalls: turn.toolCalls.count,
                              firstOutputMs: turn.firstOutputMs, latencyMs: turn.totalMs ?? 0))
    }

    /// Records under a scenario id, oldest first.
    func records(scenarioID id: String) -> [CoachUsage] { all.filter { $0.scenarioID == id } }
}
