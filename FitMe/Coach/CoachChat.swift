import Foundation
import Observation
import SwiftData

/// One message in the Coach tab.
struct CoachChatMessage: Identifiable, Codable, Equatable {
    enum Role: String, Codable { case user, coach }

    var id = UUID()
    var role: Role
    var text: String
    var at: Date
    var suggestions: [CoachChatSuggestion] = []
    /// Index of the suggestion the user applied, and what the app did.
    var applied: [Int: String] = [:]
    var quickReplies: [String] = []
    var isSafety = false
    /// The agent coach's turn this reply ends, so its proposal cards show under it.
    var turnID: UUID?
    /// The workout this message was sent during (step 8), for the workout's own segment.
    var sessionID: UUID?
    /// The exercise on screen when it was sent, so the reply shows under that exercise only.
    var entryID: UUID?
}

/// The slice of the journal one Coach tab request sends. The user's name is never sent.
struct CoachChatContext: Encodable {
    struct Request: Encodable {
        var text: String
        var localTime: String
    }

    struct Exercise: Encodable {
        var exercise: String
        var sets: String
    }

    struct Day: Encodable {
        var date: String
        var kind: String
        var title: String
        var status: String
        var exercises: [Exercise]
    }

    struct Best: Encodable {
        var exercise: String
        var bestSet: String
        var e1rmKg: Double
    }

    var goal: CoachContext.Goal?
    var request: Request
    var aboutYou: CoachContext.AboutYou?
    var thisWeek: [Day]
    var recentSessions: [Day]
    var bests: [Best]
    var loadAndRecovery: CoachContext.Recovery
    var reminders: [String]
    var conversation: [CoachContext.Turn]

    func json() -> String {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.withoutEscapingSlashes]
        func enc<T: Encodable>(_ value: T) -> String {
            (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
        }
        let blocks: [(String, String)] = [
            ("goal", enc(goal)),
            ("request", enc(request)),
            ("about_you", enc(aboutYou)),
            ("this_week", enc(thisWeek)),
            ("recent_sessions", enc(recentSessions)),
            ("bests", enc(bests)),
            ("load_and_recovery", enc(loadAndRecovery)),
            ("reminders", enc(reminders)),
            ("conversation", enc(conversation)),
        ]
        return "{" + blocks.map { "\"\($0.0)\":\($0.1)" }.joined(separator: ",") + "}"
    }
}

/// The Coach tab conversation: builds each request from the journal, calls the model,
/// keeps the history on the phone and applies a suggestion only when the user taps it.
@MainActor
@Observable
final class CoachChat {
    private(set) var messages: [CoachChatMessage] = []
    private(set) var isWaiting = false
    private(set) var error: String?

    private let context: ModelContext
    private let model: CoachModel
    private let storeURL: URL?
    var now: () -> Date = { AppClock.now }

    init(context: ModelContext, model: CoachModel, storeURL: URL? = CoachChat.defaultStoreURL) {
        self.context = context
        self.model = model
        self.storeURL = storeURL
        load()
    }

