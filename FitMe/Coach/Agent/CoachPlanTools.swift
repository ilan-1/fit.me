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

    static let names = ["get_next_targets", "propose_plan_changes"]

    /// Days ahead (from today) a planned session must fall within for the plan tools to be offered.
    static let horizonDays = 7

    /// Whether a planned or in-progress gym session exists from today through the horizon.
    var hasChangeableSession: Bool {
        let today = cal.startOfDay(for: now())
        let end = cal.date(byAdding: .day, value: Self.horizonDays + 1, to: today)!
        return journal.sessions(from: today, to: end).contains {
            $0.kind == .gym && !$0.isHidden && ($0.status == .planned || $0.status == .inProgress)
        }
    }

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
            AgentTool(spec: ToolSpec(name: "propose_plan_changes", description: Self.proposeDescription, parameters: Self.proposeSchema)) { call in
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
        return "\(w.count) × \(Load.set(w.map(\.targetLoadKg).max() ?? first.targetLoadKg, w.map(\.targetReps).max() ?? first.targetReps))"
    }

    // MARK: propose_plan_changes

    static let proposeDescription = """
    Change a planned or in-progress session. Ops: set_targets (load_kg/reps on sets to do; set_labels null = all), \
    add_sets (add_count), remove_sets (set_labels), swap_exercise (new_exercise_key), move_session (new_date \
    yyyy-MM-dd). Unused fields null. The app validates, snaps loads, and shows a card or applies at once (apply_mode).
    """

    static var proposeSchema: JSONValue {
        let nullableString: JSONValue = ["type": ["string", "null"]]
        let reason: JSONValue = [
            "type": "object", "additionalProperties": false, "required": ["code", "text", "evidence", "principle"],
            "properties": [
                "code": ["type": "string", "enum": .array(CoachReason.codes.map { .string($0) })],
                "text": ["type": "string", "description": "One sentence."],
                "evidence": ["type": "array", "items": ["type": "string"], "description": "Refs from this turn's tool outputs."],
                "principle": ["type": "string", "description": "Rule applied, e.g. double-progression."],
            ],
        ]
        let change: JSONValue = [
            "type": "object", "additionalProperties": false,
            "required": ["op", "session", "exercise_key", "set_labels", "load_kg", "reps", "add_count", "new_exercise_key", "new_date", "reason"],
            "properties": [
                "op": ["type": "string", "enum": .array(ProposedChange.Op.planOps.map { .string($0.rawValue) })],
                "session": ["type": "string"],
                "exercise_key": nullableString,
                "set_labels": ["type": ["array", "null"], "items": ["type": "string"]],
                "load_kg": ["type": ["number", "null"]],
                "reps": ["type": ["integer", "null"]],
                "add_count": ["type": ["integer", "null"]],
                "new_exercise_key": nullableString,
                "new_date": nullableString,
                "reason": reason,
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
        let proposal = CoachProposal(createdAt: now(), turnID: turnID, summary: summary, changes: valid,
                                     autoApplied: applyMode == .automatically)
        context.insert(proposal)
        if applyMode == .automatically {
            ProposalActions(context: context, now: now).apply(proposal, ids: nil)
        }
        try? context.save()
        onProposal(proposal)
        let state = proposal.changes
        return [
            "proposal_id": .string(String(proposal.id.uuidString.prefix(8)).lowercased()),
            "status": .string(applyMode == .automatically
                              ? (state.allSatisfy(\.isApplied) ? "applied" : "partly_applied")
                              : "shown_to_user_waiting_for_apply"),
            "accepted": .array(state.map { .string($0.title) }),
            "snapped": .array(snapped),
            "rejected": .array(rejected),
            "note": .string(applyMode == .automatically
                            ? "Applied. Tell the user briefly what changed; they can Undo on the card."
                            : "Shown as a card. Tell the user briefly what you propose; they tap Apply."),
        ]
    }

    /// What a change touches: its sets (all open working sets when none are named), its entry for
    /// swaps, or its session for moves. Added sets touch nothing that exists.
    func touchedIDs(_ c: ProposedChange) -> Set<UUID> {
        switch c.op {
        case .moveSession: return [c.sessionID]
        case .addSets, .setCheckpoint, .setGoal, .planSession: return []
        case .swapExercise, .setTargets, .removeSets:
            if c.op != .swapExercise, !c.setIDs.isEmpty { return Set(c.setIDs) }
            guard let s = journal.fetchSession(c.sessionID),
                  let e = s.orderedEntries.first(where: { $0.id == c.entryID }) else { return [] }
            let open = Set(e.workingSets.filter { $0.status == .toDo }.map(\.id))
            return c.op == .swapExercise ? open.union([e.id]) : open
        }
    }

    // MARK: Validation

    /// Checks one change against the journal and the rules, resolving refs to ids.
    func validate(_ c: JSONValue) throws -> (ProposedChange, String?) {
        guard let opRaw = c["op"]?.stringValue, let op = ProposedChange.Op(rawValue: opRaw), ProposedChange.Op.planOps.contains(op) else {
            throw ToolInputError(message: "Unknown op.")
        }
        let reason = try validateReason(c["reason"])
        guard let ref = c["session"]?.stringValue, let session = read.session(ref: ref) else {
            throw ToolInputError(message: "No session with that ref.")
        }
        guard session.kind == .gym, session.status == .planned || session.status == .inProgress else {
            throw ToolInputError(message: "Only planned or in-progress gym sessions can change (this one is \(session.statusRaw)).")
        }
        guard cal.startOfDay(for: session.date) >= cal.startOfDay(for: now()) else {
            throw ToolInputError(message: "That session is in the past.")
        }

        if op == .moveSession {
            guard session.status == .planned, let d = c["new_date"]?.stringValue.flatMap({ JournalCalendar.ymd.date(from: $0) }),
                  cal.startOfDay(for: d) >= cal.startOfDay(for: now()) else {
                throw ToolInputError(message: "move_session needs a planned session and new_date today or later.")
            }
            let fmt = Date.FormatStyle().weekday(.abbreviated).day().month(.abbreviated)
            return (ProposedChange(op: op, sessionID: session.id, sessionRef: ref, exerciseName: session.title, newDate: d,
                                   from: session.date.formatted(fmt), to: d.formatted(fmt),
                                   direction: .same, reason: reason), nil)
        }

        guard let key = c["exercise_key"]?.stringValue,
              let entry = session.entries(in: .main).first(where: { $0.performedExercise?.key == key }) else {
            throw ToolInputError(message: "That exercise isn't in the session's main block.")
        }
        let ex = entry.performedExercise!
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
            guard open.count == entry.workingSets.count else { throw ToolInputError(message: "Can't swap an exercise that has sets done.") }
            change.newExerciseKey = newKey
            change.to = "\(newEx.name), \(entry.workingSets.count) × \(Load.set(load ?? currentLoad, reps ?? currentReps))"
            change.direction = .same
        case .moveSession, .setCheckpoint, .setGoal, .planSession:
            break
        }
        return (change, snapNote)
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

    /// Undoes a swap from the exercise itself, and marks it undone on its proposal card.
    func undoSwap(_ record: ChangeRecord) {
        let all = (try? context.fetch(FetchDescriptor<CoachProposal>())) ?? []
        for p in all {
            if let c = p.changes.first(where: { $0.recordID == record.id }) {
                undo(p, change: c.id)
                return
            }
        }
        if journal.undoCoachChange(record) { try? context.save() }
    }

    func proposals(turn: UUID) -> [CoachProposal] {
        let d = FetchDescriptor<CoachProposal>(predicate: #Predicate { $0.turnID == turn }, sortBy: [SortDescriptor(\.createdAt)])
        return (try? context.fetch(d)) ?? []
    }
}
