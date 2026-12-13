import Foundation

/// A coach action checked against the journal and resolved to real records.
enum CoachStep {
    case logSet(WorkoutSet, loadKg: Double, reps: Int, repsInReserve: Int?)
    case reviseTargets(ExerciseEntry, [WorkoutSet], loadKg: Double, reps: Int, reason: String)
    case swap(ExerciseEntry, to: Exercise, loadKg: Double?, reps: Int?, scope: SwapScope, reason: String)
    case undoSwap(ExerciseEntry)
    case extendRest(ExerciseEntry, seconds: Int)
    case shorten([(entry: ExerciseEntry, keep: Int)], reason: String)
    case endSession(reason: String, skipAs: SkipReason)
    case stopExercise(ExerciseEntry, reason: String)
    case setReminder(day: Date, text: String)
}

/// A reply ready to show: valid options only, the safety path applied.
struct CoachPlan {
    struct Option {
        var label: String
        var primary: Bool
        var steps: [CoachStep]
    }

    var message: String
    var safety: CoachSafety.Level
    var options: [Option]
    /// Applied without a tap: only logging a set the user just reported.
    var autoSteps: [CoachStep]
}

/// Checks every action before it is offered (journal spec, "Validation before showing
/// an option"). An option with any invalid action is hidden.
@MainActor
struct CoachValidator {
    let session: Session
    let equipment: EquipmentProfile?
    let restrictedKeys: Set<String>
    let catalog: [String: Exercise]
    var now: Date = AppClock.now

    func validate(_ reply: CoachReply, current: ExerciseEntry?, keywordSafety: CoachSafety.Level = .none) -> CoachPlan {
        let safety: CoachSafety.Level
        switch (keywordSafety, reply.safety) {
        case (.redFlag, _), (_, .redFlag): safety = .redFlag
        case (.pain, _), (_, .pain): safety = .pain
        default: safety = .none
        }
        if safety != .none { return Self.safetyPlan(safety, current: current, session: session) }

        let autos = reply.autoActions.filter { $0.type == .logSet }.compactMap(resolve)
        var options: [CoachPlan.Option] = reply.options.prefix(3).compactMap { option in
            let steps = option.actions.compactMap(resolve)
            guard steps.count == option.actions.count else { return nil }
            let label = option.label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty else { return nil }
            return CoachPlan.Option(label: String(label.prefix(40)), primary: option.primary, steps: steps)
        }
        // Exactly one primary when there are options with changes.
        if let first = options.firstIndex(where: \.primary) ?? options.firstIndex(where: { !$0.steps.isEmpty }) {
            for i in options.indices { options[i].primary = i == first }
        }
        return CoachPlan(message: reply.message, safety: .none, options: options, autoSteps: autos)
    }

    /// Fixed wording and options for pain and red flags.
    static func safetyPlan(_ level: CoachSafety.Level, current: ExerciseEntry?, session: Session) -> CoachPlan {
        if level == .redFlag {
            return CoachPlan(message: CoachSafety.redFlagMessage, safety: .redFlag, options: [
                .init(label: "End workout", primary: true,
                      steps: [.endSession(reason: "Stopped for urgent symptoms", skipAs: .other)]),
            ], autoSteps: [])
        }
        var options: [CoachPlan.Option] = []
        if let current, !current.isComplete {
            options.append(.init(label: "Stop this exercise", primary: true,
                                 steps: [.stopExercise(current, reason: "Pain")]))
        }
        options.append(.init(label: "End workout", primary: options.isEmpty,
                             steps: [.endSession(reason: "Pain", skipAs: .pain)]))
        options.append(.init(label: "It was effort, not pain", primary: false, steps: []))
        return CoachPlan(message: CoachSafety.painMessage, safety: .pain, options: options, autoSteps: [])
    }

    // MARK: Actions

