import Foundation
import SwiftData

/// Read helpers that turn journal records into the plain values metrics use.
extension WorkoutSet {
    var sample: Metrics.SetSample? {
        guard let entry, entry.isStrength, !isTimed, let session = entry.session, let ex = entry.performedExercise else { return nil }
        return Metrics.SetSample(
            exerciseKey: ex.key,
            date: session.date,
            setType: setType,
            status: status,
            loadKg: actualLoadKg ?? targetLoadKg,
            reps: actualReps ?? 0,
            isPerSide: ex.isPerSide,
            isBodyweight: ex.isBodyweight
        )
    }
}

extension Session {
    var samples: [Metrics.SetSample] { allSets.compactMap(\.sample) }

    /// Strength working sets only: warm-ups, stretches and cardio don't count.
    var doneSetCount: Int { strengthWorkingSets.filter { $0.status == .done }.count }
    var workingSetCount: Int { strengthWorkingSets.count }
    private var strengthWorkingSets: [WorkoutSet] { strengthEntries.flatMap(\.workingSets) }

    /// Something was trained: a strength or cardio set is done. Warm-up sets and stretches alone
    /// aren't a workout, unless the session has nothing else. A workout kept without sets counts.
    var hasTraining: Bool {
        let core = entries.filter { $0.block == .main || $0.block == .cardio }.flatMap(\.workingSets)
        let counted = core.isEmpty ? allSets : core
        return counted.isEmpty || counted.contains { $0.status == .done }
    }

    /// Counts toward the weekly target: a finished gym session with something done, or a logged activity.
    var countsTowardWeek: Bool {
        guard !isHidden else { return false }
        switch kind {
        case .gym: return status.isFinished && hasTraining
        case .activity: return status.isFinished
        case .rest: return false
        }
    }

    /// Which of a day's workouts to put first: the one running, then a paused one, then one still
    /// to do, else the last one finished.
    static func upFront(of day: [Session]) -> Session? {
        day.first { $0.status == .inProgress && !$0.isPaused }
            ?? day.first { $0.status == .inProgress }
            ?? day.first { !$0.status.isFinished }
            ?? day.max { ($0.endedAt ?? .distantPast) < ($1.endedAt ?? .distantPast) }
    }

    var loadSample: Metrics.LoadSample? {
        guard countsTowardWeek, let effort else { return nil }
        return Metrics.LoadSample(date: date, minutes: durationMin ?? plannedDurationMin, effort: effort)
    }
}

enum JournalCalendar {
    /// Monday-first calendar in the user's time zone.
    static var calendar: Calendar {
        var c = Calendar(identifier: .iso8601)
        c.timeZone = .current
        c.locale = .current
        return c
    }

    static func weekStart(for date: Date) -> Date {
        let c = calendar
        return c.dateInterval(of: .weekOfYear, for: date)?.start ?? c.startOfDay(for: date)
    }

