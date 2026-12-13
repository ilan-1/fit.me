import Foundation
import Observation
import SwiftData

/// What Apple Health shows, summarised on the phone for the onboarding coach.
struct HealthSummary: Codable, Equatable {
    struct Activity: Codable, Equatable {
        var activity: String
        var sessionsLast28Days: Int
        var averageMinutes: Int
        enum CodingKeys: String, CodingKey {
            case activity
            case sessionsLast28Days = "sessions_last_28_days"
            case averageMinutes = "average_minutes"
        }
    }

    var connected: Bool
    var workouts: [Activity] = []
    var bodyMassKg: Double?

    enum CodingKeys: String, CodingKey {
        case connected, workouts
        case bodyMassKg = "body_mass_kg"
    }

    static let notConnected = HealthSummary(connected: false)

    static func from(_ workouts: [ImportedWorkout], bodyMassKg: Double?) -> HealthSummary {
        let groups = Dictionary(grouping: workouts, by: \.activityName)
        let list = groups.map { name, items in
            Activity(activity: name, sessionsLast28Days: items.count,
                     averageMinutes: items.map(\.durationMin).reduce(0, +) / max(items.count, 1))
        }.sorted { $0.sessionsLast28Days > $1.sessionsLast28Days }
        return HealthSummary(connected: true, workouts: list, bodyMassKg: bodyMassKg.map { ($0 * 10).rounded() / 10 })
    }

    @MainActor
    static func load(from health: HealthService, now: Date = .now) async -> HealthSummary {
        guard health.state == .asked else { return .notConnected }
        await health.refresh(now: now)
        let since = JournalCalendar.calendar.date(byAdding: .day, value: -28, to: now)!
        let workouts = (try? await health.workouts(since: since, now: now)) ?? []
        return from(workouts, bodyMassKg: health.recovery.bodyMassKg)
    }
}

/// One conversation turn as the model sends it.
struct InterviewReply: Codable {
    var message: String
    var exampleReplies: [String]
    var facts: OnboardingFacts

    enum CodingKeys: String, CodingKey {
        case message, facts
        case exampleReplies = "example_replies"
    }

    static func parse(_ text: String) throws -> InterviewReply {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = body.firstIndex(of: "{"), let end = body.lastIndex(of: "}") {
            body = String(body[start...end])
        }
        do {
            return try JSONDecoder().decode(InterviewReply.self, from: Data(body.utf8))
        } catch {
            throw ChatGPTError.badReply
        }
    }
}

/// Runs onboarding: the Apple Health step, the typed conversation with the coach,
/// building and validating the first week, and writing it to the journal when the
/// user accepts. Every turn is saved, so quitting halfway resumes where it stopped.
@MainActor
@Observable
final class OnboardingFlow {
    static let greeting = "Hi, I'm your coach. Let's talk for about five minutes about you, your week and what you want, then I'll propose a goal and your first week. First, can I read your Apple Health workouts, sleep and heart data? It lets me count your other sports and see how recovered you are."
    static let medicalLine = "Please check with your doctor before starting. I'll keep the first weeks easy."
    static let painLine = "Pain is different from effort, so I'll leave those movements out of your plan. If it's sharp, swelling or getting worse, please check with a physio or doctor. I can't assess injuries."
    static let redFlagLine = "Chest pain, fainting or dizziness, unusual breathlessness or numbness need a doctor's check before you start training. If it's happening now, call your local emergency number."

    private(set) var messages: [OnboardingMessage] = []
    private(set) var facts = OnboardingFacts()
    private(set) var stage: OnboardingStage = .health
    private(set) var examples: [String] = []
    private(set) var proposal: PlanProposal?
    private(set) var isWaiting = false
    private(set) var isBuilding = false
    /// The last call failed; the user can retry.
    private(set) var error: String?

    var health = HealthSummary.notConnected
    var model: CoachModel
    var now: () -> Date = { AppClock.now }

    private let context: ModelContext
    private let record: OnboardingRecord

    init(context: ModelContext, model: CoachModel) {
        self.context = context
        self.model = model
        let existing = (try? context.fetch(FetchDescriptor<OnboardingRecord>(sortBy: [SortDescriptor(\.startedAt, order: .reverse)])))?
            .first { $0.completedAt == nil }
        if let existing {
            record = existing
        } else {
            record = OnboardingRecord(startedAt: .now)
            record.transcript = [OnboardingMessage(role: .app, text: Self.greeting)]
            context.insert(record)
            try? context.save()
        }
        messages = record.transcript
        facts = record.facts
        stage = record.stage == .done ? .chat : record.stage
        proposal = record.proposal
    }

