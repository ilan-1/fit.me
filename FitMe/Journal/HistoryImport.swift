import Foundation
import SwiftData

/// Training history brought in from somewhere else (another app, a coach's notes), as one JSON
/// file: profile, body readings, schedule, goal, things the coach should remember, past and planned
/// sessions, and routines. Keys are snake_case; days are "yyyy-MM-dd".
///
/// Nothing is made up on the way in: a set marked done needs its actual reps (or seconds), and a
/// session with no known sets is imported as a finished session with its notes and no sets, so it
/// never counts toward volume or bests.
struct HistoryImport: Codable, Equatable {
    struct ProfilePart: Codable, Equatable {
        var name: String?
        var gender: String?
        var heightCm: Double?
        var weightKg: Double?
        var experience: String?
        var aboutYou: String?
        var preferences: String?
        var pastBests: String?
        var medicalNote: String?
    }

    struct BodyReading: Codable, Equatable {
        var date: String
        var weightKg: Double?
        var bodyFatPercent: Double?
    }

    struct SportPart: Codable, Equatable {
        var name: String
        /// ISO weekdays, 1 = Monday.
        var days: [Int]
    }

    struct SchedulePart: Codable, Equatable {
        /// ISO weekdays, 1 = Monday.
        var gymDays: [Int]
        var sessionLengthMin: Int?
        var sports: [SportPart]?
    }

    struct GoalPart: Codable, Equatable {
        var statement: String
        var userWords: String?
        var reason: String?
        var secondary: String?
        /// A consistency goal: weeks in a row on schedule.
        var weeks: Int
    }

    struct MemoryPart: Codable, Equatable {
        var text: String
        var category: String?
    }

    struct SetPart: Codable, Equatable {
        /// "working" (default) or "warm_up".
        var type: String?
        var loadKg: Double?
        var reps: Int?
        var seconds: Int?
        /// "to_do" (default for planned sessions), "done" or "skipped".
        var status: String?
        var actualLoadKg: Double?
        var actualReps: Int?
        var actualSeconds: Int?
        var rir: Int?
    }

    struct EntryPart: Codable, Equatable {
        var key: String
        /// "pre_workout", "main" (default), "cardio" or "post_workout".
        var block: String?
        var note: String?
        var restSeconds: Int?
        var sets: [SetPart]
    }

    struct SessionPart: Codable, Equatable {
        var date: String
        /// "gym" (default), "activity" or "rest".
        var kind: String?
        var title: String
        var activityType: String?
        /// "done" (default), "planned", "ended_early" or "missed".
        var status: String?
        var summary: String?
        var durationMin: Int?
        var plannedDurationMin: Int?
        var effort: Int?
        var entries: [EntryPart]?
    }

    struct WeekPart: Codable, Equatable {
        /// Any day in the week; planned sessions in it join that training week.
        var start: String
        var focus: String
    }

    struct RoutinePart: Codable, Equatable {
        var name: String
        var minutes: Int?
        var entries: [EntryPart]
    }

    var version: Int?
    var profile: ProfilePart?
    var body: [BodyReading]?
    var schedule: SchedulePart?
    var goal: GoalPart?
    var memory: [MemoryPart]?
    var sessions: [SessionPart]?
    var week: WeekPart?
    var routines: [RoutinePart]?

    static func decode(_ data: Data) throws -> HistoryImport {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(HistoryImport.self, from: data)
    }

    /// What an import did, for the confirmation screen.
    struct Report: Equatable {
        var sessionsAdded = 0
        var sessionsSkipped = 0
        var plannedAdded = 0
        var plannedReplaced = 0
        var setsAdded = 0
        var bodyReadings = 0
        var memoryFacts = 0
        var routines = 0
        var profileUpdated = false
        var scheduleUpdated = false
        var goalSet = false
        var goalKept = false

        var lines: [String] {
            var l: [String] = []
            if profileUpdated { l.append("Profile updated") }
            if scheduleUpdated { l.append("Weekly schedule set") }
            if goalSet { l.append("Goal set") }
            if goalKept { l.append("Your current goal was kept") }
            if sessionsAdded > 0 { l.append("\(sessionsAdded) past sessions, \(setsAdded) sets") }
            if plannedAdded > 0 {
                l.append("\(plannedAdded) planned sessions" + (plannedReplaced > 0 ? " (replaced \(plannedReplaced))" : ""))
            }
            if bodyReadings > 0 { l.append(bodyReadings == 1 ? "1 body reading" : "\(bodyReadings) body readings") }
            if memoryFacts > 0 { l.append("\(memoryFacts) notes for the coach") }
            if routines > 0 { l.append("\(routines) routines") }
            if sessionsSkipped > 0 { l.append("\(sessionsSkipped) sessions already there, skipped") }
            return l
        }
    }

