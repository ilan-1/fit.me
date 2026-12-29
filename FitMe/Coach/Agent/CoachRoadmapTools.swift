import Foundation
import SwiftData

/// The goal roadmap tools: `get_goal_roadmap` (read) and `propose_roadmap` (write, offered only
/// after get_goal_roadmap ran in the turn, so other turns don't pay for its schema). Proposals go
/// through the same cards, Ask first / Automatically switch and Undo as plan changes.
@MainActor
struct CoachRoadmapTools {
    let context: ModelContext
    var health: CoachHealthSource?
    var now: () -> Date = { AppClock.now }
    let ledger: TurnLedger
    let turnID: UUID
    var applyMode: CoachApplyMode = .current
    var onProposal: (CoachProposal) -> Void = { _ in }

    static let names = ["get_goal_roadmap", "propose_roadmap"]

    private var journal: Journal { Journal(context: context, now: now) }
    private var cal: Calendar { JournalCalendar.calendar }
    private var roadmap: GoalRoadmap { GoalRoadmap(context: context, now: now(), health: health?.recovery) }
    private var plan: CoachPlanTools { CoachPlanTools(context: context, health: health, now: now, ledger: ledger, turnID: turnID) }

    var tools: [AgentTool] {
        [
            AgentTool(spec: ToolSpec(
                name: "get_goal_roadmap",
                description: "The goals: the main goal's roadmap (metric, current value, end value, the week 4, 8 and 12 checkpoints with reasons, on track, ahead or behind, the believable weekly rate) and the user's other goals (up to 5 in all) with their progress. Call before talking about goals or proposing goals or a roadmap.",
                parameters: ["type": "object", "additionalProperties": false, "required": [], "properties": [:]])) { _ in
                let out = get().jsonText
                ledger.add(out)
                return out
            },
            AgentTool(spec: ToolSpec(name: "propose_roadmap", description: Self.proposeDescription, parameters: Self.proposeSchema),
                      unlockedBy: "get_goal_roadmap") { call in
                try propose(call.args).jsonText
            },
        ]
    }

    // MARK: get_goal_roadmap

    func get() -> JSONValue {
        let all = journal.activeGoals()
        let slots = JSONValue.number(Double(Journal.maxGoals - all.count))
        guard let g = all.first else {
            return ["goal": .null, "other_goals": [], "goal_slots_left": slots,
                    "note": "No goals yet. Propose up to 5 with propose_roadmap (new_goals) once you know what the user wants."]
        }
        let perWeek = journal.sessionsDonePerWeek(weeks: 26, now: now())
        let streak = Metrics.streak(sessionsDonePerWeek: perWeek, weeklyTarget: journal.schedule()?.weeklySessionTarget ?? 0)
        let others: [JSONValue] = all.dropFirst().map { o in
            [
                "ref": .string(Journal.goalRef(o)), "statement": .string(o.statement), "kind": .string(o.kindRaw),
                "progress": .string(GoalProgress.of(o, streak: streak, context: context).caption),
                "review_date": .string(JournalCalendar.ymd.string(from: o.reviewDate)),
            ]
        }
        let r = roadmap
        let m = r.metric(for: g)
        let cps = r.checkpoints(for: g)
        let current = r.current(for: g)
        let baseline = cps.first?.fromValue ?? current?.value
        let final = r.finalTarget(for: g, baseline: baseline)
        let reached = current.flatMap { c in final.map { (c.value - $0) * m.direction >= 0 } } ?? false
        let status = r.status(of: g)
        let fmt = { (v: Double?) -> JSONValue in v.map { .string(GoalRoadmap.format($0, m)) } ?? .null }
        let limit = r.maxWeeklyChange(m)
        return [
            "goal": [
                "ref": .string(Journal.goalRef(g)), "main": true,
                "statement": .string(g.statement), "kind": .string(g.kindRaw),
                "metric": .string(m.key), "metric_label": .string(m.label),
                "current": fmt(current?.value), "current_value": current.map { .number($0.value) } ?? .null,
                "current_ref": current.map { .string($0.ref) } ?? .null,
                "end_value": fmt(final), "goal_reached": .bool(reached),
                "review_date": .string(JournalCalendar.ymd.string(from: g.reviewDate)),
            ],
            "roadmap": cps.isEmpty ? JSONValue.null : JSONValue.object([
                "start": .string(JournalCalendar.ymd.string(from: cps[0].roadmapStart)),
                "checkpoints": .array(cps.map { c -> JSONValue in
                    [
                        "ref": .string("cp:\(c.week)"), "week": .number(Double(c.week)),
                        "due": .string(JournalCalendar.ymd.string(from: c.dueDate)),
                        "target": .string(GoalRoadmap.format(c.target, m)), "target_value": .number(c.target),
                        "set_from": .string(GoalRoadmap.format(c.fromValue, m)),
                        "outcome": .string(r.outcome(c, goal: g).rawValue),
                        "why": .string(c.reasonText), "principle": .string(c.principle),
                    ]
                }),
            ]),
            "now": status.map { s -> JSONValue in
                ["next_checkpoint": .string("cp:\(s.next.week)"), "expected_today": fmt(s.expected), "status": .string(s.status.rawValue)]
            } ?? .null,
            "limits": [
                "experience": .string(r.experience().rawValue),
                "max_weekly_change": .string(m.key == "e1rm_kg" || m.key == "body_mass_kg"
                                             ? String(format: "%.1f%% of the current value", limit * 100)
                                             : GoalRoadmap.format(limit, m)),
            ],
            "other_goals": .array(others),
            "goal_slots_left": slots,
            "note": cps.isEmpty ? .string("No roadmap yet for the main goal. Propose weeks 4, 8 and 12 with propose_roadmap.") : .null,
        ]
    }