    var openTopics: [OnboardingTopic] { facts.openTopics }
    var answeredCount: Int { OnboardingTopic.allCases.count - openTopics.count }
    var canBuildPlan: Bool { facts.isComplete && !isWaiting && !isBuilding }
    /// The last turn failed and is waiting for a retry.
    var needsRetry: Bool { error != nil }

    // MARK: Apple Health step

    /// The user answered the Apple Health question. Starts the conversation.
    func answerHealth(connected: Bool, summary: HealthSummary) async {
        guard stage == .health else { return }
        health = summary
        messages.append(OnboardingMessage(role: .user, text: connected ? "Connect Apple Health" : "Not now"))
        stage = .chat
        save()
        await coachTurn()
    }

    // MARK: Conversation

    func send(_ text: String) async {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, !isWaiting, !isBuilding, stage == .chat else { return }
        messages.append(OnboardingMessage(role: .user, text: typed))
        examples = []
        if CoachSafety.classify(typed) == .redFlag {
            messages.append(OnboardingMessage(role: .app, text: Self.redFlagLine))
        }
        save()
        await coachTurn()
    }

    private enum Failed { case turn, plan }
    private var failed: Failed?

    func retry() async {
        switch failed {
        case .turn: await coachTurn()
        case .plan: await buildPlan(change: pendingChange, isRetry: true)
        case nil: break
        }
    }

