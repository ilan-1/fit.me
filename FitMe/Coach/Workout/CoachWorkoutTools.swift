import Foundation
import Observation
import SwiftData

/// What the coach can see and do on the workout screen while a session runs. The screen owns
/// it; the agent reads where the user is and asks the screen to extend the rest timer.
@MainActor
@Observable
final class WorkoutLink {
    let sessionID: UUID
    var currentEntryID: UUID?
    @ObservationIgnored var restSecondsLeft: @MainActor () -> Int? = { nil }
    @ObservationIgnored var extendRest: @MainActor (Int) -> Void = { _ in }

    init(sessionID: UUID, currentEntryID: UUID? = nil) {
        self.sessionID = sessionID
        self.currentEntryID = currentEntryID
    }
}

/// The in-workout tools: log_sets (reported sets save at once, undoable) and workout_control
/// (more rest at once; ending the workout waits for the user's tap on Finish).
@MainActor
struct CoachWorkoutTools {
    let context: ModelContext
    var now: () -> Date = { AppClock.now }
    let ledger: TurnLedger
    let turnID: UUID
    let link: WorkoutLink
    /// Called when the coach offers to end the workout, with its reason.
    var onFinishOffered: @MainActor (String) -> Void = { _ in }

    static let names = ["log_sets", "workout_control"]

    private var journal: Journal { Journal(context: context, now: now) }
    private var read: CoachReadTools { CoachReadTools(context: context, now: now) }
    var session: Session? { journal.fetchSession(link.sessionID) }

    var tools: [AgentTool] {
        [
            AgentTool(spec: ToolSpec(name: "log_sets", description: Self.logDescription, parameters: Self.logSchema)) { call in
                try logSets(call.args).jsonText
            },
            AgentTool(spec: ToolSpec(name: "workout_control", description: Self.controlDescription, parameters: Self.controlSchema)) { call in
                try control(call.args).jsonText
            },
        ]
    }

    // MARK: log_sets

    static let logDescription = """
    Save sets the user says they just did in today's workout. Saves at once (the user can Undo). exercise_key and \
    set_label from the workout block; load_kg null = that set's target load, and for body weight \
    exercises only the added weight, never the user's own weight; rir null if not said ("nothing left" = 0); \
    seconds only for timed sets. An already logged set is corrected.
    """

    static var logSchema: JSONValue {
        let set: JSONValue = [
            "type": "object", "additionalProperties": false,
            "required": ["exercise_key", "set_label", "load_kg", "reps", "rir", "seconds"],
            "properties": [
                "exercise_key": ["type": "string"],
                "set_label": ["type": "string", "description": "\"1\", \"2\" or a warm-up \"W1\"."],
                "load_kg": ["type": ["number", "null"]],
                "reps": ["type": ["integer", "null"]],
                "rir": ["type": ["integer", "null"]],
                "seconds": ["type": ["integer", "null"]],
            ],
        ]
        return ["type": "object", "additionalProperties": false, "required": ["sets"],
                "properties": ["sets": ["type": "array", "items": set]]]
    }

    func logSets(_ args: JSONValue) throws -> JSONValue {
        guard let session, session.status == .inProgress || session.status == .planned else {
            throw ToolInputError(message: "No workout in progress.")
        }
        let items = args["sets"]?.arrayValue ?? []
        guard !items.isEmpty, items.count <= 10 else { throw ToolInputError(message: "sets must have 1 to 10 items.") }
        var saved: [JSONValue] = []
        var rejected: [JSONValue] = []
        for (i, item) in items.enumerated() {
            do {
                saved.append(try logOne(item, in: session))
            } catch let e as ToolInputError {
                rejected.append(["index": .number(Double(i)), "why": .string(e.message)])
            }
        }
        try? context.save()
        var out: [String: JSONValue] = [
            "ref": .string(read.ref(session)),
            "saved": .array(saved),
            "rejected": .array(rejected),
        ]
        if let next = nextUp(session) { out["next"] = .string(next) }
        out["note"] = .string(saved.isEmpty
                              ? "Nothing was saved. Fix the rejected sets or ask the user."
                              : "Saved; the user sees each with Undo. Mention the save in a few words.")
        let result = JSONValue.object(out)
        // The workout ref and saved sets are evidence for this turn's proposal.
        ledger.add(result.jsonText)
        return result
    }

