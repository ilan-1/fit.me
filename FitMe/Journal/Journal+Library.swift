import Foundation
import SwiftData

/// One exercise of a workout the user builds by hand: its sets as load and reps.
struct WorkoutDraftItem: Identifiable, Equatable, Codable {
    struct Set: Identifiable, Equatable, Codable {
        var id = UUID()
        var loadKg: Double
        var reps: Int
        /// Timed (stretch hold, cardio) when above 0; then load and reps are ignored.
        var seconds: Int = 0
        var isWarmUp = false
    }

    var id = UUID()
    var exerciseKey: String
    var sets: [Set]
    /// Rest after each set; nil is the default for the exercise kind (90 s for strength, none otherwise).
    var restSeconds: Int?
    /// The part of the workout it belongs to, so a warm-up stays a warm-up. nil (items added by
    /// hand, routines saved before this was kept) files it by the exercise's kind.
    var block: SessionBlock?
}

/// Building workouts and exercises by hand. Works offline and without a ChatGPT account.
@MainActor
extension Journal {
    enum LibraryError: Error, Equatable {
        case emptyName
        case duplicateName
        case noSets
        case futureLog
    }

    func allExercises() -> [Exercise] {
        (try? context.fetch(FetchDescriptor<Exercise>(sortBy: [SortDescriptor(\.name)]))) ?? []
    }

    // MARK: Custom exercises