    // MARK: propose_roadmap

    static let proposeDescription = """
    Propose new goals (up to 5 active in all: each adds a goal, or replaces one by its ref when it was reached or \
    the user wants it changed) and/or roadmap checkpoints (weeks 4, 8, 12) for the main goal (the first goal; a \
    new goal replacing it, or the first new goal when there are none yet, becomes the main one and takes the \
    checkpoints). Each needs a reason with evidence refs from this turn. The app checks direction, order and a \
    believable weekly rate, then shows a card or applies it.
    """

    static var proposeSchema: JSONValue {
        let reason = CoachPlanTools.proposeSchema["properties"]?["changes"]?["items"]?["properties"]?["reason"] ?? .null
        let nullableString: JSONValue = ["type": ["string", "null"]]
        let newGoal: JSONValue = [
            "type": "object", "additionalProperties": false,
            "required": ["statement", "kind", "replaces", "exercise_key", "target_load_kg", "target_reps", "body_metric", "target_change",
                         "target_weeks", "review_weeks", "current_reached", "reason"],
            "properties": [
                "replaces": ["type": ["string", "null"], "description": "Ref of the goal this one replaces, or null to add it."],
                "statement": ["type": "string"],
                "kind": ["type": "string", "enum": ["lift", "body", "consistency"]],
                "exercise_key": nullableString,
                "target_load_kg": ["type": ["number", "null"]],
                "target_reps": ["type": ["integer", "null"]],
                "body_metric": ["type": ["string", "null"], "enum": ["body_mass", "body_fat", .null]],
                "target_change": ["type": ["number", "null"]],
                "target_weeks": ["type": ["integer", "null"]],
                "review_weeks": ["type": "integer"],
                "current_reached": ["type": "boolean", "description": "True when the goal it replaces was reached."],
                "reason": reason,
            ],
        ]
        let checkpoint: JSONValue = [
            "type": "object", "additionalProperties": false, "required": ["week", "target", "reason"],
            "properties": ["week": ["type": "integer", "enum": [4, 8, 12]], "target": ["type": "number"], "reason": reason],
        ]
        return ["type": "object", "additionalProperties": false, "required": ["summary", "new_goals", "checkpoints"],
                "properties": ["summary": ["type": "string"],
                               "new_goals": ["type": "array", "items": newGoal],
                               "checkpoints": ["type": "array", "items": checkpoint]]]
    }