    enum ImportError: LocalizedError, Equatable {
        case badDate(String)
        case unknownExercise(String)
        case doneSetWithoutActuals(session: String, exercise: String)
        case noGymDays

        var errorDescription: String? {
            switch self {
            case .badDate(let d): "“\(d)” is not a day like 2026-12-15."
            case .unknownExercise(let k): "No exercise with key “\(k)” in the library."
            case .doneSetWithoutActuals(let s, let e): "\(s): a set of \(e) is marked done without its reps or seconds."
            case .noGymDays: "The schedule needs at least one gym day."
            }
        }
    }
}

@MainActor
extension Journal {
    /// Checks the whole file first, then writes it. Run it twice and the second run only adds what is new:
    /// a session is skipped when one with the same day, kind and title is already there.
    @discardableResult
    func importHistory(_ file: HistoryImport, replacing: Bool = false) throws -> HistoryImport.Report {
        let catalog = Dictionary(allExercises().map { ($0.key, $0) }) { a, _ in a }
        try validate(file, catalog: catalog)

        if replacing {
            eraseForImport()
        } else if (try? context.fetch(FetchDescriptor<Profile>()))?.first?.isSample == true {
            clearForOnboarding()
        }
        let cal = JournalCalendar.calendar
        let today = cal.startOfDay(for: now())
        var report = HistoryImport.Report()
        var targets: [UUID] = []

        if let p = file.profile { report.profileUpdated = importProfile(p) }

        for reading in file.body ?? [] {
            guard let day = CoachValidator.parseDay(reading.date) else { continue }
            let existing = ((try? context.fetch(FetchDescriptor<BodyMeasurement>())) ?? []).contains {
                cal.isDate($0.date, inSameDayAs: day) && $0.weightKg == reading.weightKg && $0.bodyFatPercent == reading.bodyFatPercent
            }
            guard !existing else { continue }
            let m = BodyMeasurement(date: day, weightKg: reading.weightKg, bodyFatPercent: reading.bodyFatPercent)
            context.insert(m)
            targets.append(m.id)
            report.bodyReadings += 1
        }

        if let s = file.schedule {
            importSchedule(s)
            report.scheduleUpdated = true
        }
        ensureGymEquipment()

        if let g = file.goal {
            let current = activeGoal()
            if current == nil || current?.reason == Self.onboardingGoalReason {
                current?.status = .replaced
                let weeks = min(max(g.weeks, 1), 52)
                let goal = Goal(statement: g.statement, startDate: today,
                                reviewDate: cal.date(byAdding: .weekOfYear, value: weeks, to: today)!)
                goal.kind = .consistency
                goal.targetWeeks = weeks
                goal.userWords = g.userWords ?? ""
                goal.reason = g.reason ?? ""
                goal.secondary = g.secondary ?? ""
                context.insert(goal)
                targets.append(goal.id)
                report.goalSet = true
            } else {
                report.goalKept = true
            }
        }

        let known = Set(((try? context.fetch(FetchDescriptor<CoachMemoryFact>())) ?? []).filter(\.isActive).map(\.text))
        for m in file.memory ?? [] where !known.contains(m.text) {
            let category = CoachMemoryFact.categories.contains(m.category ?? "") ? m.category! : "other"
            let fact = CoachMemoryFact(text: m.text, category: category, createdAt: now())
            context.insert(fact)
            targets.append(fact.id)
            report.memoryFacts += 1
        }

        for part in file.sessions ?? [] {
            guard let s = importSession(part, catalog: catalog, today: today, week: file.week, report: &report) else { continue }
            targets.append(s.id)
        }

        let routineNames = Set(((try? context.fetch(FetchDescriptor<Routine>())) ?? []).map { $0.name.lowercased() })
        for r in file.routines ?? [] where !routineNames.contains(r.name.lowercased()) {
            let items = r.entries.map { e in
                WorkoutDraftItem(exerciseKey: e.key, sets: e.sets.map {
                    .init(loadKg: $0.loadKg ?? 0, reps: $0.reps ?? 0, seconds: $0.seconds ?? 0, isWarmUp: $0.type == "warm_up")
                }, restSeconds: e.restSeconds, block: e.block.flatMap { SessionBlock(rawValue: Self.camel($0)) })
            }
            let routine = Routine(name: r.name, items: items, minutes: max(5, r.minutes ?? 60), madeBy: "coach", createdAt: now())
            context.insert(routine)
            targets.append(routine.id)
            report.routines += 1
        }

        record(.importHistory, actor: .user, targets: targets, session: nil,
               after: ["sessions": String(report.sessionsAdded), "planned": String(report.plannedAdded),
                       "sets": String(report.setsAdded)],
               scope: .todayAndFuture)
        return report
    }