    static func days(ofWeekStarting start: Date) -> [Date] {
        (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    /// Days as text everywhere: "yyyy-MM-dd".
    static let ymd: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .iso8601)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// Reads a day; anything after it (a time) is ignored.
    static func parseDay(_ s: String) -> Date? { ymd.date(from: String(s.prefix(10))) }
}

@MainActor
extension Journal {
    func sessions(from start: Date, to end: Date) -> [Session] {
        let descriptor = FetchDescriptor<Session>(
            predicate: #Predicate { $0.date >= start && $0.date < end },
            sortBy: [SortDescriptor(\.date)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    func allSessions() -> [Session] {
        (try? context.fetch(FetchDescriptor<Session>(sortBy: [SortDescriptor(\.date)]))) ?? []
    }

    /// Done sets of an exercise from sessions before `date`, newest session first.
    func history(exerciseKey: String, before date: Date, sessions limit: Int = 3) -> [[WorkoutSet]] {
        let earlier = allSessions()
            .filter { $0.date < date && $0.kind == .gym && $0.status.isFinished && !$0.isHidden }
            .reversed()
        var out: [[WorkoutSet]] = []
        for session in earlier {
            let sets = session.orderedEntries
                .filter { $0.performedExercise?.key == exerciseKey }
                .flatMap(\.workingSets)
                .filter { $0.status == .done }
            if !sets.isEmpty { out.append(sets) }
            if out.count == limit { break }
        }
        return out
    }

    /// "10 kg × 8, 8, 7": the last session of this exercise.
    func lastTime(exerciseKey: String, before date: Date) -> String? {
        guard let sets = history(exerciseKey: exerciseKey, before: date, sessions: 1).first,
              let first = sets.first else { return nil }
        if first.isTimed { return sets.map(\.actualText).joined(separator: ", ") }
        let reps = sets.compactMap(\.actualReps).map(String.init).joined(separator: ", ")
        let load = first.actualLoadKg ?? 0
        return load == 0 ? "Bodyweight × \(reps)" : "\(Load.kg(load)) × \(reps)"
    }

    /// Set samples from every session before `date`.
    func samples(before date: Date) -> [Metrics.SetSample] {
        allSessions().filter { $0.date < date && !$0.isHidden }.flatMap(\.samples)
    }

    /// The main goal: the first of the active goals.
    func activeGoal() -> Goal? {
        activeGoals().first
    }

    /// Up to five active goals, the main one first.
    func activeGoals() -> [Goal] {
        let active = GoalStatus.active.rawValue
        let d = FetchDescriptor<Goal>(predicate: #Predicate { $0.statusRaw == active },
                                      sortBy: [SortDescriptor(\.rank), SortDescriptor(\.startDate)])
        return (try? context.fetch(d)) ?? []
    }

    /// How many goals can be active at once.
    static let maxGoals = 5

    /// A goal's ref for the coach's tools: unique even for two goals set the same day.
    static func goalRef(_ g: Goal) -> String {
        "goal:" + String(g.id.uuidString.prefix(8)).lowercased()
    }

    func goal(ref: String) -> Goal? {
        activeGoals().first { Self.goalRef($0) == ref.lowercased() }
    }

    func schedule() -> Schedule? {
        try? context.fetch(FetchDescriptor<Schedule>()).first
    }

    func changes(for session: Session) -> [ChangeRecord] {
        let id: UUID? = session.id
        let d = FetchDescriptor<ChangeRecord>(
            predicate: #Predicate { $0.sessionID == id },
            sortBy: [SortDescriptor(\.at)]
        )
        return (try? context.fetch(d)) ?? []
    }

    /// The weekly target each of the last `weeks` weeks had, oldest first; 0 without a schedule.
    func weeklyTargets(weeks: Int, now: Date) -> [Int] {
        let thisWeek = JournalCalendar.weekStart(for: now)
        let s = schedule()
        return (0..<weeks).reversed().map { back in
            s?.target(inWeek: JournalCalendar.calendar.date(byAdding: .weekOfYear, value: -back, to: thisWeek)!) ?? 0
        }
    }

    /// Weeks in a row that met their target.
    func streak(now: Date) -> Int {
        Metrics.streak(sessionsDonePerWeek: sessionsDonePerWeek(weeks: 26, now: now), weeklyTargets: weeklyTargets(weeks: 26, now: now))
    }

    /// Sessions that count, per week, oldest first, ending with the week containing `now`.
    func sessionsDonePerWeek(weeks: Int, now: Date) -> [Int] {
        let cal = JournalCalendar.calendar
        let thisWeek = JournalCalendar.weekStart(for: now)
        let all = allSessions()
        return (0..<weeks).reversed().map { back in
            let start = cal.date(byAdding: .weekOfYear, value: -back, to: thisWeek)!
            let end = cal.date(byAdding: .weekOfYear, value: 1, to: start)!
            return all.filter { $0.date >= start && $0.date < end && $0.countsTowardWeek }.count
        }
    }
}
