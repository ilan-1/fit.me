import Foundation
import SwiftData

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
    func draftItem(for exercise: Exercise, before date: Date = .now) -> WorkoutItem {
        let last = history(exerciseKey: exercise.key, before: date, sessions: 1).first ?? []
        let sets: [WorkoutItem.Set]
        if !last.isEmpty {
            sets = last.map {
                WorkoutItem.Set(loadKg: $0.actualLoadKg ?? $0.targetLoadKg, reps: $0.actualReps ?? $0.targetReps,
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
        return WorkoutItem(exerciseKey: exercise.key, sets: sets)
    }

    /// A warm-up set for the top of a strength item: about half the first working load, for 8.
    static func warmUpSet(for item: WorkoutItem, step: Double = 2.5) -> WorkoutItem.Set {
        let work = item.sets.first { !$0.isWarmUp }?.loadKg ?? 0
        let half = step > 0 ? ((work / 2) / step).rounded() * step : work / 2
        return .init(loadKg: max(0, half), reps: 8, isWarmUp: true)
    }

    // MARK: Plan and log

    /// Adds a workout the user built to the plan, as a planned gym session on `date`.
    @discardableResult
    func planWorkout(title: String, on date: Date, minutes: Int, items: [WorkoutItem]) throws -> Session {
        let session = try buildSession(title: title, on: date, minutes: minutes, items: items, status: .planned)
        record(.planWorkout, actor: .user, targets: [session.id], session: session,
               after: ["date": JournalCalendar.ymd.string(from: session.date), "exercises": String(items.count)], scope: .today)
        return session
    }

    /// Logs a workout done earlier: every set is saved as done at the load and reps given.
    @discardableResult
    func logWorkout(title: String, on date: Date, minutes: Int, effort: Int?, items: [WorkoutItem]) throws -> Session {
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
        var after = ["date": JournalCalendar.ymd.string(from: session.date), "sets": String(session.allSets.count)]
        if let effort = session.effort { after["effort"] = String(effort) }
        record(.logWorkout, actor: .user, targets: [session.id] + session.allSets.map(\.id), session: session,
               after: after, scope: .today)
        return session
    }

    private func buildSession(title: String, on date: Date, minutes: Int, items: [WorkoutItem],
                              status: SessionStatus) throws -> Session {
        let usable = items.filter { !$0.sets.isEmpty && exercise(key: $0.exerciseKey) != nil }
        guard !usable.isEmpty else { throw LibraryError.noSets }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return insert(Session(date: date, kind: .gym, title: name.isEmpty ? "Workout" : name,
                              status: status, source: .manual, plannedDurationMin: max(1, minutes)), items: usable)
    }

    /// Writes a new workout with its exercises and sets. Every workout goes through here: built or logged
    /// by hand, from a routine, planned by the coach, or imported. `onSet` gets each set as it is written,
    /// with the position of its item and of the set in it.
    @discardableResult
    func insert(_ session: Session, items: [WorkoutItem],
                onSet: (WorkoutSet, _ item: Int, _ set: Int) -> Void = { _, _, _ in }) -> Session {
        let byKey = Dictionary(allExercises().map { ($0.key, $0) }) { a, _ in a }
        context.insert(session)
        for (i, item) in items.enumerated() {
            guard let exercise = byKey[item.exerciseKey] else { continue }
            insert(item, exercise, order: i, into: session) { onSet($0, i, $1) }
        }
        return session
    }

    /// Writes one exercise with its sets into a workout.
    @discardableResult
    func insert(_ item: WorkoutItem, _ exercise: Exercise, id: UUID = UUID(), order: Int, into session: Session,
                onSet: (WorkoutSet, _ set: Int) -> Void = { _, _ in }) -> ExerciseEntry {
        let entry = ExerciseEntry(id: id, order: order, exercise: exercise,
                                  restSeconds: item.restSeconds ?? (exercise.kind == .strength ? 90 : 0),
                                  block: item.block ?? exercise.kind.defaultBlock, note: item.note ?? "")
        context.insert(entry)
        session.entries.append(entry)
        var warmUps = 0
        var working = 0
        for (j, s) in item.sets.enumerated() {
            let timed = s.seconds > 0
            let warm = s.isWarmUp && exercise.kind == .strength && !timed
            if warm { warmUps += 1 } else { working += 1 }
            let set = WorkoutSet(index: warm ? warmUps : working, type: warm ? .warmUp : .working,
                                 plannedLoadKg: timed ? 0 : max(0, s.loadKg),
                                 plannedReps: timed ? 0 : max(1, s.reps), plannedSeconds: max(0, s.seconds))
            context.insert(set)
            entry.sets.append(set)
            onSet(set, j)
        }
        return entry
    }

    // MARK: Routines

    /// Saves a new routine, or updates `existing`.
    @discardableResult
    func saveRoutine(name: String, items: [WorkoutItem], minutes: Int, madeBy: String = "you",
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
        routine.savedAt = now()
        record(.saveRoutine, actor: .user, targets: [routine.id], session: nil,
               after: ["name": title, "exercises": String(usable.count)], scope: .todayAndFuture)
        return routine
    }

    /// A finished or planned session as routine items: its strength and timed work, in order, at
    /// what was done (or planned, where nothing was logged).
    func routineItems(from session: Session) -> [WorkoutItem] {
        session.orderedEntries.compactMap(item(of:))
    }

    func item(of e: ExerciseEntry) -> WorkoutItem? {
        guard let key = (e.performedExercise ?? e.plannedExercise)?.key else { return nil }
        let sets = e.orderedSets.filter { $0.status != .skipped }.map { s in
            WorkoutItem.Set(loadKg: s.actualLoadKg ?? s.targetLoadKg, reps: s.actualReps ?? s.targetReps,
                            seconds: s.isTimed ? (s.actualSeconds ?? s.targetSeconds) : 0,
                            isWarmUp: s.setType == .warmUp)
        }
        return sets.isEmpty ? nil : WorkoutItem(exerciseKey: key, sets: sets, restSeconds: e.restSeconds, block: e.block)
    }

    /// A routine's items with the part of the workout each belongs to. An item that says keeps its part. For the
    /// others the order decides: what comes before the first real lift (one with a load, a warm-up set
    /// or more than one set) is the warm-up; the rest goes by the exercise's kind.
    func placed(_ items: [WorkoutItem]) -> [WorkoutItem] {
        guard items.contains(where: { $0.block == nil }) else { return items }
        let kinds = Dictionary(allExercises().map { ($0.key, $0.kind) }) { a, _ in a }
        let firstLift = items.firstIndex { i in
            kinds[i.exerciseKey] == .strength && i.block != .preWorkout
                && (i.sets.count > 1 || i.sets.contains { $0.isWarmUp || $0.loadKg > 0 })
        } ?? 0
        return items.enumerated().map { n, item in
            var item = item
            item.block = item.block ?? (n < firstLift ? .preWorkout : (kinds[item.exerciseKey] ?? .strength).defaultBlock)
            return item
        }
    }

    /// A routine as it would be done now: each item in its part, and each lift at the last workout's weights.
    /// The saved weights count until a lift is done after the routine was saved.
    func items(of routine: Routine) -> [WorkoutItem] {
        let equipment = (try? context.fetch(FetchDescriptor<EquipmentProfile>()))?.first
        return placed(routine.items).map { item in
            guard item.block == .main, let saved = item.top?.loadKg,
                  let sets = history(exerciseKey: item.exerciseKey, before: now(), sessions: 1).first,
                  (sets.compactMap(\.loggedAt).max() ?? sets.first?.entry?.session?.date ?? .distantPast) > routine.savedAt ?? .distantPast,
                  case let last = sets.map({ $0.actualLoadKg ?? 0 }),
                  let top = last.max(), top != saved else { return item }
            let step = equipment?.step(for: exercise(key: item.exerciseKey)?.equipment ?? []) ?? 2.5
            var item = item
            var n = 0
            for i in item.sets.indices where item.sets[i].seconds == 0 {
                if item.sets[i].isWarmUp {
                    if saved > 0 { item.sets[i].loadKg = (item.sets[i].loadKg * top / saved / step).rounded() * step }
                } else {
                    item.sets[i].loadKg = last[min(n, last.count - 1)]
                    n += 1
                }
            }
            return item
        }
    }

    func routines() -> [Routine] {
        (try? context.fetch(FetchDescriptor<Routine>(sortBy: [SortDescriptor(\.createdAt), SortDescriptor(\.name)]))) ?? []
    }

    /// Puts a routine on a day as a planned session.
    @discardableResult
    func schedule(_ routine: Routine, on date: Date) throws -> Session {
        let session = try planWorkout(title: routine.name, on: date, minutes: routine.plannedMinutes, items: items(of: routine))
        routine.timesUsed += 1
        routine.lastUsedAt = now()
        return session
    }

    func deleteRoutine(_ routine: Routine) {
        record(.deleteRoutine, actor: .user, targets: [routine.id], session: nil,
               before: ["name": routine.name], scope: .todayAndFuture)
        context.delete(routine)
    }
}
