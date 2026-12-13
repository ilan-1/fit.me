import Foundation
import SwiftData

/// Quick actions on the Ask coach card.
enum CoachChip: String, CaseIterable, Codable {
    case tooHard = "too_hard"
    case swap
    case shortOnTime = "short_on_time"
    case somethingHurts = "something_hurts"

    var label: String {
        switch self {
        case .tooHard: "Too hard"
        case .swap: "Swap exercise"
        case .shortOnTime: "Short on time"
        case .somethingHurts: "Something hurts"
        }
    }
}

/// Short ids the model uses for today's entries ("e1", "e2"…), in session order.
enum CoachIDs {
    static func entryID(_ position: Int) -> String { "e\(position + 1)" }

    static func entry(_ id: String?, in session: Session) -> ExerciseEntry? {
        guard let id, id.first == "e", let n = Int(id.dropFirst()) else { return nil }
        let entries = session.orderedEntries
        return entries.indices.contains(n - 1) ? entries[n - 1] : nil
    }

    static func id(of entry: ExerciseEntry, in session: Session) -> String? {
        session.orderedEntries.firstIndex { $0.id == entry.id }.map(entryID)
    }
}

/// The slice of the journal one in-workout request sends, about 2–4 KB of JSON.
/// Built on the phone; the model never queries the journal. The user's name is never sent.
struct CoachContext {
    struct Goal: Encodable {
        var statement: String
        /// "lift", "body" or "consistency".
        var kind: String = "lift"
        var exerciseKey: String?
        var targetLoadKg: Double?
        var targetReps: Int?
        var reviewDate: String
        /// "8 of 10 reps at 20 kg", computed on the phone.
        var progress: String?
    }

    struct Request: Encodable {
        var text: String?
        var quickAction: String?
        var localTime: String
    }

    struct AboutYou: Encodable {
        var aboutYou: String
        var experienceLevel: String
        var gymDaysPerWeek: Int?
        var sessionLengthMin: Int?
        var otherSports: [String]
    }

    struct Now: Encodable {
        var entryId: String?
        var exercise: String?
        var setLabel: String?
        var restSecondsLeft: Int?
        var minutesElapsed: Int
        var minutesPlanned: Int
    }

    struct SetInfo: Encodable {
        var label: String
        var type: String
        var index: Int
        var plannedLoadKg: Double
        var plannedReps: Int
        var targetLoadKg: Double
        var targetReps: Int
        var actualLoadKg: Double?
        var actualReps: Int?
        var repsInReserve: Int?
        /// Timed sets only (stretch holds, cardio): seconds instead of reps.
        var targetSeconds: Int?
        var actualSeconds: Int?
        var actualDistanceKm: Double?
        var status: String
        var skipReason: String?
    }

    struct Entry: Encodable {
        var entryId: String
        /// preWorkout, main, cardio or postWorkout.
        var block: String
        /// strength, mobility, stretch or cardio.
        var kind: String
        var note: String?
        var exerciseKey: String
        var exercise: String
        var swappedFrom: String?
        var perSide: Bool
        var bodyweight: Bool
        var restSeconds: Int
        var sets: [SetInfo]
    }

    struct Today: Encodable {
        var title: String
        var status: String
        var entries: [Entry]
    }

    struct PastSet: Encodable {
        var loadKg: Double
        var reps: Int
        var repsInReserve: Int?
    }

    struct PastSession: Encodable {
        var date: String
        var sets: [PastSet]
    }

    struct History: Encodable {
        var exerciseKey: String
        var bestE1rmKg: Double?
        var lastSessions: [PastSession]
    }

    struct DaySession: Encodable {
        var date: String
        var kind: String
        var title: String
        var status: String
        var durationMin: Int?
        var effort: Int?
    }

    struct Recovery: Encodable {
        var past7Days: [DaySession]
        var weeklyLoadLast7Days: Double
        var weeklyLoadAverage28Days: Double
        var sleepHoursLastNight: Double?
        var restingHeartRate: Double?
        var restingHeartRateBaseline: Double?
        var hrvMs: Double?
        var hrvBaselineMs: Double?
        var stepsToday: Double?
        var flags: [String]
    }

    struct Option: Encodable {
        var key: String
        var name: String
        var movementPattern: String
        var equipment: [String]
        var perSide: Bool
        var bodyweight: Bool
    }

    struct ExerciseOptions: Encodable {
        var entryId: String
        var exercise: Option
        var alternatives: [Option]
    }

    struct Equipment: Encodable {
        var equipment: [String]
        var loadStepsKg: [String: Double]
    }

    struct RestrictionInfo: Encodable {
        var exerciseKey: String
        var reason: String
        var since: String
    }

    struct Turn: Encodable {
        var user: String
        var coach: String
    }

    var goal: Goal?
    var request: Request
    var profile: AboutYou?
    var now: Now
    var today: Today
    var recentHistory: [History]
    var loadAndRecovery: Recovery
    var weekAhead: [DaySession]
    var exerciseOptions: [ExerciseOptions]
    var equipment: Equipment?
    var restrictions: [RestrictionInfo]
    var conversation: [Turn]