    func propose(_ args: JSONValue) throws -> JSONValue {
        var valid: [ProposedChange] = []
        var rejected: [JSONValue] = []
        let r = roadmap
        let active = journal.activeGoals()
        let current = active.first

        // The goal the checkpoints are for: the main goal, or a new goal that replaces it (or the first
        // new goal when there are none yet).
        var goalForCheckpoints: Goal? = current
        var newGoalID: UUID?
        var count = active.count
        var replaced = Set<UUID>()
        for (i, ng) in (args["new_goals"]?.arrayValue ?? []).enumerated() {
            let item = JSONValue.string("new_goals[\(i)]")
            do {
                var target: Goal?
                if let ref = ng["replaces"]?.stringValue, !ref.isEmpty {
                    guard let g = journal.goal(ref: ref) else {
                        throw ToolInputError(message: "replaces \(ref) isn't one of the active goals; use a ref from get_goal_roadmap or null to add.")
                    }
                    guard replaced.insert(g.id).inserted else { throw ToolInputError(message: "\(ref) is already replaced in this call.") }
                    target = g
                } else if count >= Journal.maxGoals {
                    throw ToolInputError(message: "The user already has \(Journal.maxGoals) goals; replace one (replaces) instead of adding.")
                }
                let (change, temp) = try validateGoal(ng, replacing: target)
                valid.append(change)
                if target == nil { count += 1 }
                let becomesMain = (target != nil && target?.id == current?.id) || (current == nil && newGoalID == nil)
                if becomesMain {
                    goalForCheckpoints = temp
                    newGoalID = change.newGoal?.id
                }
            } catch let e as ToolInputError {
                rejected.append(["item": item, "why": .string(e.message)])
            }
        }

        let raw = (args["checkpoints"]?.arrayValue ?? []).sorted { ($0["week"]?.intValue ?? 0) < ($1["week"]?.intValue ?? 0) }
        if let g = goalForCheckpoints, !raw.isEmpty {
            let m = r.metric(for: g)
            let existing = newGoalID == nil ? r.checkpoints(for: g) : []
            let start = existing.first?.roadmapStart ?? cal.startOfDay(for: now())
            let now = self.now()
            let currentValue = r.current(for: g)?.value
            let final = r.finalTarget(for: g, baseline: existing.first?.fromValue ?? currentValue)
            var previous: Double?
            var weeksSeen = Set<Int>()
            // Weeks already proposed for this goal earlier in the turn and still pending.
            let pendingWeeks = Set(ProposalActions(context: context, now: self.now).proposals(turn: turnID)
                .flatMap(\.changes)
                .filter { $0.op == .setCheckpoint && $0.isPending && $0.sessionID == (newGoalID ?? g.id) }
                .compactMap(\.week))
            for item in raw {
                do {
                    guard let week = item["week"]?.intValue, let rawTarget = item["target"]?.doubleValue else {
                        throw ToolInputError(message: "Each checkpoint needs week and target.")
                    }
                    guard weeksSeen.insert(week).inserted else { throw ToolInputError(message: "Week \(week) appears twice.") }
                    guard !pendingWeeks.contains(week) else {
                        throw ToolInputError(message: "Week \(week) is already on a card from this turn; don't propose it again.")
                    }
                    guard let currentValue else {
                        throw ToolInputError(message: "There's no current value for \(m.label) yet (no data), so no roadmap can be checked.")
                    }
                    let reason = try plan.validateReason(item["reason"])
                    let target = r.snap(rawTarget, m)
                    let due = cal.date(byAdding: .day, value: 7 * week, to: start)!
                    guard cal.startOfDay(for: due) >= cal.startOfDay(for: now) else {
                        throw ToolInputError(message: "Week \(week) is already past; only later checkpoints can change.")
                    }
                    let weeksLeft = max(1, (due.timeIntervalSince(now) / (7 * 86_400)).rounded())
                    if let p = r.problem(week: week, target: target, previous: previous, current: currentValue, final: final,
                                         m: m, weeksLeft: weeksLeft) {
                        throw ToolInputError(message: p)
                    }
                    previous = target
                    let old = existing.first { $0.week == week }
                    let dir: Progression.Direction = old.map { abs($0.target - target) < 0.001 ? .same : (target - $0.target) * m.direction > 0 ? .up : .down }
                        ?? ((target - currentValue) * m.direction > 0.001 ? .up : .same)
                    if let old, abs(old.target - target) < 0.001 {
                        throw ToolInputError(message: "Week \(week) is already \(GoalRoadmap.format(target, m)); leave it.")
                    }
                    valid.append(ProposedChange(
                        op: .setCheckpoint, sessionID: newGoalID ?? g.id, sessionRef: "cp:\(week)",
                        exerciseName: "\(m.label), week \(week)",
                        week: week, metric: m.key, target: target, fromValue: currentValue, roadmapStart: start,
                        from: old.map { GoalRoadmap.format($0.target, m) } ?? "now \(GoalRoadmap.format(currentValue, m))",
                        to: GoalRoadmap.format(target, m), direction: dir, reason: reason))
                } catch let e as ToolInputError {
                    rejected.append(["item": .string("week \(item["week"]?.intValue ?? 0)"), "why": .string(e.message)])
                }
            }
        } else if goalForCheckpoints == nil, !raw.isEmpty {
            rejected.append(["item": "checkpoints", "why": "No main goal to set checkpoints for."])
        }

        guard !valid.isEmpty else {
            return ["status": "nothing_valid", "rejected": .array(rejected),
                    "note": "Nothing was saved. Call propose_roadmap again now with the rejected items fixed (use the limits given), unless the user must decide something first."]
        }
        let summary = args["summary"]?.stringValue ?? "Goal roadmap"
        let proposal = CoachProposal(createdAt: now(), turnID: turnID, summary: summary, changes: valid,
                                     autoApplied: applyMode == .automatically)
        context.insert(proposal)
        if applyMode == .automatically { ProposalActions(context: context, now: now).apply(proposal, ids: nil) }
        try? context.save()
        onProposal(proposal)
        return [
            "proposal_id": .string(String(proposal.id.uuidString.prefix(8)).lowercased()),
            "status": .string(applyMode == .automatically ? "applied" : "shown_to_user_waiting_for_apply"),
            "accepted": .array(proposal.changes.map { .string($0.title) }),
            "rejected": .array(rejected),
            "note": .string(!rejected.isEmpty ? "Some items were rejected. Resend only the ones you can fix, within the limits given; a past week can't change, so just tell the user." : applyMode == .automatically
                            ? "Applied. Say briefly what changed; they can Undo on the card."
                            : "Shown as a card. Say briefly what you propose; they tap Apply."),
        ]
    }