    /// Adds a user-made exercise: a name, a muscle group and equipment, nothing else.
    @discardableResult
    func addCustomExercise(name: String, muscle: MuscleGroup, equipment: [String],
                           isPerSide: Bool = false, isBodyweight: Bool = false) throws -> Exercise {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw LibraryError.emptyName }
        guard !nameTaken(clean, except: nil) else { throw LibraryError.duplicateName }
        let gear = equipment.isEmpty ? ["bodyweight"] : equipment
        let exercise = Exercise(
            key: "custom_\(UUID().uuidString.prefix(8).lowercased())", name: clean,
            movementPattern: "custom", equipment: gear, isPerSide: isPerSide, isBodyweight: isBodyweight,
            muscle: muscle, isCustom: true
        )
        context.insert(exercise)
        record(.createExercise, actor: .user, targets: [exercise.id], session: nil,
               after: ["name": clean, "muscle": muscle.rawValue, "equipment": gear.joined(separator: ",")], scope: .none)
        return exercise
    }

    /// Renames or regroups a custom exercise. Library exercises can't be edited.
    func editCustomExercise(_ exercise: Exercise, name: String, muscle: MuscleGroup, equipment: [String],
                            isPerSide: Bool, isBodyweight: Bool) throws {
        guard exercise.isCustom else { return }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw LibraryError.emptyName }
        guard !nameTaken(clean, except: exercise) else { throw LibraryError.duplicateName }
        let before = ["name": exercise.name, "muscle": exercise.muscleRaw, "equipment": exercise.equipment.joined(separator: ",")]
        exercise.name = clean
        exercise.muscleGroup = muscle
        exercise.equipment = equipment.isEmpty ? ["bodyweight"] : equipment
        exercise.isPerSide = isPerSide
        exercise.isBodyweight = isBodyweight
        record(.editExercise, actor: .user, targets: [exercise.id], session: nil, before: before,
               after: ["name": clean, "muscle": muscle.rawValue, "equipment": exercise.equipment.joined(separator: ",")],
               scope: .none)
    }

    /// True when any session uses the exercise, so deleting it would break history.
    func isUsed(_ exercise: Exercise) -> Bool {
        let id = exercise.id
        let entries = (try? context.fetch(FetchDescriptor<ExerciseEntry>())) ?? []
        return entries.contains { $0.plannedExercise?.id == id || $0.performedExercise?.id == id }
    }

    /// Deletes a custom exercise that no session uses.
    @discardableResult
    func deleteCustomExercise(_ exercise: Exercise) -> Bool {
        guard exercise.isCustom, !isUsed(exercise) else { return false }
        record(.editExercise, actor: .user, targets: [exercise.id], session: nil,
               before: ["name": exercise.name], after: ["deleted": "true"], scope: .none)
        context.delete(exercise)
        return true
    }

    private func nameTaken(_ name: String, except: Exercise?) -> Bool {
        allExercises().contains { $0.id != except?.id && $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    // MARK: Drafts

    /// Starting sets for an exercise: the last session's working sets, else a default by kind:
    /// strength 3 × 10 at 0 kg, mobility 1 × 10 reps, stretch 2 × 30 s, cardio 20 minutes.
    func draftItem(for exercise: Exercise, before date: Date = .now) -> WorkoutDraftItem {
        let last = history(exerciseKey: exercise.key, before: date, sessions: 1).first ?? []
        let sets: [WorkoutDraftItem.Set]
        if !last.isEmpty {
            sets = last.map {
                WorkoutDraftItem.Set(loadKg: $0.actualLoadKg ?? $0.targetLoadKg, reps: $0.actualReps ?? $0.targetReps,
                                     seconds: $0.isTimed ? ($0.actualSeconds ?? $0.targetSeconds) : 0)
            }
        } else {
            switch exercise.kind {
            case .strength: sets = (0..<3).map { _ in .init(loadKg: 0, reps: 10) }
            case .mobility: sets = [.init(loadKg: 0, reps: 10)]
            case .stretch: sets = (0..<2).map { _ in .init(loadKg: 0, reps: 0, seconds: 30) }
            case .cardio: sets = [.init(loadKg: 0, reps: 0, seconds: 20 * 60)]
            }
        }
        return WorkoutDraftItem(exerciseKey: exercise.key, sets: sets)
    }

    /// A warm-up set for the top of a strength item: about half the first working load, for 8.
    static func warmUpSet(for item: WorkoutDraftItem, step: Double = 2.5) -> WorkoutDraftItem.Set {
        let work = item.sets.first { !$0.isWarmUp }?.loadKg ?? 0
        let half = step > 0 ? ((work / 2) / step).rounded() * step : work / 2
        return .init(loadKg: max(0, half), reps: 8, isWarmUp: true)
    }

    // MARK: Plan and log

    /// Adds a workout the user built to the plan, as a planned gym session on `date`.
    @discardableResult
    func planWorkout(title: String, on date: Date, minutes: Int, items: [WorkoutDraftItem]) throws -> Session {
        let session = try buildSession(title: title, on: date, minutes: minutes, items: items, status: .planned)
        record(.planWorkout, actor: .user, targets: [session.id], session: session,
               after: ["date": Self.dayString(session.date), "exercises": String(items.count)], scope: .today)
        return session
    }

    /// Logs a workout done earlier: every set is saved as done at the load and reps given.
    @discardableResult
    func logWorkout(title: String, on date: Date, minutes: Int, effort: Int?, items: [WorkoutDraftItem]) throws -> Session {
        let cal = JournalCalendar.calendar
        guard cal.startOfDay(for: date) <= cal.startOfDay(for: now()) else { throw LibraryError.futureLog }
        let session = try buildSession(title: title, on: date, minutes: minutes, items: items, status: .done)
        let loggedAt = now()
        for set in session.allSets {
            set.actualLoadKg = set.targetLoadKg
            set.actualReps = set.targetReps
            if set.isTimed { set.actualSeconds = set.targetSeconds }
            set.status = .done
            set.loggedVia = .manual
            set.loggedAt = loggedAt
        }
        session.durationMin = max(1, minutes)
        session.effort = effort.map { min(max($0, 1), 10) }
        session.endedAt = loggedAt
        var after = ["date": Self.dayString(session.date), "sets": String(session.allSets.count)]
        if let effort = session.effort { after["effort"] = String(effort) }
        record(.logWorkout, actor: .user, targets: [session.id] + session.allSets.map(\.id), session: session,
               after: after, scope: .today)
        return session
    }

    private func buildSession(title: String, on date: Date, minutes: Int, items: [WorkoutDraftItem],
                              status: SessionStatus) throws -> Session {
        let usable = items.filter { !$0.sets.isEmpty }
        guard !usable.isEmpty else { throw LibraryError.noSets }
        let byKey = Dictionary(allExercises().map { ($0.key, $0) }) { a, _ in a }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let session = Session(date: date, kind: .gym, title: name.isEmpty ? "Workout" : name,
                              status: status, source: .manual, plannedDurationMin: max(1, minutes))
        context.insert(session)
        var order = 0
        for item in usable {
            guard let exercise = byKey[item.exerciseKey] else { continue }
            let entry = ExerciseEntry(order: order, exercise: exercise,
                                      restSeconds: item.restSeconds ?? (exercise.kind == .strength ? 90 : 0),
                                      block: item.block ?? exercise.kind.defaultBlock)
            order += 1
            context.insert(entry)
            session.entries.append(entry)
            var warmUps = 0
            var working = 0
            for s in item.sets {
                let timed = s.seconds > 0
                let warm = s.isWarmUp && exercise.kind == .strength && !timed
                if warm { warmUps += 1 } else { working += 1 }
                let set = WorkoutSet(index: warm ? warmUps : working, type: warm ? .warmUp : .working,
                                     plannedLoadKg: timed ? 0 : max(0, s.loadKg),
                                     plannedReps: timed ? 0 : max(1, s.reps), plannedSeconds: max(0, s.seconds))
                context.insert(set)
                entry.sets.append(set)
            }
        }
        guard order > 0 else {
            context.delete(session)
            throw LibraryError.noSets
        }
        return session
    }

    // MARK: Routines

    /// Saves a new routine, or updates `existing`.
    @discardableResult
    func saveRoutine(name: String, items: [WorkoutDraftItem], minutes: Int, madeBy: String = "you",
                     existing: Routine? = nil) throws -> Routine {
        let usable = items.filter { !$0.sets.isEmpty }
        guard !usable.isEmpty else { throw LibraryError.noSets }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmed.isEmpty ? "Routine" : trimmed
        let routine: Routine
        if let existing {
            routine = existing
            routine.name = title
            routine.items = usable
            routine.plannedMinutes = max(5, minutes)
        } else {
            routine = Routine(name: title, items: usable, minutes: max(5, minutes), madeBy: madeBy, createdAt: now())
            context.insert(routine)
        }
        record(.saveRoutine, actor: .user, targets: [routine.id], session: nil,
               after: ["name": title, "exercises": String(usable.count)], scope: .todayAndFuture)
        return routine
    }

    /// A finished or planned session as routine items: its strength and timed work, in order, at
    /// what was done (or planned, where nothing was logged).
    func routineItems(from session: Session) -> [WorkoutDraftItem] {
        session.orderedEntries.compactMap { e in
            guard let key = (e.performedExercise ?? e.plannedExercise)?.key else { return nil }
            let sets = e.orderedSets.filter { $0.status != .skipped }.map { s in
                WorkoutDraftItem.Set(loadKg: s.actualLoadKg ?? s.targetLoadKg, reps: s.actualReps ?? s.targetReps,
                                     seconds: s.isTimed ? (s.actualSeconds ?? s.targetSeconds) : 0,
                                     isWarmUp: s.setType == .warmUp)
            }
            return sets.isEmpty ? nil : WorkoutDraftItem(exerciseKey: key, sets: sets, restSeconds: e.restSeconds, block: e.block)
        }
    }

    /// A routine's items with the part of the workout each belongs to. Routines saved before that
    /// was kept take it from the newest workout of the same name that wasn't built from a routine
    /// or by hand, matching repeats of an exercise (bike to warm up, bike as cardio) in order.
    func items(of routine: Routine) -> [WorkoutDraftItem] {
        var items = routine.items
        guard items.contains(where: { $0.block == nil }) else { return items }
        let name = routine.name.lowercased()
        guard let twin = allSessions().last(where: {
            $0.kind == .gym && $0.source != .manual && !$0.entries.isEmpty && $0.title.lowercased() == name
        }) else { return items }
        var blocks: [String: [SessionBlock]] = [:]
        for e in twin.orderedEntries {
            if let key = (e.plannedExercise ?? e.performedExercise)?.key { blocks[key, default: []].append(e.block) }
        }
        var seen: [String: Int] = [:]
        for i in items.indices {
            let key = items[i].exerciseKey
            let n = seen[key, default: 0]
            seen[key] = n + 1
            if items[i].block == nil, let found = blocks[key], found.indices.contains(n) { items[i].block = found[n] }
        }
        return items
    }

    /// Puts a routine on a day as a planned session.
    @discardableResult
    func schedule(_ routine: Routine, on date: Date) throws -> Session {
        let items = self.items(of: routine)
        let session = try planWorkout(title: routine.name, on: date, minutes: routine.plannedMinutes, items: items)
        if items != routine.items { routine.items = items }
        routine.timesUsed += 1
        routine.lastUsedAt = now()
        return session
    }

    func deleteRoutine(_ routine: Routine) {
        record(.deleteRoutine, actor: .user, targets: [routine.id], session: nil,
               before: ["name": routine.name], scope: .todayAndFuture)
        context.delete(routine)
    }

    private static func dayString(_ d: Date) -> String {
        let f = DateFormatter()
        f.calendar = JournalCalendar.calendar
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }
}