    /// JSON with the goal first, then the request, then everything else in a fixed order.
    func json() -> String {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        func enc<T: Encodable>(_ value: T) -> String {
            (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
        }
        let blocks: [(String, String)] = [
            ("goal", enc(goal)),
            ("request", enc(request)),
            ("about_you", enc(profile)),
            ("now", enc(now)),
            ("today_session", enc(today)),
            ("recent_history", enc(recentHistory)),
            ("load_and_recovery", enc(loadAndRecovery)),
            ("week_ahead", enc(weekAhead)),
            ("exercise_options", enc(exerciseOptions)),
            ("equipment", enc(equipment)),
            ("restrictions", enc(restrictions)),
            ("conversation", enc(conversation)),
        ]
        return "{" + blocks.map { "\"\($0.0)\":\($0.1)" }.joined(separator: ",") + "}"
    }
}

/// Builds the request context from the journal.
@MainActor
struct CoachContextBuilder {
    let journal: Journal
    let session: Session
    let current: ExerciseEntry?
    var restSecondsLeft: Int?
    var recovery: RecoverySnapshot
    var now: Date = AppClock.now

    private var context: ModelContext { journal.context }
    private var blocks: CoachBlocks { CoachBlocks(journal: journal, recovery: recovery, now: now) }
    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .iso8601)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd (EEE)"
        return f
    }()
    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return f
    }()

    func build(text: String?, chip: CoachChip?, conversation: [CoachContext.Turn]) -> CoachContext {
        let restrictions = activeRestrictions()
        let profile = try? context.fetch(FetchDescriptor<Profile>()).first
        let schedule = journal.schedule()
        let equipment = try? context.fetch(FetchDescriptor<EquipmentProfile>()).first
        let entries = session.orderedEntries
        let next = current?.nextSet

        return CoachContext(
            goal: blocks.goal(),
            request: .init(text: text, quickAction: chip?.rawValue, localTime: Self.time.string(from: now)),
            profile: profile.map {
                .init(aboutYou: $0.aboutYou, experienceLevel: $0.experienceLevel,
                      gymDaysPerWeek: schedule?.gymDaysPerWeek, sessionLengthMin: schedule?.sessionLengthMin,
                      otherSports: schedule?.otherSports.map { $0.isMain ? "\($0.name) (main sport)" : $0.name } ?? [])
            },
            now: .init(
                entryId: current.flatMap { CoachIDs.id(of: $0, in: session) },
                exercise: current?.exerciseName,
                setLabel: next?.label,
                restSecondsLeft: restSecondsLeft,
                minutesElapsed: session.startedAt.map { max(0, Int(now.timeIntervalSince($0) / 60)) } ?? 0,
                minutesPlanned: session.plannedDurationMin
            ),
            today: .init(title: session.title, status: session.statusRaw, entries: entries.enumerated().map { i, e in
                .init(
                    entryId: CoachIDs.entryID(i),
                    block: e.blockRaw,
                    kind: e.performedExercise?.kindRaw ?? ExerciseKind.strength.rawValue,
                    note: e.note.isEmpty ? nil : e.note,
                    exerciseKey: e.performedExercise?.key ?? "",
                    exercise: e.exerciseName,
                    swappedFrom: e.isSwapped ? e.plannedExercise?.key : nil,
                    perSide: e.performedExercise?.isPerSide ?? false,
                    bodyweight: e.performedExercise?.isBodyweight ?? false,
                    restSeconds: e.restSeconds,
                    sets: e.orderedSets.map { s in
                        .init(label: s.label, type: s.setTypeRaw, index: s.index,
                              plannedLoadKg: s.plannedLoadKg, plannedReps: s.plannedReps,
                              targetLoadKg: s.targetLoadKg, targetReps: s.targetReps,
                              actualLoadKg: s.actualLoadKg, actualReps: s.actualReps,
                              repsInReserve: s.repsInReserve,
                              targetSeconds: s.isTimed ? s.targetSeconds : nil,
                              actualSeconds: s.actualSeconds, actualDistanceKm: s.actualDistanceKm,
                              status: s.statusRaw, skipReason: s.skipReasonRaw)
                    }
                )
            }),
            recentHistory: history(entries),
            loadAndRecovery: blocks.recovery(),
            weekAhead: weekAhead(),
            exerciseOptions: options(entries, equipment: equipment, restricted: Set(restrictions.map(\.exerciseKey))),
            equipment: equipment.map {
                .init(equipment: $0.equipment,
                      loadStepsKg: Dictionary($0.loadSteps.map { ($0.equipment, $0.stepKg) }) { a, _ in a })
            },
            restrictions: restrictions.map {
                .init(exerciseKey: $0.exerciseKey, reason: $0.reason, since: Self.day.string(from: $0.startDate))
            },
            conversation: Array(conversation.suffix(4))
        )
    }

    // MARK: Blocks

    private func history(_ entries: [ExerciseEntry]) -> [CoachContext.History] {
        let bests = Metrics.bests(journal.samples(before: session.date))
        var seen = Set<String>()
        return entries.compactMap { e in
            guard e.isStrength, let key = e.performedExercise?.key, seen.insert(key).inserted else { return nil }
            let past = journal.history(exerciseKey: key, before: session.date, sessions: 3)
            return .init(
                exerciseKey: key,
                bestE1rmKg: bests[key].map { ($0.value * 10).rounded() / 10 },
                lastSessions: past.map { sets in
                    .init(date: sets.first?.entry?.session.map { Self.day.string(from: $0.date) } ?? "",
                          sets: sets.map { .init(loadKg: $0.actualLoadKg ?? 0, reps: $0.actualReps ?? 0,
                                                 repsInReserve: $0.repsInReserve) })
                }
            )
        }
    }

    private func weekAhead() -> [CoachContext.DaySession] {
        let cal = JournalCalendar.calendar
        let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now))!
        let end = cal.date(byAdding: .day, value: 2, to: tomorrow)!
        return journal.sessions(from: tomorrow, to: end).filter { !$0.isHidden }.map(blocks.daySession)
    }

    private func options(_ entries: [ExerciseEntry], equipment: EquipmentProfile?, restricted: Set<String>) -> [CoachContext.ExerciseOptions] {
        let catalog = (try? context.fetch(FetchDescriptor<Exercise>())) ?? []
        let byKey = Dictionary(catalog.map { ($0.key, $0) }) { a, _ in a }
        func info(_ e: Exercise) -> CoachContext.Option {
            .init(key: e.key, name: e.name, movementPattern: e.movementPattern, equipment: e.equipment,
                  perSide: e.isPerSide, bodyweight: e.isBodyweight)
        }
        return entries.enumerated().compactMap { i, entry in
            guard !entry.isComplete, let ex = entry.performedExercise else { return nil }
            let alternatives = CoachValidator.alternatives(for: entry, catalog: byKey, equipment: equipment)
                .filter { !restricted.contains($0.key) }
            return .init(entryId: CoachIDs.entryID(i), exercise: info(ex), alternatives: alternatives.map(info))
        }
    }

    private func activeRestrictions() -> [Restriction] {
        ((try? context.fetch(FetchDescriptor<Restriction>())) ?? []).filter(\.isActive)
    }
}

