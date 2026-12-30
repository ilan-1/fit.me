import Foundation
import SwiftData

/// Every tool output of one turn (and the turn's now block). A reason's evidence refs must
/// appear here: the coach can only cite data it actually looked at.
@MainActor
final class TurnLedger {
    private(set) var texts: [String] = []
    func add(_ text: String) { texts.append(text) }
    func contains(ref: String) -> Bool {
        let r = ref.trimmingCharacters(in: .whitespaces)
        guard r.count >= 4 else { return false }
        return texts.contains { $0.contains(r) }
    }
}

/// The coach's plan tools: the progression engine's suggestions (read) and proposals (write,
/// validated, applied on the user's tap or at once, per the Settings switch).
@MainActor
struct CoachPlanTools {
    let context: ModelContext
    var health: CoachHealthSource?
    var now: () -> Date = { AppClock.now }
    let ledger: TurnLedger
    let turnID: UUID
    var applyMode: CoachApplyMode = .current
    /// Called with each proposal saved this turn.
    var onProposal: (CoachProposal) -> Void = { _ in }

    private var journal: Journal { Journal(context: context, now: now) }
    private var cal: Calendar { JournalCalendar.calendar }
    private var read: CoachReadTools { CoachReadTools(context: context, health: health, now: now) }
    private var advisor: ProgressionAdvisor { ProgressionAdvisor(context: context, now: now(), recovery: health?.recovery) }

    static let names = ["get_next_targets", "change_workouts"]

    var tools: [AgentTool] {
        [
            AgentTool(spec: ToolSpec(
                name: "get_next_targets",
                description: "The progression engine for a planned or in-progress session: per lift, current and suggested target with direction, code, why, principle and evidence refs. Call before any load, rep or set change.",
                parameters: ["type": "object", "additionalProperties": false, "required": ["session"],
                             "properties": ["session": ["type": "string", "description": "Session ref, like s:2026-12-14."]]])) { call in
                let out = try nextTargets(call.args).jsonText
                ledger.add(out)
                return out
            },
            AgentTool(spec: ToolSpec(name: "change_workouts", description: Self.proposeDescription, parameters: Self.proposeSchema)) { call in
                try propose(call.args).jsonText
            },
        ]
    }

    // MARK: get_next_targets

    func nextTargets(_ args: JSONValue) throws -> JSONValue {
        guard let ref = args["session"]?.stringValue, let s = read.session(ref: ref) else {
            throw ToolInputError(message: "No session with that ref. Use get_calendar to find refs.")
        }
        let rows = s.entries(in: .main).compactMap { e -> JSONValue? in
            guard let sug = advisor.suggestion(for: e) else { return nil }
            return [
                "exercise_key": .string(e.performedExercise?.key ?? ""),
                "exercise": .string(e.exerciseName),
                "current_target": .string(Self.target(e)),
                "sets_to_do": .number(Double(e.workingSets.filter { $0.status == .toDo }.count)),
                "suggested": [
                    "load_kg": .number(sug.loadKg), "reps": .number(Double(sug.reps)), "sets": .number(Double(sug.sets)),
                    "target": .string(sug.target), "direction": .string(sug.direction.rawValue),
                    "code": .string(sug.code == .start ? "repeat" : sug.code.rawValue), "why": .string(sug.text),
                    "principle": .string(sug.principle), "evidence": .array(sug.evidence.map { .string($0) }),
                ],
            ]
        }
        return ["session": .string(read.ref(s)), "date": .string(JournalCalendar.ymd.string(from: s.date)),
                "status": .string(s.statusRaw), "lifts": .array(rows),
                "apply_mode": .string(applyMode == .askFirst ? "ask_first" : "automatic")]
    }

    static func target(_ e: ExerciseEntry) -> String {
        let w = e.workingSets
        guard let first = w.first else { return "no working sets" }
        if e.isTimed { return w.count == 1 ? first.targetText : "\(w.count) × \(first.targetText)" }
        return "\(w.count) × \(Load.set(w.map(\.targetLoadKg).max() ?? first.targetLoadKg, w.map(\.targetReps).max() ?? first.targetReps))"
    }

