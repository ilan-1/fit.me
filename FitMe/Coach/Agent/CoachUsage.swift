import Foundation
import Observation
import SwiftData

/// Tokens and timing of one model call, for the token and cost study.
@Model
final class CoachUsage {
    @Attribute(.unique) var id: UUID
    var at: Date
    /// What asked: "chat", "workout", "onboarding", "lab", "probe", "scenario".
    var mode: String
    /// Set when a scenario or live probe made the call.
    var scenarioID: String?
    var model: String
    var inputTokens: Int
    var cachedTokens: Int
    var outputTokens: Int
    var reasoningTokens: Int
    /// Function calls the model made in this call.
    var toolCalls: Int
    /// Milliseconds to the first streamed output, and to completion.
    var firstOutputMs: Int?
    var latencyMs: Int

    init(id: UUID = UUID(), at: Date = .now, mode: String, scenarioID: String? = nil, model: String,
         usage: ResponseUsage, toolCalls: Int, firstOutputMs: Int?, latencyMs: Int) {
        self.id = id
        self.at = at
        self.mode = mode
        self.scenarioID = scenarioID
        self.model = model
        self.inputTokens = usage.inputTokens
        self.cachedTokens = usage.cachedTokens
        self.outputTokens = usage.outputTokens
        self.reasoningTokens = usage.reasoningTokens
        self.toolCalls = toolCalls
        self.firstOutputMs = firstOutputMs
        self.latencyMs = latencyMs
    }

    var usage: ResponseUsage {
        ResponseUsage(inputTokens: inputTokens, cachedTokens: cachedTokens, outputTokens: outputTokens, reasoningTokens: reasoningTokens)
    }
}

/// Where model calls record their token use. It keeps its own small store
/// (`coach-usage.store`), apart from the journal, so logging never touches training data.
@MainActor
@Observable
final class CoachUsageLog {
    static var shared = CoachUsageLog()

    /// Tagged onto every record while set (scenario runs and live probes).
    var scenarioID: String?
    /// Records made since launch, newest last, for the Coach lab.
    private(set) var sinceLaunch: [CoachUsage] = []

    private let container: ModelContainer?

    init(inMemory: Bool = false) {
        let schema = Schema([CoachUsage.self])
        let config: ModelConfiguration
        if inMemory {
            config = ModelConfiguration("CoachUsage", schema: schema, isStoredInMemoryOnly: true)
        } else {
            let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
                .appendingPathComponent("coach-usage.store")
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            config = ModelConfiguration("CoachUsage", schema: schema, url: url)
        }
        container = try? ModelContainer(for: schema, configurations: config)
    }

    func record(mode: String, model: String, turn: ResponseTurn) {
        guard let usage = turn.usage else { return }
        let entry = CoachUsage(mode: mode, scenarioID: scenarioID, model: model, usage: usage,
                               toolCalls: turn.toolCalls.count, firstOutputMs: turn.firstOutputMs,
                               latencyMs: turn.totalMs ?? 0)
        sinceLaunch.append(entry)
        if sinceLaunch.count > 200 { sinceLaunch.removeFirst(sinceLaunch.count - 200) }
        guard let context = container?.mainContext else { return }
        context.insert(entry)
        try? context.save()
    }

    /// Saved records, newest first.
    func recent(limit: Int = 50, mode: String? = nil) -> [CoachUsage] {
        guard let context = container?.mainContext else { return [] }
        var descriptor = FetchDescriptor<CoachUsage>(sortBy: [SortDescriptor(\.at, order: .reverse)])
        if let mode { descriptor.predicate = #Predicate { $0.mode == mode } }
        descriptor.fetchLimit = limit
        return (try? context.fetch(descriptor)) ?? []
    }

    /// Records tagged with a scenario id, oldest first.
    func records(scenarioID id: String) -> [CoachUsage] {
        guard let context = container?.mainContext else { return [] }
        let target: String? = id
        let descriptor = FetchDescriptor<CoachUsage>(predicate: #Predicate { $0.scenarioID == target },
                                                     sortBy: [SortDescriptor(\.at)])
        return (try? context.fetch(descriptor)) ?? []
    }
}
