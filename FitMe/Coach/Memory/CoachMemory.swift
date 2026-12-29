import Foundation
import SwiftData

/// What the coach remembers between turns (step 7): lasting facts the user told it, and a rolling
/// summary of the conversation older than the replayed turns. Both go to the model in one
/// developer message right after the instructions.
@MainActor
struct CoachMemory {
    let context: ModelContext
    var now: () -> Date = { AppClock.now }

    /// Facts sent each turn, newest kept when there are more.
    static let maxFacts = 30

    func facts() -> [CoachMemoryFact] {
        let d = FetchDescriptor<CoachMemoryFact>(predicate: #Predicate { $0.isActive }, sortBy: [SortDescriptor(\.createdAt)])
        let today = JournalCalendar.calendar.startOfDay(for: now())
        return Array(((try? context.fetch(d)) ?? []).filter { $0.until.map { $0 >= today } ?? true }.suffix(Self.maxFacts))
    }

    /// The memory message, or nil when there is nothing to remember yet.
    func block() -> JSONValue? {
        let facts = facts()
        let summary = CoachThreadStore(context: context).thread().summary
        guard !facts.isEmpty || !summary.isEmpty else { return nil }
        var lines: [String] = []
        if !facts.isEmpty {
            lines.append("What you remember about the user (ref, date, fact):")
            lines += facts.map { "- \($0.ref) (\(JournalCalendar.ymd.string(from: $0.createdAt))): \($0.text)" }
        }
        if !summary.isEmpty {
            lines.append("Summary of the conversation before the messages below:")
            lines.append(summary)
        }
        return ["type": "message", "role": "developer", "content": [["type": "input_text", "text": .string(lines.joined(separator: "\n"))]]]
    }

    // MARK: Tools

    var tools: [AgentTool] {
        [
            AgentTool(spec: ToolSpec(
                name: "remember",
                description: "Saves one fact the user told you that changes how you coach them (an injury history, a preference, a constraint, a life event), as one short sentence. until: the last day it is true (yyyy-MM-dd) for something temporary, such as travel or a busy week; null when it lasts. Not for what the app already holds (sets, goal, gym days, a planned week) or passing moods. The user can see and delete facts in Settings.",
                parameters: ["type": "object", "additionalProperties": false, "required": ["fact", "category", "until"],
                             "properties": ["fact": ["type": "string"], "until": ["type": ["string", "null"]],
                                            "category": ["type": "string", "enum": .array(CoachMemoryFact.categories.map { .string($0) })]]])) { call in
                try remember(call.args).jsonText
            },
            AgentTool(spec: ToolSpec(
                name: "forget",
                description: "Forgets a remembered fact that is no longer true, by its ref (m:...).",
                parameters: ["type": "object", "additionalProperties": false, "required": ["ref"],
                             "properties": ["ref": ["type": "string"]]])) { call in
                try forget(call.args).jsonText
            },
        ]
    }

    func remember(_ args: JSONValue, turnID: UUID? = nil) throws -> JSONValue {
        let text = (args["fact"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 6, text.count <= 200 else { throw ToolInputError(message: "fact must be one short sentence.") }
        let category = CoachMemoryFact.categories.contains(args["category"]?.stringValue ?? "") ? args["category"]!.stringValue! : "other"
        let lower = text.lowercased()
        if let same = facts().first(where: { $0.text.lowercased() == lower }) {
            return ["status": "already_remembered", "ref": .string(same.ref)]
        }
        let fact = CoachMemoryFact(text: text, category: category, createdAt: now(), turnID: turnID,
                                   until: args["until"]?.stringValue.flatMap(JournalCalendar.parseDay))
        context.insert(fact)
        try? context.save()
        return ["status": "remembered", "ref": .string(fact.ref),
                "note": "Saved. Mention it in a few words only if it helps; the user can delete it in Settings."]
    }

    func forget(_ args: JSONValue) throws -> JSONValue {
        let ref = (args["ref"]?.stringValue ?? "").lowercased()
        guard let fact = facts().first(where: { $0.ref == ref }) else { throw ToolInputError(message: "No remembered fact with ref \(ref).") }
        fact.isActive = false
        fact.forgottenAt = now()
        try? context.save()
        return ["status": "forgotten", "ref": .string(ref)]
    }

    // MARK: Rolling summary

    /// Folds turns older than the replayed ones into the thread's summary, once at least `batch`
    /// of them are waiting, with one small model call. Returns whether it folded.
    @discardableResult
    func foldIfNeeded(model: CoachModel, keepTurns: Int = CoachThreadStore.replayTurns, batch: Int = 10) async -> Bool {
        let store = CoachThreadStore(context: context)
        let thread = store.thread()
        let items = store.items()
        var order: [UUID] = []
        for item in items where !order.contains(item.turnID) { order.append(item.turnID) }
        guard order.count > keepTurns else { return false }
        let older = order.dropLast(keepTurns)
        let throughSeq = thread.summaryThroughItemID.flatMap { id in items.first { $0.id == id }?.seq } ?? 0
        let waiting = older.filter { turn in items.contains { $0.turnID == turn && $0.seq > throughSeq } }
        guard waiting.count >= batch else { return false }
        let waitingSet = Set(waiting)
        let folded = items.filter { waitingSet.contains($0.turnID) && $0.seq > throughSeq }
        let transcript = folded.compactMap { item -> String? in
            guard let text = item.text, !text.isEmpty else { return nil }
            return "\(JournalCalendar.ymd.string(from: item.at)) \(item.kind == .user ? "User" : "Coach"): \(text.prefix(600))"
        }.joined(separator: "\n")
        guard !transcript.isEmpty, let last = folded.last else { return false }
        let input = """
        Summary so far:
        \(thread.summary.isEmpty ? "(none)" : thread.summary)

        Newer messages to fold in:
        \(transcript)
        """
        do {
            let out = try await model.complete(instructions: Self.summaryInstructions, input: input, schema: Self.summarySchema)
            guard let summary = JSONValue.parse(out)?["summary"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !summary.isEmpty else { return false }
            thread.summary = String(summary.prefix(2000))
            thread.summaryThroughItemID = last.id
            try? context.save()
            return true
        } catch {
            return false
        }
    }

    static let summaryInstructions = """
    You keep the running summary of a conversation between a user and their strength coach. Rewrite the \
    summary to include the newer messages. Keep what a coach needs later: the user's goals and reasons, \
    dates and events they mentioned, injuries and pain, preferences and constraints (days, equipment, time), \
    decisions and agreements, and what was planned or changed. Drop small talk and numbers the journal \
    already holds. Plain sentences, at most 200 words.
    """

    static let summarySchema: [String: Any] = [
        "type": "object", "additionalProperties": false, "required": ["summary"],
        "properties": ["summary": ["type": "string"]],
    ]
}
