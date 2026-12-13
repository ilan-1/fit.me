import Foundation
import SwiftData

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