    // MARK: change_workouts

    static let proposeDescription = """
    Change workouts already in the plan, in any part of them (warm_up, main, cardio, stretches; part null = wherever \
    the exercise is). Ops: set_targets (load_kg/reps, or seconds for cardio, stretches and holds, on sets to do; \
    set_labels null = all), add_sets (add_count), remove_sets (set_labels), add_exercise (exercise_key, part, \
    add_count sets, load_kg and reps or seconds, position in its part or null for the end), remove_exercise, \
    move_exercise (position, 1 = first in its part), swap_exercise (new_exercise_key), move_session (new_date \
    yyyy-MM-dd), delete_workout (a planned or finished workout on any day, only when the user asks), correct_set (one \
    set of a finished workout that was logged wrong or left out: one set_label and what was really done, load_kg and \
    reps or seconds; null keeps what was logged; only what the user tells you, one change per set). Unused fields \
    null. The app validates, snaps loads, and shows a card or applies at once (apply_mode).
    """

    /// The reason every load and plan change carries.
    static let reasonSchema: JSONValue = [
        "type": "object", "additionalProperties": false, "required": ["code", "text", "evidence", "principle"],
        "properties": [
            "code": ["type": "string", "enum": .array(CoachReason.codes.map { .string($0) })],
            "text": ["type": "string", "description": "One sentence."],
            "evidence": ["type": "array", "items": ["type": "string"], "description": "Refs from this turn's tool outputs."],
            "principle": ["type": "string", "description": "Rule applied, e.g. double-progression."],
        ],
    ]

    static let partNames: [JSONValue] = SessionBlock.allCases.map { .string(PlanValidator.partName($0)) }

    static var proposeSchema: JSONValue {
        let nullableString: JSONValue = ["type": ["string", "null"]]
        let change: JSONValue = [
            "type": "object", "additionalProperties": false,
            "required": ["op", "session", "exercise_key", "part", "set_labels", "load_kg", "reps", "seconds", "add_count", "position",
                         "new_exercise_key", "new_date", "reason"],
            "properties": [
                "op": ["type": "string", "enum": .array(ProposedChange.Op.workoutOps.map { .string($0.rawValue) })],
                "session": ["type": "string"],
                "exercise_key": nullableString,
                "part": ["type": ["string", "null"], "enum": .array(partNames + [.null])],
                "set_labels": ["type": ["array", "null"], "items": ["type": "string"]],
                "load_kg": ["type": ["number", "null"]],
                "reps": ["type": ["integer", "null"]],
                "seconds": ["type": ["integer", "null"]],
                "add_count": ["type": ["integer", "null"]],
                "position": ["type": ["integer", "null"]],
                "new_exercise_key": nullableString,
                "new_date": nullableString,
                "reason": reasonSchema,
            ],
        ]
        return ["type": "object", "additionalProperties": false, "required": ["summary", "changes"],
                "properties": ["summary": ["type": "string", "description": "Card title."],
                               "changes": ["type": "array", "items": change]]]
    }

    func propose(_ args: JSONValue) throws -> JSONValue {
        let raw = args["changes"]?.arrayValue ?? []
        guard !raw.isEmpty else { throw ToolInputError(message: "changes is empty.") }
        var valid: [ProposedChange] = []
        var rejected: [JSONValue] = []
        var snapped: [JSONValue] = []
        // Sets (or whole entries/sessions) already changed this turn, pending or applied.
        var touched = Set<UUID>()
        for p in ProposalActions(context: context, now: now).proposals(turn: turnID) {
            for c in p.changes where c.isPending || c.isApplied { touched.formUnion(touchedIDs(c)) }
        }
        for (i, item) in raw.enumerated() {
            do {
                let (change, snap) = try validate(item)
                let ids = touchedIDs(change)
                guard touched.isDisjoint(with: ids) else {
                    throw ToolInputError(message: "\(change.exerciseName ?? "That session") already has a change for those sets this turn. Merge them into one change.")
                }
                touched.formUnion(ids)
                valid.append(change)
                if let snap { snapped.append(["index": .number(Double(i)), "note": .string(snap)]) }
            } catch let e as ToolInputError {
                rejected.append(["index": .number(Double(i)), "why": .string(e.message)])
            }
        }
        guard !valid.isEmpty else {
            return ["status": "nothing_valid", "rejected": .array(rejected),
                    "note": "No change was valid. Fix the rejected ones or explain to the user."]
        }
        let summary = args["summary"]?.stringValue ?? "Plan changes"
        let proposal = ProposalActions(context: context, now: now).propose(valid, summary: summary, turnID: turnID, mode: applyMode)
        onProposal(proposal)
        guard case .object(var out) = ProposalActions.result(proposal) else { return .null }
        out["snapped"] = .array(snapped)
        out["rejected"] = .array(rejected)
        return .object(out)
    }

