import Foundation
import SwiftData

/// Changes that last: the user's routines (`save_routine`, offered after get_week_review, which lists
/// them) and how they train (`update_setup`).
@MainActor
struct CoachSetupTools {
    let context: ModelContext
    var health: CoachHealthSource?
    var now: () -> Date = { AppClock.now }
    let ledger: TurnLedger
    let turnID: UUID
    var applyMode: CoachApplyMode = .current

    static let names = ["save_routine", "update_setup"]
    private static let dayNames = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

    private var journal: Journal { Journal(context: context, now: now) }
    private var week: CoachWeekTools {
        CoachWeekTools(context: context, health: health, now: now, ledger: ledger, turnID: turnID, applyMode: applyMode)
    }

    var tools: [AgentTool] {
        [
            AgentTool(spec: ToolSpec(name: "save_routine", description: Self.routineDescription, parameters: Self.routineSchema),
                      unlockedBy: "get_week_review") { call in
                try saveRoutine(call.args).jsonText
            },
            AgentTool(spec: ToolSpec(name: "update_setup", description: Self.setupDescription, parameters: Self.setupSchema)) { call in
                try updateSetup(call.args).jsonText
            },
        ]
    }

    // MARK: save_routine

    static let routineDescription = """
    Create, change or delete a saved routine, only when the user asks for it. action create: name and exercises (or \
    from_workout, the ref of a workout to save as it is). change: routine is its ref; give only what changes, and \
    exercises as the full new list of a part (parts you leave out stay). delete: routine is its ref. The app adds a warm-up and stretches when they are \
    left out, and shows a card or applies it. Planned workouts made from the routine don't change.
    """

    static var routineSchema: JSONValue {
        let string: JSONValue = ["type": ["string", "null"]]
        return ["type": "object", "additionalProperties": false,
                "required": ["action", "routine", "name", "minutes", "from_workout", "exercises", "no_cardio", "why"],
                "properties": ["action": ["type": "string", "enum": ["create", "change", "delete"]],
                               "routine": string, "name": string, "minutes": ["type": ["integer", "null"]], "from_workout": string,
                               "exercises": ["type": ["array", "null"], "items": CoachWeekTools.exerciseSchema(reason: nil)],
                               "no_cardio": ["type": "boolean", "description": "true takes the routine's cardio out."],
                               "why": ["type": "string", "description": "One short sentence for the card."]]]
    }

