import Foundation
import SwiftData

/// The one continuous conversation with the coach. Every Responses item of every turn is
/// kept, so the history replays exactly (`store: false` means ChatGPT keeps nothing).
@Model
final class CoachThread {
    @Attribute(.unique) var id: UUID
    var createdAt: Date
    var title: String
    /// Rolling summary of folded older turns (written from step 7 on).
    var summary: String
    var summaryThroughItemID: UUID?

    @Relationship(deleteRule: .cascade, inverse: \CoachItem.thread)
    var items: [CoachItem]

    init(id: UUID = UUID(), createdAt: Date = .now, title: String = "Coach") {
        self.id = id
        self.createdAt = createdAt
        self.title = title
        self.summary = ""
        self.items = []
    }
}

enum CoachItemKind: String, Codable {
    case user
    case assistant
    case reasoning
    case functionCall = "function_call"
    case functionOutput = "function_output"
    case summary
}

/// One Responses item in the thread.
@Model
final class CoachItem {
    @Attribute(.unique) var id: UUID
    var thread: CoachThread?
    var at: Date
    /// Order within the thread; dates can tie.
    var seq: Int
    var kindRaw: String
    /// The item exactly as it is sent back to the model.
    var payloadJSON: String
    /// The workout this item belongs to, for workout segments (step 8).
    var sessionID: UUID?
    /// The exercise that was on screen in that workout; nil for chat and for older items.
    var entryID: UUID?
    /// "chat", "workout" or "review".
    var modeRaw: String
    /// Items of one user turn share this id.
    var turnID: UUID
    /// The app's own safety exchange (pain or red flag), answered without the model.
    var isSafety: Bool

    init(id: UUID = UUID(), at: Date = .now, seq: Int, kind: CoachItemKind, payload: JSONValue,
         mode: String = "chat", turnID: UUID, sessionID: UUID? = nil, entryID: UUID? = nil, isSafety: Bool = false) {
        self.id = id
        self.at = at
        self.seq = seq
        self.kindRaw = kind.rawValue
        self.payloadJSON = payload.jsonText
        self.modeRaw = mode
        self.turnID = turnID
        self.sessionID = sessionID
        self.entryID = entryID
        self.isSafety = isSafety
    }

    var kind: CoachItemKind { CoachItemKind(rawValue: kindRaw) ?? .assistant }
    var payload: JSONValue { JSONValue.parse(payloadJSON) ?? .null }

    /// The kind of a Responses item.
    static func kind(of item: JSONValue) -> CoachItemKind {
        switch item["type"]?.stringValue {
        case "reasoning": return .reasoning
        case "function_call": return .functionCall
        case "function_call_output": return .functionOutput
        default: return item["role"]?.stringValue == "user" ? .user : .assistant
        }
    }

    /// Visible text of a user or assistant message item.
    var text: String? {
        guard kind == .user || kind == .assistant else { return nil }
        let p = payload
        if let s = p["content"]?.stringValue { return s }
        let parts = (p["content"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }
        return parts.isEmpty ? nil : parts.joined()
    }
}

/// Reads and writes the coach thread, and builds the history that goes to the model.
@MainActor
struct CoachThreadStore {
    let context: ModelContext

    /// Turns sent whole; older ones are left out until the summary arrives (step 7).
    nonisolated static let replayTurns = 30
    /// Tool outputs older than this many turns are shortened to save tokens.
    nonisolated static let fullToolOutputTurns = 3
    nonisolated static let omittedOutput = #"{"omitted":"older tool output, call the tool again if you need it"}"#
    /// Skills are long and never change: earlier turns' copies are always left out.
    nonisolated static let omittedSkill = #"{"omitted":"skill text from an earlier turn, load it again if you need it"}"#

    /// The thread, created on first use.
    func thread() -> CoachThread {
        if let t = try? context.fetch(FetchDescriptor<CoachThread>(sortBy: [SortDescriptor(\.createdAt)])).first { return t }
        let t = CoachThread()
        context.insert(t)
        try? context.save()
        return t
    }

    func items() -> [CoachItem] {
        thread().items.sorted { $0.seq < $1.seq }
    }

    @discardableResult
    func append(_ payloads: [JSONValue], turnID: UUID, mode: String = "chat", isSafety: Bool = false, at: Date = .now,
                sessionID: UUID? = nil, entryID: UUID? = nil) -> [CoachItem] {
        let t = thread()
        var seq = (t.items.map(\.seq).max() ?? 0)
        let made = payloads.map { p -> CoachItem in
            seq += 1
            let item = CoachItem(at: at, seq: seq, kind: CoachItem.kind(of: p), payload: p, mode: mode,
                                 turnID: turnID, sessionID: sessionID, entryID: entryID, isSafety: isSafety)
            item.thread = t
            context.insert(item)
            return item
        }
        try? context.save()
        return made
    }

    /// Removes a whole turn (used to retry a failed one).
    func remove(turnID: UUID) {
        for item in thread().items where item.turnID == turnID { context.delete(item) }
        try? context.save()
    }

    func clear() {
        for item in thread().items { context.delete(item) }
        try? context.save()
    }

    /// The history to send before a new user message: the last `replayTurns` turns, reasoning
    /// left out (it only matters inside the turn that made it), older tool outputs shortened.
    func replay(maxTurns: Int = replayTurns, fullOutputs: Int = fullToolOutputTurns) -> [JSONValue] {
        Self.replay(items(), maxTurns: maxTurns, fullOutputs: fullOutputs)
    }

    nonisolated static func replay(_ items: [CoachItem], maxTurns: Int, fullOutputs: Int) -> [JSONValue] {
        var turnOrder: [UUID] = []
        for item in items where !turnOrder.contains(item.turnID) { turnOrder.append(item.turnID) }
        let kept = Array(turnOrder.suffix(maxTurns))
        let full = Set(kept.suffix(fullOutputs))
        let keptSet = Set(kept)
        let skillCalls = Set(items.filter { $0.kind == .functionCall && $0.payload["name"]?.stringValue == "load_skill" }
            .compactMap { $0.payload["call_id"]?.stringValue })
        return items.compactMap { item -> JSONValue? in
            guard keptSet.contains(item.turnID), item.kind != .reasoning, item.kind != .summary else { return nil }
            if item.kind == .functionOutput, case .object(var o) = item.payload {
                if skillCalls.contains(o["call_id"]?.stringValue ?? "") {
                    o["output"] = .string(omittedSkill)
                    return .object(o)
                }
                if !full.contains(item.turnID) {
                    o["output"] = .string(omittedOutput)
                    return .object(o)
                }
            }
            return item.payload
        }
    }

    // MARK: Old chat file

    static let migratedKey = "coach.thread.migratedLegacyChat"

    /// Copies the Coach tab's old JSON history into the thread once. The file stays, so the
    /// basic coach (models without tools) keeps its own history.
    func migrateLegacyChat(from url: URL?, defaults: UserDefaults = .standard) {
        guard let url, !defaults.bool(forKey: Self.migratedKey) else { return }
        defer { defaults.set(true, forKey: Self.migratedKey) }
        guard items().isEmpty, let data = try? Data(contentsOf: url),
              let messages = try? JSONDecoder().decode([CoachChatMessage].self, from: data), !messages.isEmpty else { return }
        var turn = UUID()
        for m in messages {
            if m.role == .user { turn = UUID() }
            let payload = m.role == .user ? ResponseItem.user(m.text) : ResponseItem.assistant(m.text)
            append([payload], turnID: turn, isSafety: m.isSafety, at: m.at)
        }
    }
}