    private func logOne(_ item: JSONValue, in session: Session) throws -> JSONValue {
        guard let key = item["exercise_key"]?.stringValue,
              let entry = session.orderedEntries.first(where: { $0.performedExercise?.key == key }) else {
            throw ToolInputError(message: "That exercise isn't in today's workout.")
        }
        let label = (item["set_label"]?.stringValue ?? "").trimmingCharacters(in: .whitespaces).uppercased()
        guard let set = entry.orderedSets.first(where: { $0.label == label }) else {
            throw ToolInputError(message: "\(entry.exerciseName) has sets \(entry.orderedSets.map(\.label).joined(separator: ", ")).")
        }
        let ex = entry.performedExercise
        if set.isTimed {
            let seconds = item["seconds"]?.intValue ?? set.targetSeconds
            guard (1...14_400).contains(seconds) else { throw ToolInputError(message: "seconds out of range.") }
            if set.status == .done {
                journal.coachCorrect(set, loadKg: 0, reps: 0, repsInReserve: nil, seconds: seconds, coachRequestID: turnID)
            } else {
                journal.log(set, loadKg: 0, reps: 0, seconds: seconds, via: .coach, coachRequestID: turnID)
            }
            return ["set": .string("\(entry.exerciseName) \(set.label)"), "done": .string(Load.duration(seconds))]
        }
        guard let reps = item["reps"]?.intValue, (0...100).contains(reps) else {
            throw ToolInputError(message: "reps is required (0 to 100) for \(entry.exerciseName).")
        }
        // Stretches and warm-up moves are never loaded; pull-ups and dips can have weight added.
        let load = ex?.isBodyweight == true && ex?.kind != .strength ? 0 : item["load_kg"]?.doubleValue ?? set.targetLoadKg
        guard load >= 0, load <= 500 else { throw ToolInputError(message: "load_kg out of range.") }
        let rir = item["rir"]?.intValue.map { min(max($0, 0), 4) }
        if set.status == .done {
            journal.coachCorrect(set, loadKg: load, reps: reps, repsInReserve: rir, coachRequestID: turnID)
        } else {
            journal.log(set, loadKg: load, reps: reps, repsInReserve: entry.isStrength ? rir : nil, via: .coach, coachRequestID: turnID)
        }
        var row: [String: JSONValue] = [
            "set": .string("\(entry.exerciseName) set \(set.label)"),
            "done": .string(Load.set(load, reps) + (rir.map { ", RIR \($0)" } ?? "")),
            "target": .string(Load.set(set.targetLoadKg, set.targetReps)),
        ]
        let short = set.targetReps - reps
        if set.setType == .working {
            row["vs_target"] = .string(short > 0 ? "\(short) short" : short < 0 ? "\(-short) over" : "hit")
            row["sets_left"] = .number(Double(entry.workingSets.filter { $0.status == .toDo }.count))
        }
        return .object(row)
    }

    // MARK: workout_control

    static let controlDescription = """
    extend_rest: more rest now (seconds 15-300; applies at once). end_session: offer to finish the workout now; the app \
    shows a Finish button and saves sets not done as skipped when the user taps it.
    """

    static var controlSchema: JSONValue {
        ["type": "object", "additionalProperties": false, "required": ["action", "seconds", "reason"],
         "properties": [
            "action": ["type": "string", "enum": ["extend_rest", "end_session"]],
            "seconds": ["type": ["integer", "null"]],
            "reason": ["type": "string", "description": "A few words."],
         ]]
    }