    private func coachTurn() async {
        isWaiting = true
        error = nil
        failed = nil
        defer { isWaiting = false }
        do {
            let raw = try await model.complete(instructions: OnboardingPrompt.interviewInstructions,
                                               input: interviewRequest(), schema: OnboardingPrompt.interviewSchema)
            let reply = try InterviewReply.parse(raw)
            let before = facts
            facts = facts.merged(with: reply.facts)
            let message = reply.message.trimmingCharacters(in: .whitespacesAndNewlines)
            messages.append(OnboardingMessage(role: .coach, text: message.isEmpty ? "Tell me more." : message))
            if facts.medicalFlag == true, before.medicalFlag != true {
                messages.append(OnboardingMessage(role: .app, text: Self.medicalLine))
            }
            if OnboardingFacts.has(facts.painfulMovements), !OnboardingFacts.has(before.painfulMovements) {
                messages.append(OnboardingMessage(role: .app, text: Self.painLine))
            }
            examples = Array(reply.exampleReplies.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }.prefix(3))
            save()
        } catch {
            self.error = error.localizedDescription
            failed = .turn
        }
    }

    // MARK: First week

    private var pendingChange: String?

    /// Asks the model for the plan, validates it, sends errors back once, then shows it.
    /// With `change`, the user saw the proposal and asked for that change in words.
    func buildPlan(change: String? = nil, isRetry: Bool = false) async {
        guard !isBuilding, !isWaiting else { return }
        let change = change?.trimmingCharacters(in: .whitespacesAndNewlines)
        isBuilding = true
        error = nil
        failed = nil
        pendingChange = change
        defer { isBuilding = false }
        if let change, !change.isEmpty, !isRetry {
            messages.append(OnboardingMessage(role: .user, text: change))
            save()
        }
        let validator = PlanValidator(catalog: catalogItems(), allowedDates: planDays().map(\.date))
        var errors: [String] = []
        do {
            for attempt in 0..<2 {
                let raw = try await model.complete(
                    instructions: OnboardingPrompt.planInstructions,
                    input: planRequest(change: change, errors: errors), schema: OnboardingPrompt.planSchema
                )
                let result = validator.validate(try PlanProposal.parse(raw))
                if result.isValid {
                    proposal = result.proposal
                    stage = .proposal
                    pendingChange = nil
                    save()
                    return
                }
                errors = result.errors
                if attempt == 1 {
                    self.error = "The coach's plan didn't pass the app's checks: \(errors.prefix(2).joined(separator: " ")) Try again."
                    failed = .plan
                }
            }
        } catch {
            self.error = error.localizedDescription
            failed = .plan
        }
    }

    /// Shows the last proposal again after going back to the chat.
    func showProposal() {
        guard proposal != nil, !isBuilding else { return }
        stage = .proposal
        save()
    }

    /// Back to the conversation from the proposal, to add or correct something.
    func backToChat() {
        stage = .chat
        examples = []
        save()
    }

    /// The user tapped Looks good. Writes the plan and finishes onboarding.
    func accept(aboutYou: String) {
        guard var p = proposal else { return }
        let edited = aboutYou.trimmingCharacters(in: .whitespacesAndNewlines)
        if !edited.isEmpty { p.aboutYou = edited }
        let journal = Journal(context: context, now: now)
        journal.applyOnboarding(p, facts: facts)
        record.proposal = p
        record.completedAt = now()
        record.stage = .done
        stage = .done
        try? context.save()
    }

    // MARK: Requests

    struct PlanDay: Encodable {
        var date: String
        var weekday: String
        var isoWeekday: Int
        enum CodingKeys: String, CodingKey {
            case date, weekday
            case isoWeekday = "iso_weekday"
        }
    }

    /// Today and the six days after it.
    func planDays() -> [PlanDay] {
        let cal = JournalCalendar.calendar
        let today = cal.startOfDay(for: now())
        return (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: today) }.map { d in
            let weekday = cal.component(.weekday, from: d) // 1 Sunday … 7 Saturday
            return PlanDay(date: Self.day.string(from: d), weekday: Self.weekdayName.string(from: d),
                           isoWeekday: weekday == 1 ? 7 : weekday - 1)
        }
    }

    private struct Line: Encodable {
        var role: String
        var text: String
    }

    private func transcriptLines(limit: Int) -> [Line] {
        messages.suffix(limit).map { Line(role: $0.role == .user ? "user" : "coach", text: $0.text) }
    }

    private struct InterviewRequest: Encodable {
        var today: String
        var appleHealth: HealthSummary
        var factsSoFar: OnboardingFacts
        var topicsOpen: [String]
        var transcript: [Line]
        enum CodingKeys: String, CodingKey {
            case today, transcript
            case appleHealth = "apple_health"
            case factsSoFar = "facts_so_far"
            case topicsOpen = "topics_open"
        }
    }

    func interviewRequest() -> String {
        let d = now()
        let body = InterviewRequest(
            today: "\(Self.day.string(from: d)) (\(Self.weekdayName.string(from: d)))",
            appleHealth: health, factsSoFar: facts, topicsOpen: openTopics.map(\.rawValue),
            transcript: transcriptLines(limit: 40)
        )
        return Self.encode(body)
    }

    private struct CatalogLine: Encodable {
        var key: String
        var name: String
        var pattern: String
        var equipment: [String]
        var perSide: Bool
        var bodyweight: Bool
        /// strength, mobility, stretch or cardio: which part of a session it belongs in.
        var kind: String
        enum CodingKeys: String, CodingKey {
            case key, name, pattern, equipment, bodyweight, kind
            case perSide = "per_side"
        }
    }

    private struct PlanRequest: Encodable {
        var today: String
        var planDays: [PlanDay]
        var facts: OnboardingFacts
        var appleHealth: HealthSummary
        var catalog: [CatalogLine]
        var transcript: [Line]
        var previousProposal: PlanProposal?
        var changeRequest: String?
        var validationErrors: [String]?
        enum CodingKeys: String, CodingKey {
            case today, facts, catalog, transcript
            case planDays = "plan_days"
            case appleHealth = "apple_health"
            case previousProposal = "previous_proposal"
            case changeRequest = "change_request"
            case validationErrors = "validation_errors"
        }
    }

    func planRequest(change: String?, errors: [String]) -> String {
        let available = Set((facts.equipment ?? []) + ["bodyweight"])
        let lines = catalogItems().values
            .filter { Set($0.equipment).isSubset(of: available) }
            .sorted { $0.key < $1.key }
            .map { CatalogLine(key: $0.key, name: $0.name, pattern: $0.movementPattern, equipment: $0.equipment,
                               perSide: $0.isPerSide, bodyweight: $0.isBodyweight, kind: $0.kind.rawValue) }
        let hasChange = !(change ?? "").isEmpty
        let body = PlanRequest(
            today: Self.day.string(from: now()), planDays: planDays(), facts: facts, appleHealth: health,
            catalog: lines, transcript: transcriptLines(limit: 60),
            previousProposal: hasChange ? proposal : nil, changeRequest: hasChange ? change : nil,
            validationErrors: errors.isEmpty ? nil : errors
        )
        return Self.encode(body)
    }

    private func catalogItems() -> [String: CatalogItem] {
        let all = ExerciseCatalog.ensure(in: context).filter { !$0.value.isCustom }
        return all.mapValues(CatalogItem.init)
    }

    // MARK: Saving

    private func save() {
        record.transcript = messages
        record.facts = facts
        record.stage = stage
        record.proposal = proposal
        try? context.save()
    }

    private static func encode<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    static let day: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .iso8601)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static let weekdayName: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "EEEE"
        return f
    }()
}