    nonisolated static var defaultStoreURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("coach-chat.json")
    }

    private var journal: Journal { Journal(context: context, now: now) }

    // MARK: Asking

    func send(_ raw: String, recovery: RecoverySnapshot) async {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isWaiting else { return }
        error = nil
        messages.append(CoachChatMessage(role: .user, text: text, at: now()))

        // Pain and red flags never wait on the network: the app owns that reply.
        switch CoachSafety.classify(text) {
        case .redFlag:
            messages.append(CoachChatMessage(role: .coach, text: CoachSafety.redFlagMessage, at: now(), isSafety: true))
            save()
            return
        case .pain:
            messages.append(CoachChatMessage(role: .coach, text: CoachSafety.chatPainMessage, at: now(), isSafety: true))
            save()
            return
        case .none:
            break
        }

        isWaiting = true
        defer { isWaiting = false }
        let request = buildContext(text: text, recovery: recovery)
        do {
            let raw = try await model.complete(instructions: CoachChatPrompt.instructions + CoachTone.current.promptLine,
                                               input: request.json(), schema: CoachChatPrompt.schema)
            let reply = try CoachChatReply.parse(raw)
            let safety = reply.safety != "none"
            messages.append(CoachChatMessage(
                role: .coach,
                text: safety ? (reply.safety == "red_flag" ? CoachSafety.redFlagMessage : CoachSafety.chatPainMessage) : reply.message,
                at: now(),
                suggestions: safety ? [] : reply.suggestions.filter { validate($0) != nil }.prefix(2).map { $0 },
                quickReplies: safety ? [] : reply.quickReplies,
                isSafety: safety
            ))
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "The coach couldn't answer. Check your connection and try again."
        }
        save()
    }

    /// Sends the last user message again after a failure.
    func retry(recovery: RecoverySnapshot) async {
        guard let last = messages.last, last.role == .user else { return }
        messages.removeLast()
        await send(last.text, recovery: recovery)
    }

    func clear() {
        messages = []
        error = nil
        save()
    }

    // MARK: Suggestions

    /// What applying a suggestion would do, or nil when it no longer fits the journal.
    enum Validated {
        case move(Session, to: Date)
        case reminder(day: Date, text: String)
        case aboutYou(String)
    }

    func validate(_ s: CoachChatSuggestion) -> Validated? {
        let cal = JournalCalendar.calendar
        let today = cal.startOfDay(for: now())
        switch s.kind {
        case .moveSession:
            guard let from = Self.date(s.sessionDate), let to = Self.date(s.newDate), to >= today,
                  to < cal.date(byAdding: .day, value: 14, to: today)!,
                  let session = journal.sessions(from: from, to: from.addingTimeInterval(86_400))
                    .first(where: { $0.kind == .gym && $0.status == .planned && !$0.isHidden }),
                  !cal.isDate(from, inSameDayAs: to)
            else { return nil }
            return .move(session, to: to)
        case .addReminder:
            guard let day = Self.date(s.day), day >= today,
                  let text = s.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, text.count <= 120
            else { return nil }
            return .reminder(day: day, text: text)
        case .updateAboutYou:
            guard let text = s.aboutYou?.trimmingCharacters(in: .whitespacesAndNewlines), text.count >= 20,
                  (try? context.fetch(FetchDescriptor<Profile>()).first) != nil
            else { return nil }
            return .aboutYou(text)
        }
    }

    /// Applies suggestion `index` of message `messageID`. Returns what was done, for the card.
    @discardableResult
    func apply(messageID: UUID, index: Int) -> String? {
        guard let m = messages.firstIndex(where: { $0.id == messageID }),
              messages[m].applied[index] == nil,
              messages[m].suggestions.indices.contains(index),
              let valid = validate(messages[m].suggestions[index]) else { return nil }
        let reason = messages[m].suggestions[index].reason ?? messages[m].suggestions[index].label
        let note: String
        switch valid {
        case .move(let session, let to):
            guard journal.moveSession(session, to: to, actor: .coach, reason: reason) else { return nil }
            note = "Moved \(session.title) to \(to.formatted(.dateTime.weekday(.wide).day().month()))"
        case .reminder(let day, let text):
            journal.addReminder(day: day, text: text, session: nil, coachRequestID: nil)
            note = "Reminder set for \(day.formatted(.dateTime.weekday(.wide).day().month()))"
        case .aboutYou(let text):
            journal.updateAboutYou(text)
            note = "About you updated"
        }
        try? context.save()
        messages[m].applied[index] = note
        save()
        return note
    }

    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let f = DateFormatter()
        f.calendar = JournalCalendar.calendar
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: String(text.prefix(10))).map { JournalCalendar.calendar.startOfDay(for: $0) }
    }

    // MARK: Context

    func buildContext(text: String, recovery: RecoverySnapshot) -> CoachChatContext {
        let cal = JournalCalendar.calendar
        let today = cal.startOfDay(for: now())
        let blocks = CoachBlocks(journal: journal, recovery: recovery, now: now())
        let profile = try? context.fetch(FetchDescriptor<Profile>()).first
        let schedule = journal.schedule()
        let weekStart = JournalCalendar.weekStart(for: today)
        let weekEnd = cal.date(byAdding: .day, value: 7, to: weekStart)!
        let since = cal.date(byAdding: .day, value: -21, to: today)!
        let recent = journal.sessions(from: since, to: weekStart)
            .filter { !$0.isHidden && $0.status.isFinished }
            .suffix(6)
        let catalog = Dictionary(((try? context.fetch(FetchDescriptor<FitMe.Exercise>())) ?? []).map { ($0.key, $0.name) }) { a, _ in a }
        let bests = Metrics.bests(journal.samples(before: now().addingTimeInterval(1)))
            .values.sorted { $0.value > $1.value }.prefix(8)
        let reminders = ((try? context.fetch(FetchDescriptor<CoachReminder>())) ?? [])
            .filter { !$0.isDone && $0.day >= today }
            .map { "\(CoachBlocks.day.string(from: $0.day)): \($0.text)" }
        let history = messages.dropLast().suffix(8)
        var turns: [CoachContext.Turn] = []
        var pendingUser: String?
        for m in history {
            if m.role == .user { pendingUser = m.text } else {
                turns.append(.init(user: pendingUser ?? "", coach: m.text))
                pendingUser = nil
            }
        }

        return CoachChatContext(
            goal: blocks.goal(),
            request: .init(text: text, localTime: Self.time.string(from: now())),
            aboutYou: profile.map {
                .init(aboutYou: $0.withoutName($0.aboutYou), experienceLevel: $0.experienceLevel,
                      gymDaysPerWeek: schedule?.gymDaysPerWeek, sessionLengthMin: schedule?.sessionLengthMin,
                      otherSports: schedule?.otherSports.map { $0.isMain ? "\($0.name) (main sport)" : $0.name } ?? [])
            },
            thisWeek: journal.sessions(from: weekStart, to: weekEnd).filter { !$0.isHidden }.map(day),
            recentSessions: recent.map(day),
            bests: bests.map {
                .init(exercise: catalog[$0.exerciseKey] ?? $0.exerciseKey, bestSet: Load.set($0.loadKg, $0.reps),
                      e1rmKg: ($0.value * 10).rounded() / 10)
            },
            loadAndRecovery: blocks.recovery(),
            reminders: reminders,
            conversation: turns
        )
    }

    private func day(_ s: Session) -> CoachChatContext.Day {
        .init(
            date: CoachBlocks.day.string(from: s.date), kind: s.kindRaw, title: s.activityType ?? s.title,
            status: s.statusRaw,
            exercises: s.orderedEntries.map { e in
                let sets = e.orderedSets.map { w in
                    let text = w.status == .done ? w.actualText
                        : w.status == .skipped ? "skipped" : "planned \(w.targetText)"
                    return w.setType == .warmUp ? "W \(text)" : text
                }
                let name = e.block == .main ? e.exerciseName : "\(e.block.label): \(e.exerciseName)"
                return .init(exercise: name, sets: sets.joined(separator: ", "))
            }
        )
    }

    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd'T'HH:mm (EEE)"
        return f
    }()

    // MARK: Storage

    private func load() {
        guard let storeURL, let data = try? Data(contentsOf: storeURL),
              let saved = try? JSONDecoder().decode([CoachChatMessage].self, from: data) else { return }
        messages = saved
    }

    private func save() {
        guard let storeURL else { return }
        let keep = Array(messages.suffix(100))
        try? FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(keep) { try? data.write(to: storeURL, options: .atomic) }
    }
}

extension CoachSafety {
    /// The Coach tab's pain reply: no training advice, see someone who can examine it.
    static let chatPainMessage = "I'm sorry it hurts. I won't suggest training around pain, because I can't assess injuries. Rest that area, and if the pain is sharp, swelling, or still there in a day or two, see a physio or doctor. Tell me what they say and I'll plan around it."
}