    func control(_ args: JSONValue) throws -> JSONValue {
        guard let session, session.status == .inProgress || session.status == .planned else {
            throw ToolInputError(message: "No workout in progress.")
        }
        let reason = args["reason"]?.stringValue ?? ""
        switch args["action"]?.stringValue {
        case "extend_rest":
            guard let s = args["seconds"]?.intValue, (15...300).contains(s) else {
                throw ToolInputError(message: "seconds must be 15 to 300.")
            }
            if let entry = currentEntry(session) {
                journal.extendRest(entry, by: s, coachRequestID: turnID)
                try? context.save()
            }
            link.extendRest(s)
            var out: [String: JSONValue] = ["status": "applied", "note": .string("Rest is \(s) seconds longer now.")]
            if let next = nextUp(session) { out["next"] = .string(next) }
            return .object(out)
        case "end_session":
            onFinishOffered(reason)
            let left = session.strengthEntries.flatMap(\.workingSets).filter { $0.status == .toDo }.count
            return ["status": "shown_to_user_waiting_for_tap",
                    "working_sets_not_done": .number(Double(left)),
                    "note": "A Finish button is shown. Tell the user in a few words; what they did is saved."]
        default:
            throw ToolInputError(message: "action must be extend_rest or end_session.")
        }
    }

    // MARK: The workout block

    /// "Barbell bench press set 3: 60 kg × 8 (last time today: 60 kg × 8, RIR 1)": the next set
    /// to do, on the current exercise or the next one not finished.
    func nextUp(_ session: Session) -> String? {
        let current = currentEntry(session)
        let entry = (current?.isComplete == false ? current : nil) ?? session.orderedEntries.first { !$0.isComplete }
        guard let entry, let next = entry.nextSet else { return "Nothing left: the workout can be finished." }
        var s = "\(entry.exerciseName) set \(next.label): \(next.targetText)"
        if let last = entry.orderedSets.last(where: { $0.status == .done && $0.setType == next.setType }) {
            s += " (previous set today: \(last.actualText)\(last.repsInReserve.map { ", RIR \($0)" } ?? ""))"
        }
        return s
    }

    func currentEntry(_ session: Session) -> ExerciseEntry? {
        session.orderedEntries.first { $0.id == link.currentEntryID } ?? session.orderedEntries.first { !$0.isComplete }
    }

    /// The workout as the coach sees it each turn: exercises, set labels, targets, what's done,
    /// the current exercise and rest left, and swap options for exercises not started.
    func describe() -> String? {
        guard let session else { return nil }
        var lines: [String] = []
        let t = DateFormatter()
        t.locale = Locale(identifier: "en_US_POSIX")
        t.dateFormat = "HH:mm"
        var head = "Workout in progress: \(session.title) (ref \(read.ref(session)))"
        if let started = session.startedAt {
            head += ", started \(t.string(from: started)), \(max(0, Int(now().timeIntervalSince(started) / 60))) min in"
        }
        head += ", planned \(session.plannedDurationMin) min"
        if let rest = link.restSecondsLeft(), rest > 0 { head += ". Rest left: \(rest) s" }
        lines.append(head + ".")
        let current = currentEntry(session)
        let catalog = Dictionary(((try? context.fetch(FetchDescriptor<Exercise>())) ?? []).map { ($0.key, $0) }) { a, _ in a }
        let equipment = try? context.fetch(FetchDescriptor<EquipmentProfile>()).first
        let restricted = Set(((try? context.fetch(FetchDescriptor<Restriction>())) ?? []).filter(\.isActive).map(\.exerciseKey))
        for entry in session.orderedEntries {
            let key = entry.performedExercise?.key ?? ""
            let sets = entry.orderedSets.map { s -> String in
                switch s.status {
                case .done:
                    let rir = s.repsInReserve.map { " RIR \($0)" } ?? ""
                    return "\(s.label) \(s.targetText) done \(s.actualText)\(rir)"
                case .skipped: return "\(s.label) skipped"
                case .toDo: return "\(s.label) \(s.targetText) to do"
                }
            }
            let mark = entry.id == current?.id ? "CURRENT " : ""
            var line = "- \(mark)\(entry.exerciseName) (\(key), \(entry.block.rawValue)): " + sets.joined(separator: "; ")
            if entry.block == .main, entry.isStrength,
               !entry.orderedSets.contains(where: { $0.status == .done }) || entry.id == current?.id {
                let alts = Self.alternatives(for: entry, catalog: catalog, equipment: equipment)
                    .filter { !restricted.contains($0.key) }.prefix(4)
                if !alts.isEmpty { line += ". Swap options: " + alts.map(\.key).joined(separator: ", ") }
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    /// Swaps for an entry: the catalog alternatives of the planned and performed exercise that the
    /// user's equipment allows. Never the exercise already being done.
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
}