    func resolve(_ a: CoachAction) -> CoachStep? {
        switch a.type {
        case .logSet:
            guard let entry = entry(a.entryID), let index = a.setIndex, let reps = a.actualReps, (0...100).contains(reps) else { return nil }
            let type: SetType = a.warmUp == true ? .warmUp : .working
            guard let set = entry.orderedSets.first(where: { $0.setType == type && $0.index == index }) else { return nil }
            guard let load = snap(a.actualLoadKg ?? set.targetLoadKg, for: entry.performedExercise) else { return nil }
            let rir = type == .working ? a.repsInReserve.map { min(max($0, 0), 4) } : nil
            return .logSet(set, loadKg: load, reps: reps, repsInReserve: rir)

        case .reviseTargets:
            guard let entry = entry(a.entryID), entry.isStrength, let reps = a.targetReps, (1...100).contains(reps),
                  let load = snap(a.targetLoadKg, for: entry.performedExercise) else { return nil }
            let working = entry.workingSets
            let sets: [WorkoutSet]
            if let indexes = a.setIndexes, !indexes.isEmpty {
                let picked = indexes.compactMap { i in working.first { $0.index == i } }
                guard picked.count == indexes.count, picked.allSatisfy({ $0.status == .toDo }) else { return nil }
                sets = picked
            } else {
                sets = working.filter { $0.status == .toDo }
            }
            guard !sets.isEmpty else { return nil }
            if isRestricted(entry.performedExercise),
               sets.contains(where: { load > $0.targetLoadKg || reps > $0.targetReps }) { return nil }
            return .reviseTargets(entry, sets, loadKg: load, reps: reps, reason: a.reason ?? "")

        case .swapExercise:
            guard let entry = entry(a.entryID), !entry.isComplete, let key = a.newExerciseKey,
                  let target = Self.alternatives(for: entry, catalog: catalog, equipment: equipment).first(where: { $0.key == key }),
                  !isRestricted(target) else { return nil }
            let scope: SwapScope = a.scope == "today_and_future" ? .todayAndFuture : .today
            var load: Double?
            if let l = a.targetLoadKg {
                guard let snapped = snap(l, for: target) else { return nil }
                load = snapped
            }
            if let r = a.targetReps, !(1...100).contains(r) { return nil }
            // A stretch or cardio swap keeps its time; only strength takes new load and reps.
            guard entry.isStrength else {
                return .swap(entry, to: target, loadKg: nil, reps: nil, scope: scope, reason: a.reason ?? "")
            }
            return .swap(entry, to: target, loadKg: load, reps: a.targetReps, scope: scope, reason: a.reason ?? "")

        case .undoSwap:
            guard let entry = entry(a.entryID), entry.isSwapped else { return nil }
            return .undoSwap(entry)

        case .extendRest:
            guard let entry = entry(a.entryID), let s = a.seconds, (1...600).contains(s) else { return nil }
            return .extendRest(entry, seconds: s)

        case .shortenSession:
            guard let keep = a.keep, !keep.isEmpty else { return nil }
            var out: [(entry: ExerciseEntry, keep: Int)] = []
            for k in keep {
                guard let e = entry(k.entryID), k.sets >= 0 else { return nil }
                out.append((e, k.sets))
            }
            return .shorten(out, reason: a.reason ?? "Short on time")

        case .endSession:
            return .endSession(reason: a.reason ?? "", skipAs: .shortOnTime)

        case .stopExercise:
            // Pain has its own fixed path; the model can't stop an exercise otherwise.
            return nil

        case .setReminder:
            guard let text = a.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                  let dayString = a.day, let day = Self.parseDay(dayString),
                  day >= JournalCalendar.calendar.startOfDay(for: now) else { return nil }
            return .setReminder(day: day, text: String(text.prefix(200)))
        }
    }

    // MARK: Checks

    private func entry(_ id: String?) -> ExerciseEntry? { CoachIDs.entry(id, in: session) }

    private func isRestricted(_ exercise: Exercise?) -> Bool {
        guard let key = exercise?.key else { return false }
        return restrictedKeys.contains(key)
    }

    /// Snaps to the nearest load the equipment allows. Bodyweight is always 0.
    /// Returns nil when no valid load is near.
    func snap(_ load: Double?, for exercise: Exercise?) -> Double? {
        guard let load, load >= 0, load <= 500 else { return nil }
        if exercise?.isBodyweight == true { return 0 }
        let step = equipment?.step(for: exercise?.equipment ?? []) ?? 2.5
        guard step > 0 else { return load }
        let snapped = (load / step).rounded() * step
        return snapped > 0 ? (snapped * 100).rounded() / 100 : nil
    }

    /// Valid swaps: the catalog alternatives of the planned and performed exercise,
    /// filtered by the equipment profile. Never the exercise already being done.
    static func alternatives(for entry: ExerciseEntry, catalog: [String: Exercise], equipment: EquipmentProfile?) -> [Exercise] {
        var keys: [String] = []
        for ex in [entry.plannedExercise, entry.performedExercise].compactMap({ $0 }) {
            keys.append(ex.key)
            keys.append(contentsOf: ex.alternativeKeys)
        }
        var seen = Set<String>()
        let available = Set(equipment?.equipment ?? [])
        return keys.compactMap { key -> Exercise? in
            guard seen.insert(key).inserted, key != entry.performedExercise?.key, let ex = catalog[key] else { return nil }
            if equipment != nil, !Set(ex.equipment).isSubset(of: available) { return nil }
            return ex
        }
    }

    static func parseDay(_ s: String) -> Date? {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .iso8601)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: String(s.prefix(10)))
    }
}