    /// Checks a proposed new goal and returns its change plus an unsaved Goal for checking checkpoints.
    func validateGoal(_ ng: JSONValue, replacing current: Goal?) throws -> (ProposedChange, Goal) {
        let reason = try plan.validateReason(ng["reason"])
        let statement = (ng["statement"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard statement.count >= 4 else { throw ToolInputError(message: "statement is required.") }
        let kind = ng["kind"]?.stringValue ?? "lift"
        let review = min(16, max(4, ng["review_weeks"]?.intValue ?? 12))
        var spec = NewGoalSpec(id: UUID(), statement: statement, kind: kind, reviewWeeks: review, replacesGoalID: current?.id)
        switch kind {
        case "lift":
            guard let key = ng["exercise_key"]?.stringValue, let ex = journal.exercise(key: key) else {
                throw ToolInputError(message: "A lift goal needs a known exercise_key.")
            }
            // Body weight moves take the added load, so 0 is fine for them (for example 10 strict pull-ups).
            let maxReps = ex.isBodyweight ? 50 : 20
            guard let load = ng["target_load_kg"]?.doubleValue, load > 0 || (ex.isBodyweight && load == 0),
                  let reps = ng["target_reps"]?.intValue, (1...maxReps).contains(reps) else {
                throw ToolInputError(message: ex.isBodyweight
                    ? "A body weight lift goal needs target_load_kg (the added load, 0 for none) and target_reps (1-50)."
                    : "A lift goal needs target_load_kg above 0 and target_reps (1-20).")
            }
            spec.exerciseKey = key
            spec.targetLoadKg = load
            spec.targetReps = reps
        case "body":
            guard let metric = ng["body_metric"]?.stringValue, ["body_mass", "body_fat"].contains(metric),
                  let change = ng["target_change"]?.doubleValue, change != 0 else {
                throw ToolInputError(message: "A body goal needs body_metric and a non-zero target_change.")
            }
            spec.bodyMetric = metric
            spec.targetChange = change
        case "consistency":
            spec.targetWeeks = ng["target_weeks"]?.intValue ?? 8
        default:
            throw ToolInputError(message: "kind must be lift, body or consistency.")
        }
        let reached = ng["current_reached"]?.boolValue ?? false
        if reached, let current {
            let r = roadmap
            let m = r.metric(for: current)
            let value = r.current(for: current)?.value
            let final = r.finalTarget(for: current, baseline: r.checkpoints(for: current).first?.fromValue ?? value)
            if let value, let final, (value - final) * m.direction < 0 {
                throw ToolInputError(message: "The current goal isn't reached yet (\(GoalRoadmap.format(value, m)) of \(GoalRoadmap.format(final, m))). Set current_reached false to replace it.")
            }
        }
        let temp = Goal(id: spec.id, statement: statement, exerciseKey: spec.exerciseKey, targetLoadKg: spec.targetLoadKg,
                        targetReps: spec.targetReps, startDate: cal.startOfDay(for: now()), reviewDate: now())
        temp.kindRaw = kind
        temp.bodyMetric = spec.bodyMetric
        temp.targetChange = spec.targetChange
        let change = ProposedChange(
            op: .setGoal, sessionID: spec.id, sessionRef: "goal:new", exerciseName: "Goal",
            newGoal: spec, reachedCurrent: reached,
            from: current?.statement ?? "new goal", to: statement, direction: .same, reason: reason)
        return (change, temp)
    }
}