    func saveRoutine(_ args: JSONValue) throws -> JSONValue {
        let reason = try why(args)
        let action = args["action"]?.stringValue ?? ""
        let existing = try week.routine(args["routine"])
        if action != "create", existing == nil { throw ToolInputError(message: "\(action) needs routine, a ref from plan_week.routines.") }
        if action == "delete", let existing {
            return propose([ProposedChange(op: .deleteRoutine, sessionID: existing.id, sessionRef: CoachWeekTools.ref(existing), exerciseName: existing.name,
                                           from: existing.name, to: "deleted", direction: .same, reason: reason)], "Delete a routine")
        }
        guard action == "create" || action == "change" else { throw ToolInputError(message: "action must be create, change or delete.") }
        let old = action == "change" ? existing : nil

        let name = (args["name"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let title = name.isEmpty ? old?.name ?? "" : String(name.prefix(60))
        guard !title.isEmpty else { throw ToolInputError(message: "Give the routine a name.") }
        guard !journal.routines().contains(where: { $0.id != old?.id && $0.name.lowercased() == title.lowercased() }) else {
            throw ToolInputError(message: "There is already a routine called \(title). Change that one, or use another name.")
        }
        let workout = try args["from_workout"]?.stringValue.map { ref -> Session in
            guard let s = CoachReadTools(context: context, now: now).session(ref: ref), s.kind == .gym else {
                throw ToolInputError(message: "No gym workout with the ref \(ref).")
            }
            return s
        }
        let minutes = min(max(args["minutes"]?.intValue ?? old?.plannedMinutes ?? workout?.plannedDurationMin
                              ?? journal.schedule()?.sessionLengthMin ?? 60, 10), 240)
        let noCardio = args["no_cardio"]?.boolValue ?? false
        var items = old?.items ?? []
        if let list = args["exercises"]?.arrayValue, !list.isEmpty {
            var plan = CoachWeekTools.workout(args, date: "")
            let weighted = Set(plan.lifts.filter { ($0.top?.loadKg ?? 0) > 0 }.map(\.exerciseKey))
            // Parts the coach leaves out of a change stay as they are.
            if plan.lifts.isEmpty, let old { plan.items += journal.items(of: old).filter { $0.block == .main } }
            let errors = week.complete(&plan, from: old, minutes: minutes, noCardio: noCardio, weighted: weighted).errors
            guard errors.isEmpty else { throw ToolInputError(message: errors.joined(separator: " ")) }
            items = plan.items
        } else if let workout {
            items = journal.routineItems(from: workout)
        }
        if noCardio { items = journal.placed(items).filter { $0.block != .cardio } }
        guard !items.isEmpty else { throw ToolInputError(message: "Give the routine's exercises, or from_workout.") }
        let new = RoutineCopy(name: title, minutes: minutes, items: items, createdAt: now())
        if let old, old.name == title, old.plannedMinutes == minutes, old.items == items {
            throw ToolInputError(message: "That changes nothing in \(title).")
        }
        return propose([ProposedChange(op: .saveRoutine, sessionID: old?.id ?? UUID(), sessionRef: old.map(CoachWeekTools.ref) ?? "",
                                       exerciseName: title, routine: new, from: old?.name ?? "", to: title,
                                       direction: .same, reason: reason)], old == nil ? "Save a routine" : "Change a routine")
    }

    // MARK: update_setup

    static let setupDescription = """
    Change the user's lasting weekly schedule when they ask: gym_days (the full list of days), session_length_min \
    and other_sports (the full list; [] for none). Null keeps what is there. get_profile shows what it is now. Not \
    for one odd week: plan that week instead. Workouts already planned don't move.
    """

    static var setupSchema: JSONValue {
        let days: JSONValue = ["type": "string", "enum": .array(dayNames.map { .string($0) })]
        let sport: JSONValue = ["type": "object", "additionalProperties": false, "required": ["name", "days", "main"],
                                "properties": ["name": ["type": "string"], "days": ["type": "array", "items": days],
                                               "main": ["type": "boolean", "description": "The gym fits around it."]]]
        return ["type": "object", "additionalProperties": false, "required": ["gym_days", "session_length_min", "other_sports", "why"],
                "properties": ["gym_days": ["type": ["array", "null"], "items": days],
                               "session_length_min": ["type": ["integer", "null"]],
                               "other_sports": ["type": ["array", "null"], "items": sport],
                               "why": ["type": "string", "description": "One short sentence for the card."]]]
    }

    func updateSetup(_ args: JSONValue) throws -> JSONValue {
        let reason = try why(args)
        guard let schedule = journal.schedule() else { throw ToolInputError(message: "There is no schedule yet. The user sets it up in Settings.") }
        var changes: [ProposedChange] = []
        func add(_ name: String, _ setup: SetupChange, from: String, to: String) {
            guard from != to else { return }
            changes.append(ProposedChange(op: .updateSetup, sessionID: UUID(), sessionRef: "profile", exerciseName: name, setup: setup,
                                          from: from, to: to, direction: .same, reason: reason))
        }
        if let raw = args["gym_days"]?.arrayValue {
            let days = try Self.days(raw)
            guard !days.isEmpty else { throw ToolInputError(message: "gym_days needs at least one day.") }
            add("Gym days", SetupChange(gymDays: days), from: Self.dayList(schedule.preferredDays), to: Self.dayList(days))
        }
        if let minutes = args["session_length_min"]?.intValue {
            guard (15...240).contains(minutes) else { throw ToolInputError(message: "session_length_min must be 15 to 240.") }
            add("Workout length", SetupChange(sessionLengthMin: minutes), from: "\(schedule.sessionLengthMin) min", to: "\(minutes) min")
        }
        if let raw = args["other_sports"]?.arrayValue {
            let sports = try raw.compactMap { s -> SportHabit? in
                guard let name = s["name"]?.stringValue?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
                return SportHabit(name: name, usualDays: try Self.days(s["days"]?.arrayValue ?? []), isMain: s["main"]?.boolValue ?? false)
            }
            func text(_ list: [SportHabit]) -> String {
                list.isEmpty ? "none" : list.map { $0.usualDays.isEmpty ? $0.name : "\($0.name) on \(Self.dayList($0.usualDays))" }.joined(separator: "; ")
            }
            add("Other sports", SetupChange(otherSports: sports), from: text(schedule.otherSports), to: text(sports))
        }
        guard !changes.isEmpty else { throw ToolInputError(message: "Nothing changes: the schedule already is like that.") }
        return propose(changes, "Change your schedule")
    }

    private static func days(_ raw: [JSONValue]) throws -> [Int] {
        try Set(raw.map { v -> Int in
            guard let i = dayNames.firstIndex(of: v.stringValue ?? "") else { throw ToolInputError(message: "Days are \(dayNames.joined(separator: ", ")).") }
            return i + 1
        }).sorted()
    }

    private static func dayList(_ days: [Int]) -> String {
        days.sorted().compactMap { dayNames.indices.contains($0 - 1) ? dayNames[$0 - 1] : nil }.joined(separator: ", ")
    }

    // MARK: Shared

    /// The user asked for these changes, so one sentence is enough: no evidence to look up.
    private func why(_ args: JSONValue) throws -> CoachReason {
        let text = (args["why"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ToolInputError(message: "why is required: one short sentence.") }
        return CoachReason(code: "preference", text: String(text.prefix(240)), evidence: [], principle: "")
    }

    private func propose(_ changes: [ProposedChange], _ summary: String) -> JSONValue {
        ProposalActions.result(ProposalActions(context: context, now: now).propose(changes, summary: summary, turnID: turnID, mode: applyMode))
    }
}