    /// What a change touches: its sets (all open working sets when none are named), its entry for
    /// swaps, or its session for moves. Added sets touch nothing that exists.
    func touchedIDs(_ c: ProposedChange) -> Set<UUID> {
        switch c.op {
        case .moveSession, .deleteWorkout: return [c.sessionID]
        case .correctSet: return Set(c.setIDs)
        case .addSets, .addExercise, .moveExercise, .setCheckpoint, .setGoal, .planSession, .saveRoutine, .deleteRoutine, .updateSetup: return []
        case .swapExercise, .removeExercise, .setTargets, .removeSets:
            if !c.setIDs.isEmpty { return Set(c.setIDs) }
            guard let s = journal.fetchSession(c.sessionID),
                  let e = s.orderedEntries.first(where: { $0.id == c.entryID }) else { return [] }
            let open = Set(e.workingSets.filter { $0.status == .toDo }.map(\.id))
            return c.op == .swapExercise || c.op == .removeExercise ? open.union([e.id]) : open
        }
    }

    // MARK: Validation

    /// Checks one change against the journal and the rules, resolving refs to ids.
    func validate(_ c: JSONValue) throws -> (ProposedChange, String?) {
        guard let opRaw = c["op"]?.stringValue, let op = ProposedChange.Op(rawValue: opRaw), ProposedChange.Op.workoutOps.contains(op) else {
            throw ToolInputError(message: "Unknown op.")
        }
        let reason = try validateReason(c["reason"])
        guard let ref = c["session"]?.stringValue, let session = read.session(ref: ref) else {
            throw ToolInputError(message: "No session with that ref.")
        }
        let fmt = Date.FormatStyle().weekday(.abbreviated).day().month(.abbreviated)
        if op == .deleteWorkout {
            guard session.kind != .rest, session.status != .inProgress else {
                throw ToolInputError(message: "Only a planned or finished workout can be deleted. The user can finish or leave the running one first.")
            }
            let name = session.activityType ?? session.title
            return (ProposedChange(op: op, sessionID: session.id, sessionRef: ref, exerciseName: name.isEmpty ? "workout" : name,
                                   alwaysAsks: session.status.isFinished ? true : nil,
                                   from: session.date.formatted(fmt), to: "deleted", direction: .same, reason: reason), nil)
        }
        if op == .correctSet { return (try correction(c, in: session, ref: ref, reason: reason), nil) }
        guard session.kind == .gym, session.status == .planned || session.status == .inProgress else {
            throw ToolInputError(message: "Only planned or in-progress gym sessions can change (this one is \(session.statusRaw)); in a finished one, correct_set fixes a logged set.")
        }
        guard cal.startOfDay(for: session.date) >= cal.startOfDay(for: now()) else {
            throw ToolInputError(message: "That session is in the past.")
        }

        if op == .moveSession {
            guard session.status == .planned, let d = c["new_date"]?.stringValue.flatMap({ JournalCalendar.ymd.date(from: $0) }),
                  cal.startOfDay(for: d) >= cal.startOfDay(for: now()) else {
                throw ToolInputError(message: "move_session needs a planned session and new_date today or later.")
            }
            return (ProposedChange(op: op, sessionID: session.id, sessionRef: ref, exerciseName: session.title, newDate: d,
                                   from: session.date.formatted(fmt), to: d.formatted(fmt),
                                   direction: .same, reason: reason), nil)
        }

        let part = PlanValidator.block(named: c["part"]?.stringValue)
        if op == .addExercise { return (try addition(c, to: session, ref: ref, part: part, reason: reason), nil) }

        // The lifts first: a bike can be both the warm-up and the cardio.
        guard let key = c["exercise_key"]?.stringValue,
              let entry = (session.entries(in: .main) + session.orderedEntries)
                  .first(where: { $0.performedExercise?.key == key && (part == nil || $0.block == part) }) else {
            throw ToolInputError(message: "That exercise isn't in the workout\(part.map { "'s \(PlanValidator.partName($0))" } ?? "").")
        }
        let ex = entry.performedExercise!
        if op == .removeExercise || op == .moveExercise {
            var change = ProposedChange(op: op, sessionID: session.id, sessionRef: ref, entryID: entry.id, exerciseKey: key,
                                        exerciseName: ex.name, from: session.title, to: "",
                                        direction: op == .removeExercise ? .down : .same, reason: reason)
            if op == .removeExercise {
                guard entry.orderedSets.allSatisfy({ $0.status == .toDo }) else {
                    throw ToolInputError(message: "\(ex.name) is already started. Take out its sets still to do with remove_sets.")
                }
                guard session.entries.count > 1 else { throw ToolInputError(message: "It's the only exercise. Use delete_workout if the user wants the workout gone.") }
            } else {
                let count = session.entries(in: entry.block).count
                guard let p = c["position"]?.intValue, (1...count).contains(p) else {
                    throw ToolInputError(message: "move_exercise needs position 1 to \(count).")
                }
                change.position = p
                change.to = p == 1 ? "first" : p == count ? "last" : "number \(p)"
            }
            return (change, nil)
        }
        let open = entry.workingSets.filter { $0.status == .toDo }
        let labels = c["set_labels"]?.arrayValue?.compactMap(\.stringValue)
        let chosen = labels.map { l in open.filter { l.contains($0.label) } } ?? open
        let suggestion = advisor.suggestion(for: entry)
        let step = ((try? context.fetch(FetchDescriptor<EquipmentProfile>())) ?? []).first?.step(for: ex.equipment) ?? 2.5
        let currentLoad = entry.workingSets.map(\.targetLoadKg).max() ?? 0
        let currentReps = entry.workingSets.map(\.targetReps).max() ?? 0
        var load = c["load_kg"]?.doubleValue
        var reps = c["reps"]?.intValue
        var snapNote: String?
        if let l = load {
            // Added weight can only be changed where the user already trains with it.
            let addsWeight = currentLoad > 0 || (advisor.exposures(of: ex.key).first?.load ?? 0) > 0
            if ex.isBodyweight && l > 0 && !addsWeight { throw ToolInputError(message: "\(ex.name) is bodyweight; use reps, not load.") }
            guard l >= 0, l <= 500 else { throw ToolInputError(message: "load_kg out of range.") }
            let s = (l / step).rounded() * step
            if abs(s - l) > 0.001 { snapNote = "\(Load.kg(l)) snapped to \(Load.kg(s)) (step \(Load.kg(step)))." }
            load = s
        }
        if let r = reps, !(1...50).contains(r) { throw ToolInputError(message: "reps must be 1 to 50.") }
        if reps == 0 { reps = nil }
        let seconds = c["seconds"]?.intValue.flatMap { $0 > 0 ? $0 : nil }
        if let seconds {
            guard entry.isTimed, op == .setTargets else { throw ToolInputError(message: "seconds is only for set_targets on timed sets (cardio, stretches, holds).") }
            guard (5...7200).contains(seconds) else { throw ToolInputError(message: "seconds must be 5 to 7200.") }
        } else if entry.isTimed, op == .setTargets {
            throw ToolInputError(message: "\(ex.name) is timed: give seconds.")
        }
        if !entry.isTimed, entry.block != .main, load ?? 0 > 0 { throw ToolInputError(message: "\(PlanValidator.partName(entry.block)) has no loads; use reps.") }

        // Load safety: what the engine knows wins on pain, readiness and big jumps.
        if let l = load, l > currentLoad + 0.001 {
            let last = advisor.exposures(of: ex.key).first?.load ?? currentLoad
            if suggestion?.code == .avoidDiscomfort {
                throw ToolInputError(message: "\(ex.name) has an active pain restriction: no load increase.")
            }
            if suggestion?.code == .recovery, reason.code != "preference" {
                throw ToolInputError(message: "Readiness holds increases today (\(suggestion?.text ?? "")). Keep the load or use reason code preference if the user asked.")
            }
            if last > 0, l - last > step + 0.001, (l - last) / last > Progression.maxJumpFraction {
                throw ToolInputError(message: "That's more than 10% over the last \(Load.kg(last)). The engine suggests \(suggestion?.target ?? "a smaller step").")
            }
        }

        let engine = suggestion.map { "\($0.target) (\($0.code.rawValue))" }
        var change = ProposedChange(op: op, sessionID: session.id, sessionRef: ref, entryID: entry.id, exerciseKey: ex.key,
                                    exerciseName: ex.name, loadKg: load, reps: reps, from: Self.target(entry), to: "",
                                    direction: .same, reason: reason, engine: engine)
        switch op {
        case .setTargets where seconds != nil:
            let new = seconds!
            guard !chosen.isEmpty else { throw ToolInputError(message: "No sets still to do match set_labels.") }
            guard chosen.contains(where: { $0.targetSeconds != new }) else { throw ToolInputError(message: "That keeps the same time. No change needed.") }
            change.setIDs = labels == nil ? [] : chosen.map(\.id)
            change.loadKg = nil
            change.reps = nil
            change.seconds = new
            change.to = chosen.count == 1 ? Load.duration(new) : "\(chosen.count) × \(Load.duration(new))"
            change.direction = new > (chosen.map(\.targetSeconds).max() ?? 0) ? .up : .down
        case .setTargets:
            guard load != nil || reps != nil else { throw ToolInputError(message: "set_targets needs load_kg or reps.") }
            guard !chosen.isEmpty else { throw ToolInputError(message: "No sets still to do match set_labels.") }
            change.setIDs = labels == nil ? [] : chosen.map(\.id)
            let newLoad = load ?? currentLoad
            let newReps = reps ?? currentReps
            change.to = "\(entry.workingSets.count) × \(Load.set(newLoad, newReps))"
            if chosen.count < entry.workingSets.count { change.to += " (sets \(chosen.map(\.label).joined(separator: ", ")))" }
            change.direction = newLoad > currentLoad + 0.001 || (newLoad == currentLoad && newReps > currentReps) ? .up
                : newLoad < currentLoad - 0.001 || (newLoad == currentLoad && newReps < currentReps) ? .down : .same
            let unchanged = chosen.allSatisfy { abs($0.targetLoadKg - newLoad) < 0.001 && $0.targetReps == newReps }
            if unchanged {
                throw ToolInputError(message: "That keeps the same targets (\(Self.target(entry))). No change needed: just tell the user to keep them.")
            }
        case .addSets:
            guard let n = c["add_count"]?.intValue, (1...3).contains(n) else { throw ToolInputError(message: "add_count must be 1 to 3.") }
            change.addCount = n
            change.to = "\(entry.workingSets.count + n) × \(Load.set(load ?? currentLoad, reps ?? currentReps))"
            change.direction = .up
        case .removeSets:
            guard let labels, !chosen.isEmpty else { throw ToolInputError(message: "remove_sets needs set_labels of sets still to do.") }
            // Mid-workout an exercise not started yet can be dropped whole (its sets are skipped).
            let canDropWhole = session.status == .inProgress && !entry.orderedSets.contains { $0.status == .done }
            guard entry.workingSets.count - chosen.count >= 1 || canDropWhole else {
                throw ToolInputError(message: "Keep at least one working set (an exercise can be dropped whole only in a workout, before it's started).")
            }
            _ = labels
            change.setIDs = chosen.map(\.id)
            let left = entry.workingSets.count - chosen.count
            change.to = left == 0 ? "skipped today" : "\(left) × \(Load.set(currentLoad, currentReps))"
            change.direction = .down
        case .swapExercise:
            guard let newKey = c["new_exercise_key"]?.stringValue, let newEx = journal.exercise(key: newKey) else {
                throw ToolInputError(message: "Unknown new_exercise_key. Use search_exercises.")
            }
            let restricted = ((try? context.fetch(FetchDescriptor<Restriction>())) ?? []).contains { $0.isActive && $0.exerciseKey == newKey }
            if restricted { throw ToolInputError(message: "\(newEx.name) has an active pain restriction.") }
            guard PlanValidator.fits(newEx, entry.block) else {
                throw ToolInputError(message: "\(newEx.name) can't go in \(PlanValidator.partName(entry.block)).")
            }
            guard open.count == entry.workingSets.count else { throw ToolInputError(message: "Can't swap an exercise that has sets done.") }
            change.newExerciseKey = newKey
            change.to = "\(newEx.name), " + (entry.isTimed ? Self.target(entry)
                : "\(entry.workingSets.count) × \(Load.set(load ?? currentLoad, reps ?? currentReps))")
            change.direction = .same
        case .addExercise, .removeExercise, .moveExercise, .moveSession, .deleteWorkout, .correctSet, .setCheckpoint, .setGoal, .planSession,
             .saveRoutine, .deleteRoutine, .updateSetup:
            break
        }
        return (change, snapNote)
    }

    /// correct_set: what was really done in one set of a finished workout. It is a fact, so it isn't snapped to
    /// the gym's steps or held to the engine's limits.
    private func correction(_ c: JSONValue, in session: Session, ref: String, reason: CoachReason) throws -> ProposedChange {
        guard session.kind == .gym, session.status.isFinished else {
            throw ToolInputError(message: "correct_set is for a finished workout (this one is \(session.statusRaw)).")
        }
        let part = PlanValidator.block(named: c["part"]?.stringValue)
        guard let key = c["exercise_key"]?.stringValue,
              let entry = (session.entries(in: .main) + session.orderedEntries)
                  .first(where: { $0.performedExercise?.key == key && (part == nil || $0.block == part) }) else {
            throw ToolInputError(message: "That exercise isn't in the workout.")
        }
        let labels = (c["set_labels"]?.arrayValue ?? []).compactMap(\.stringValue)
        guard labels.count == 1, let set = entry.orderedSets.first(where: { $0.label == labels[0] }) else {
            throw ToolInputError(message: "correct_set needs one set label. This exercise has \(entry.orderedSets.map(\.label).joined(separator: ", ")).")
        }
        // The user said so; the model's own code ("repeat") would read as advice.
        var reason = reason
        reason.code = "preference"
        let wasDone = set.status == .done
        let day = session.date.formatted(Date.FormatStyle().weekday(.abbreviated).day().month(.abbreviated))
        var change = ProposedChange(op: .correctSet, sessionID: session.id, sessionRef: ref, entryID: entry.id, exerciseKey: key,
                                    exerciseName: entry.exerciseName, setIDs: [set.id],
                                    from: "set \(set.label) on \(day), \(wasDone ? set.actualText : "not done")", to: "", direction: .same, reason: reason)
        if set.isTimed {
            guard let seconds = c["seconds"]?.intValue, (1...14_400).contains(seconds) else { throw ToolInputError(message: "Give the seconds done, 1 to 14400.") }
            guard !wasDone || seconds != set.actualSeconds else { throw ToolInputError(message: "It is already logged like that.") }
            change.seconds = seconds
            change.to = Load.duration(seconds)
            return change
        }
        guard let reps = c["reps"]?.intValue ?? (wasDone ? set.actualReps : nil), (1...100).contains(reps) else {
            throw ToolInputError(message: "Give the reps done, 1 to 100.")
        }
        let load = c["load_kg"]?.doubleValue ?? (wasDone ? set.actualLoadKg : nil) ?? set.targetLoadKg
        guard (0...500).contains(load) else { throw ToolInputError(message: "load_kg out of range.") }
        guard !wasDone || reps != set.actualReps || abs(load - (set.actualLoadKg ?? 0)) > 0.001 else {
            throw ToolInputError(message: "It is already logged like that.")
        }
        change.loadKg = load
        change.reps = reps
        change.to = Load.set(load, reps)
        return change
    }

    /// add_exercise: checked like an exercise of a new workout, with the same limit on jumps in weight.
    private func addition(_ c: JSONValue, to session: Session, ref: String, part: SessionBlock?, reason: CoachReason) throws -> ProposedChange {
        guard let key = c["exercise_key"]?.stringValue, let ex = journal.exercise(key: key) else {
            throw ToolInputError(message: "Unknown exercise_key. Use search_exercises.")
        }
        let block = part ?? ex.kind.defaultBlock
        guard !session.entries(in: block).contains(where: { $0.performedExercise?.key == key }) else {
            throw ToolInputError(message: "\(ex.name) is already in the workout. Change its sets instead.")
        }
        let last = advisor.exposures(of: key).first?.load ?? 0
        let seconds = max(c["seconds"]?.intValue ?? 0, 0)
        let load = c["load_kg"]?.doubleValue ?? last
        if block == .main, seconds == 0, !ex.isBodyweight, load <= 0 { throw ToolInputError(message: "Give \(ex.name) a load_kg.") }
        let set = WorkoutItem.Set(loadKg: load, reps: c["reps"]?.intValue ?? 0, seconds: seconds)
        var item = WorkoutItem(exerciseKey: key, sets: Array(repeating: set, count: min(max(c["add_count"]?.intValue ?? 1, 1), 6)), block: block)
        for i in item.sets.indices { item.sets[i].id = UUID() }
        let errors = PlanValidator(context: context, weighted: last > 0 ? [key] : []).check(&item)
        guard errors.isEmpty else { throw ToolInputError(message: errors.joined(separator: " ")) }
        if let top = item.top?.loadKg, last > 0, top > last * (1 + Progression.maxJumpFraction) + 2.5 {
            throw ToolInputError(message: "\(Load.kg(top)) is too big a jump from last time (\(Load.kg(last))).")
        }
        return ProposedChange(op: .addExercise, sessionID: session.id, sessionRef: ref, exerciseKey: key, exerciseName: ex.name,
                              item: item, position: c["position"]?.intValue, from: session.title,
                              to: item.sets.count == 1 ? item.sets[0].text : "\(item.sets.count) × \(item.sets[0].text)",
                              direction: .up, reason: reason)
    }

    func validateReason(_ r: JSONValue?) throws -> CoachReason {
        guard let r, let code = r["code"]?.stringValue, CoachReason.codes.contains(code) else {
            throw ToolInputError(message: "reason.code must be one of: \(CoachReason.codes.joined(separator: ", ")).")
        }
        let text = (r["text"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 8, text.count <= 240 else { throw ToolInputError(message: "reason.text must be one sentence.") }
        let evidence = (r["evidence"]?.arrayValue ?? []).compactMap(\.stringValue)
        guard !evidence.isEmpty else { throw ToolInputError(message: "reason.evidence needs at least one ref from this turn's tool outputs.") }
        let unknown = evidence.filter { !ledger.contains(ref: $0) }
        guard unknown.isEmpty else {
            throw ToolInputError(message: "Evidence refs not seen in this turn's tool outputs: \(unknown.joined(separator: ", ")). Call the tool that returns them first.")
        }
        let principle = (r["principle"]?.stringValue ?? "").trimmingCharacters(in: .whitespaces)
        guard !principle.isEmpty else { throw ToolInputError(message: "reason.principle is required.") }
        return CoachReason(code: code, text: text, evidence: evidence, principle: principle)
    }
}

/// Applying, dismissing and undoing a proposal's changes (the card's buttons and auto mode).
@MainActor
struct ProposalActions {
    let context: ModelContext
    var now: () -> Date = { AppClock.now }
    private var journal: Journal { Journal(context: context, now: now) }

    /// Saves changes as a card. In automatic mode they apply at once, except those that always ask.
    /// Workouts planned again in the same turn join the card that still waits.
    func propose(_ changes: [ProposedChange], summary: String, turnID: UUID, mode: CoachApplyMode) -> CoachProposal {
        func isPlan(_ cs: [ProposedChange]) -> Bool { !cs.isEmpty && cs.allSatisfy { $0.op == .planSession } }
        let proposal: CoachProposal
        if isPlan(changes), let earlier = proposals(turn: turnID).last(where: { isPlan($0.changes) && $0.changes.contains(where: \.isPending) }) {
            earlier.changes = (earlier.changes + changes).sorted { ($0.weekSession?.session.date ?? "") < ($1.weekSession?.session.date ?? "") }
            proposal = earlier
        } else {
            proposal = CoachProposal(createdAt: now(), turnID: turnID, summary: summary, changes: changes, autoApplied: mode == .automatically)
            context.insert(proposal)
        }
        if mode == .automatically { apply(proposal, ids: Set(changes.filter { $0.alwaysAsks != true }.map(\.id))) }
        try? context.save()
        return proposal
    }

    /// What the model is told about the card.
    static func result(_ p: CoachProposal) -> JSONValue {
        let changes = p.changes
        let waiting = changes.contains(where: \.isPending)
        let applied = changes.contains(where: \.isApplied)
        return [
            "proposal_id": .string(String(p.id.uuidString.prefix(8)).lowercased()),
            "status": .string(!waiting ? (changes.allSatisfy(\.isApplied) ? "applied" : "partly_applied")
                              : applied ? "partly_applied_rest_waiting_for_apply" : "shown_to_user_waiting_for_apply"),
            "accepted": .array(changes.map { .string($0.title) }),
            "note": .string(waiting ? "Shown as a card. Tell the user briefly what you propose; they tap Apply."
                            : "Applied. Tell the user briefly what changed; they can Undo on the card."),
        ]
    }

    /// Applies the given changes (nil = every pending one).
    func apply(_ p: CoachProposal, ids: Set<UUID>?) {
        var changes = p.changes
        for i in changes.indices where changes[i].isPending && (ids == nil || ids!.contains(changes[i].id)) {
            if let record = journal.applyCoachChange(changes[i], proposalID: p.id) {
                changes[i].recordID = record.id
            } else {
                changes[i].dismissed = true
            }
        }
        p.changes = changes
        try? context.save()
    }

    func dismiss(_ p: CoachProposal) {
        var changes = p.changes
        for i in changes.indices where changes[i].isPending { changes[i].dismissed = true }
        p.changes = changes
        try? context.save()
    }

    @discardableResult
    func undo(_ p: CoachProposal, change id: UUID) -> Bool {
        var changes = p.changes
        guard let i = changes.firstIndex(where: { $0.id == id }), let rid = changes[i].recordID,
              let record = try? context.fetch(FetchDescriptor<ChangeRecord>(predicate: #Predicate { $0.id == rid })).first,
              journal.undoCoachChange(record) else { return false }
        changes[i].undone = true
        p.changes = changes
        try? context.save()
        return true
    }

    /// The coach swap standing on this exercise, while it can still be undone (no working set done).
    func undoableSwap(on entry: ExerciseEntry) -> ChangeRecord? {
        guard entry.isSwapped, let session = entry.session, entry.workingSets.allSatisfy({ $0.status == .toDo }) else { return nil }
        return journal.coachChanges(for: session).last { $0.journalAction == .swapExercise && $0.targetIDs.first == entry.id }
    }

    /// Undoes a change outside its card (the exercise itself, a recap), and marks it undone on the card.
    @discardableResult
    func undoRecord(_ record: ChangeRecord) -> Bool {
        if let id = record.proposalID,
           let p = try? context.fetch(FetchDescriptor<CoachProposal>(predicate: #Predicate { $0.id == id })).first,
           let c = p.changes.first(where: { $0.recordID == record.id }) {
            return undo(p, change: c.id)
        }
        guard journal.undoCoachChange(record) else { return false }
        try? context.save()
        return true
    }

    func proposals(turn: UUID) -> [CoachProposal] {
        let d = FetchDescriptor<CoachProposal>(predicate: #Predicate { $0.turnID == turn }, sortBy: [SortDescriptor(\.createdAt)])
        return (try? context.fetch(d)) ?? []
    }
}