/// Context blocks shared by in-workout coaching and the Coach tab.
@MainActor
struct CoachBlocks {
    let journal: Journal
    let snapshot: RecoverySnapshot
    let now: Date

    init(journal: Journal, recovery: RecoverySnapshot, now: Date) {
        self.journal = journal
        self.snapshot = recovery
        self.now = now
    }

    static let day: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .iso8601)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd (EEE)"
        return f
    }()

    func goal() -> CoachContext.Goal? {
        guard let g = journal.activeGoal() else { return nil }
        var progress: String?
        if let key = g.exerciseKey, let load = g.targetLoadKg, let reps = g.targetReps {
            // Today's session is included: its date is the start of today.
            let samples = journal.samples(before: now.addingTimeInterval(1))
            let best = Metrics.goalProgress(samples, exerciseKey: key, targetLoadKg: load, targetReps: reps)
            progress = "\(best) of \(reps) reps at \(Load.kg(load))"
        }
        return .init(statement: g.statement, kind: g.kindRaw, exerciseKey: g.exerciseKey, targetLoadKg: g.targetLoadKg,
                     targetReps: g.targetReps, reviewDate: Self.day.string(from: g.reviewDate), progress: progress)
    }

    func recovery() -> CoachContext.Recovery {
        let cal = JournalCalendar.calendar
        let today = cal.startOfDay(for: now)
        let start7 = cal.date(byAdding: .day, value: -7, to: today)!
        let start28 = cal.date(byAdding: .day, value: -28, to: today)!
        let recent = journal.sessions(from: start28, to: today.addingTimeInterval(86_400)).filter { !$0.isHidden }
        let load = Metrics.weeklyLoad(recent.compactMap(\.loadSample), now: now, calendar: cal)
        return .init(
            past7Days: recent.filter { $0.date >= start7 && $0.date < today && $0.kind != .rest }.map(daySession),
            weeklyLoadLast7Days: load.last7Days,
            weeklyLoadAverage28Days: (load.weeklyAverage28 * 10).rounded() / 10,
            sleepHoursLastNight: snapshot.sleepHours.map { ($0 * 10).rounded() / 10 },
            restingHeartRate: snapshot.restingHR.map { $0.rounded() },
            restingHeartRateBaseline: snapshot.restingHRBaseline.map { $0.rounded() },
            hrvMs: snapshot.hrv.map { $0.rounded() },
            hrvBaselineMs: snapshot.hrvBaseline.map { $0.rounded() },
            stepsToday: snapshot.stepsToday.map { $0.rounded() },
            flags: snapshot.flags.map(\.label)
        )
    }

    func daySession(_ s: Session) -> CoachContext.DaySession {
        .init(date: Self.day.string(from: s.date), kind: s.kindRaw,
              title: s.activityType ?? s.title, status: s.statusRaw,
              durationMin: s.durationMin ?? (s.status.isFinished ? nil : s.plannedDurationMin), effort: s.effort)
    }

}