    /// Everything but the exercise library, Apple Health activities and the finished onboarding,
    /// so the app opens on Home with only the imported journal.
    func eraseForImport() {
        clearForOnboarding()
        func wipe<T: PersistentModel>(_ type: T.Type) {
            for item in (try? context.fetch(FetchDescriptor<T>())) ?? [] { context.delete(item) }
        }
        wipe(CoachThread.self)
        wipe(CoachItem.self)
        wipe(CoachProposal.self)
        wipe(GoalCheckpoint.self)
        wipe(CoachMemoryFact.self)
        wipe(Routine.self)
        wipe(BodyMeasurement.self)
    }

    private func validate(_ file: HistoryImport, catalog: [String: Exercise]) throws {
        if let s = file.schedule, s.gymDays.filter({ (1...7).contains($0) }).isEmpty { throw HistoryImport.ImportError.noGymDays }
        for r in file.body ?? [] where CoachValidator.parseDay(r.date) == nil { throw HistoryImport.ImportError.badDate(r.date) }
        if let w = file.week, CoachValidator.parseDay(w.start) == nil { throw HistoryImport.ImportError.badDate(w.start) }
        for s in file.sessions ?? [] {
            guard CoachValidator.parseDay(s.date) != nil else { throw HistoryImport.ImportError.badDate(s.date) }
            for e in s.entries ?? [] {
                guard catalog[e.key] != nil else { throw HistoryImport.ImportError.unknownExercise(e.key) }
                for set in e.sets where set.status == "done" {
                    let timed = (set.seconds ?? 0) > 0
                    if timed ? set.actualSeconds == nil : set.actualReps == nil {
                        throw HistoryImport.ImportError.doneSetWithoutActuals(session: "\(s.date) \(s.title)", exercise: e.key)
                    }
                }
            }
        }
        for r in file.routines ?? [] {
            for e in r.entries where catalog[e.key] == nil { throw HistoryImport.ImportError.unknownExercise(e.key) }
        }
    }

    private func importProfile(_ p: HistoryImport.ProfilePart) -> Bool {
        let profile: Profile
        if let existing = try? context.fetch(FetchDescriptor<Profile>()).first {
            profile = existing
        } else {
            profile = Profile(aboutYou: "", experienceLevel: "", createdAt: now())
            context.insert(profile)
        }
        if let v = p.name, !v.isEmpty { profile.name = v }
        if let v = p.gender, !v.isEmpty { profile.gender = v }
        if let v = p.heightCm { profile.heightCm = v }
        if let v = p.weightKg { profile.bodyMassKg = v }
        if let v = p.experience, !v.isEmpty { profile.experienceLevel = v }
        if let v = p.aboutYou, !v.isEmpty { profile.aboutYou = v }
        if let v = p.preferences, !v.isEmpty { profile.preferences = v }
        if let v = p.pastBests, !v.isEmpty { profile.pastBests = v }
        if let v = p.medicalNote, !v.isEmpty { profile.medicalNote = v }
        return true
    }

    private func importSchedule(_ s: HistoryImport.SchedulePart) {
        let days = Array(Set(s.gymDays.filter { (1...7).contains($0) })).sorted()
        let sports = (s.sports ?? []).map {
            SportHabit(name: $0.name, usualDays: Array(Set($0.days.filter { (1...7).contains($0) })).sorted(), isMain: false)
        }
        if let existing = schedule() {
            existing.gymDaysPerWeek = days.count
            existing.preferredDays = days
            if let len = s.sessionLengthMin { existing.sessionLengthMin = len }
            existing.otherSports = sports
        } else {
            context.insert(Schedule(gymDaysPerWeek: days.count, preferredDays: days,
                                    sessionLengthMin: s.sessionLengthMin ?? 60, otherSports: sports))
        }
    }

    /// The full-gym equipment profile onboarding writes, when there is none yet.
    private func ensureGymEquipment() {
        guard (try? context.fetch(FetchDescriptor<EquipmentProfile>()))?.isEmpty ?? true else { return }
        context.insert(EquipmentProfile(
            name: "Gym", equipment: ExerciseCatalogVocabulary.equipment.sorted(),
            loadSteps: [LoadStep(equipment: "dumbbells", stepKg: 2), LoadStep(equipment: "barbell", stepKg: 2.5),
                        LoadStep(equipment: "kettlebells", stepKg: 4), LoadStep(equipment: "cable", stepKg: 2.5),
                        LoadStep(equipment: "machines", stepKg: 5)]))
    }

    private func importSession(_ part: HistoryImport.SessionPart, catalog: [String: Exercise], today: Date,
                               week: HistoryImport.WeekPart?, report: inout HistoryImport.Report) -> Session? {
        guard let day = CoachValidator.parseDay(part.date) else { return nil }
        let cal = JournalCalendar.calendar
        let date = cal.startOfDay(for: day)
        let kind = SessionKind(rawValue: part.kind ?? "gym") ?? .gym
        let status: SessionStatus = switch part.status ?? "done" {
        case "planned": .planned
        case "ended_early": .endedEarly
        case "missed": .missed
        default: .done
        }
        // A plan for a day that has passed is not imported.
        if status == .planned && date < today { return nil }

        let sameDay = sessions(from: date, to: cal.date(byAdding: .day, value: 1, to: date)!).filter { !$0.isHidden }
        let title = part.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if sameDay.contains(where: { $0.kind == kind && $0.title.caseInsensitiveCompare(title) == .orderedSame }) {
            report.sessionsSkipped += 1
            return nil
        }
        if status == .planned {
            // Like a coach plan: an untouched planned session of the same kind on that day makes way.
            let untouched = sameDay.filter { s in
                s.kind == kind && s.status == .planned && s.allSets.allSatisfy { $0.status == .toDo }
            }
            if sameDay.contains(where: { $0.kind == kind && $0.status != .planned }) { return nil }
            for s in untouched { s.isHidden = true }
            report.plannedReplaced += untouched.count
        }

        // Imported history is what happened: it is stored and shown like a workout done in the app,
        // not as one logged by hand afterwards.
        let session = Session(date: date, kind: kind, title: title.isEmpty ? "Workout" : title,
                              summary: part.summary ?? "", activityType: part.activityType, status: status,
                              source: .plan, plannedDurationMin: part.plannedDurationMin ?? part.durationMin ?? 60)
        context.insert(session)
        if status.isFinished {
            session.durationMin = part.durationMin
            session.effort = part.effort.map { min(max($0, 1), 10) }
        }

        for (i, e) in (part.entries ?? []).enumerated() {
            guard let exercise = catalog[e.key] else { continue }
            let block = SessionBlock(rawValue: Self.camel(e.block ?? "main")) ?? .main
            let entry = ExerciseEntry(order: i, exercise: exercise,
                                      restSeconds: e.restSeconds ?? (exercise.kind == .strength ? 90 : 0),
                                      block: block, note: e.note ?? "")
            context.insert(entry)
            entry.session = session
            var counters: [SetType: Int] = [:]
            for s in e.sets {
                let type: SetType = s.type == "warm_up" ? .warmUp : .working
                counters[type, default: 0] += 1
                let seconds = max(0, s.seconds ?? 0)
                let set = WorkoutSet(index: counters[type]!, type: type,
                                     plannedLoadKg: seconds > 0 ? 0 : max(0, s.loadKg ?? s.actualLoadKg ?? 0),
                                     plannedReps: seconds > 0 ? 0 : max(0, s.reps ?? s.actualReps ?? 0),
                                     plannedSeconds: seconds)
                context.insert(set)
                set.entry = entry
                switch s.status {
                case "done":
                    set.status = .done
                    set.actualLoadKg = seconds > 0 ? nil : (s.actualLoadKg ?? s.loadKg ?? 0)
                    set.actualReps = seconds > 0 ? nil : s.actualReps
                    set.actualSeconds = seconds > 0 ? s.actualSeconds : nil
                    set.repsInReserve = type == .working ? s.rir.map { min(max($0, 0), 4) } : nil
                    set.loggedVia = .setCard
                    set.loggedAt = date
                case "skipped":
                    set.status = .skipped
                    set.skipReason = .notDone
                default:
                    break
                }
                report.setsAdded += set.status == .done ? 1 : 0
            }
        }

        if status == .planned {
            report.plannedAdded += 1
            if let week, let start = CoachValidator.parseDay(week.start),
               JournalCalendar.weekStart(for: start) == JournalCalendar.weekStart(for: date) {
                let w = trainingWeek(startingOn: start) ?? {
                    let w = TrainingWeek(startDate: JournalCalendar.weekStart(for: start), focus: week.focus)
                    context.insert(w)
                    return w
                }()
                w.focus = week.focus
                w.plannedAt = now()
                session.week = w
            }
        } else {
            report.sessionsAdded += 1
        }
        return session
    }

    /// "pre_workout" → "preWorkout".
    private static func camel(_ s: String) -> String {
        let parts = s.split(separator: "_")
        guard let first = parts.first else { return s }
        return String(first) + parts.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
    }
}
