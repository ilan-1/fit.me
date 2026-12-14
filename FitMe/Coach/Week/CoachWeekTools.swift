import Foundation
import SwiftData

/// The weekly review and week planning tools (step 7): `get_week_review` (read) and `propose_week`
/// (write, offered only after the review ran in the same turn). The coach plans one week at a
/// time; the app checks every session like the onboarding week, checks every lift against the
/// progression engine (or a reason), and checks deload weeks really are lighter.
@MainActor
struct CoachWeekTools {
    let context: ModelContext
    var health: CoachHealthSource?
    var now: () -> Date = { AppClock.now }
    let ledger: TurnLedger
    let turnID: UUID
    var applyMode: CoachApplyMode = .current
    var onProposal: (CoachProposal) -> Void = { _ in }

    static let names = ["get_week_review", "propose_week"]

    private var journal: Journal { Journal(context: context, now: now) }
    private var cal: Calendar { JournalCalendar.calendar }
    private var today: Date { cal.startOfDay(for: now()) }
    private var read: CoachReadTools { CoachReadTools(context: context, health: health, now: now) }
    private var plan: CoachPlanTools { CoachPlanTools(context: context, health: health, now: now, ledger: ledger, turnID: turnID) }
    /// No recovery flags: today's short night says nothing about next week's targets.
    private var advisor: ProgressionAdvisor { ProgressionAdvisor(context: context, now: now(), recovery: nil) }

    /// Weeks of hard training in a row after which a deload is due, if there is also a sign of fatigue.
    static let deloadAfterWeeks = 6

    var tools: [AgentTool] {
        [
            AgentTool(spec: ToolSpec(
                name: "get_week_review",
                description: "The weekly review: the week's sessions (planned vs done, top sets, misses, effort), working sets per muscle, recovery, roadmap status, the training block (weeks since the last deload, whether one is due), and for the week to plan: dates, schedule, restrictions and the progression engine's target per lift. Call before reviewing a week or planning one.",
                parameters: ["type": "object", "additionalProperties": false, "required": [], "properties": [:]])) { _ in
                let out = await review().jsonText
                ledger.add(out)
                return out
            },
            AgentTool(spec: ToolSpec(name: "propose_week", description: Self.proposeDescription, parameters: Self.proposeSchema),
                      unlockedBy: "get_week_review") { call in
                try propose(call.args).jsonText
            },
        ]
    }

    // MARK: Which weeks

    /// The week to review and the week to plan. Early in a week with nothing done yet, or Monday to
    /// Friday for a new user, the review is last week and the plan is this week; otherwise this week and next.
    func weeks() -> (review: Date, plan: Date) {
        let thisWeek = JournalCalendar.weekStart(for: now())
        let weekday = cal.component(.weekday, from: now())   // 1 = Sunday, 2 = Monday
        let isoDay = weekday == 1 ? 7 : weekday - 1
        let doneThisWeek = journal.sessions(from: thisWeek, to: today).contains { $0.kind == .gym && $0.status.isFinished && !$0.isHidden }
        let plannedAhead = journal.sessions(from: today, to: cal.date(byAdding: .day, value: 7, to: thisWeek)!)
            .contains { $0.kind == .gym && $0.status == .planned && !$0.isHidden }
        if isoDay <= 2 && !doneThisWeek && !plannedAhead {
            return (cal.date(byAdding: .day, value: -7, to: thisWeek)!, thisWeek)
        }
        // A new user with no gym workout yet starts this week while at least two days are left (to Saturday).
        let everTrained = journal.allSessions().contains { $0.kind == .gym && $0.status.isFinished && !$0.isHidden }
        if !everTrained && !plannedAhead && isoDay <= 5 {
            return (cal.date(byAdding: .day, value: -7, to: thisWeek)!, thisWeek)
        }
        return (thisWeek, cal.date(byAdding: .day, value: 7, to: thisWeek)!)
    }

    // MARK: get_week_review

    func review() async -> JSONValue {
        let (reviewStart, planStart) = weeks()
        let reviewEnd = cal.date(byAdding: .day, value: 7, to: reviewStart)!
        let inWeek = journal.sessions(from: reviewStart, to: reviewEnd).filter { !$0.isHidden }
        let gym = inWeek.filter { $0.kind == .gym }
        let done = gym.filter { $0.status.isFinished }
        let missed = gym.filter { $0.status == .missed || ($0.status == .planned && $0.date < today) }

        // Sessions with their lifts.
        let sessionRows: [JSONValue] = gym.map { s in
            let lifts: [JSONValue] = s.strengthEntries.filter { !$0.isTimed }.compactMap { e in
                guard let key = (e.performedExercise ?? e.plannedExercise)?.key else { return nil }
                let w = e.workingSets
                let doneSets = w.filter { $0.status == .done }
                let top = doneSets.max { ($0.actualLoadKg ?? 0) < ($1.actualLoadKg ?? 0) }
                let target = w.map(\.targetReps).max() ?? 0
                let hit = !doneSets.isEmpty && doneSets.count == w.count && doneSets.allSatisfy { ($0.actualReps ?? 0) >= $0.targetReps }
                return [
                    "exercise_key": .string(key), "exercise": .string(e.exerciseName),
                    "target": .string(CoachPlanTools.target(e)),
                    "done": doneSets.isEmpty ? .null : .string(doneSets.map { "\(Load.number($0.actualLoadKg ?? 0))×\($0.actualReps ?? 0)" }.joined(separator: ", ")),
                    "all_hit": s.status.isFinished ? .bool(hit) : .null,
                    "e1rm": top.flatMap { Metrics.epley(loadKg: $0.actualLoadKg ?? 0, reps: $0.actualReps ?? 0) }.map { .number(($0 * 10).rounded() / 10) } ?? .null,
                    "_target_reps": .number(Double(target)),
                ]
            }
            return [
                "ref": .string(read.ref(s)), "date": .string(CoachReadTools.ymd.string(from: s.date)), "title": .string(s.title),
                "status": .string(s.status == .planned && s.date < today ? "missed" : s.statusRaw),
                "sets": .string("\(s.doneSetCount) of \(s.workingSetCount)"),
                "effort": s.effort.map { .number(Double($0)) } ?? .null,
                "lifts": .array(lifts.map(Self.dropPrivate)),
            ]
        }
        let activities: [JSONValue] = inWeek.filter { $0.kind == .activity && $0.status.isFinished }.map { s in
            ["ref": .string(read.ref(s)), "date": .string(CoachReadTools.ymd.string(from: s.date)),
             "name": .string(s.activityType ?? s.title), "min": .number(Double(s.durationMin ?? 0)),
             "effort": s.effort.map { .number(Double($0)) } ?? .null]
        }

        // Working sets per muscle (done sets of strength lifts).
        var byMuscle: [String: Int] = [:]
        for s in done {
            for e in s.strengthEntries where !e.isTimed {
                guard let ex = e.performedExercise ?? e.plannedExercise else { continue }
                byMuscle[ex.muscleGroup.rawValue, default: 0] += e.workingSets.filter { $0.status == .done }.count
            }
        }
        let efforts = done.compactMap(\.effort)
        let avgEffort = efforts.isEmpty ? nil : Double(efforts.reduce(0, +)) / Double(efforts.count)

        // Recovery over the week.
        let days = await health?.dailyRecovery(days: 7, now: min(now(), reviewEnd)) ?? []
        func avg(_ xs: [Double]) -> JSONValue { xs.isEmpty ? .null : .number((xs.reduce(0, +) / Double(xs.count) * 10).rounded() / 10) }

        // Roadmap.
        var roadmap: JSONValue = .null
        if let g = journal.activeGoal() {
            let r = GoalRoadmap(context: context, now: now(), health: health?.recovery)
            let m = r.metric(for: g)
            if let s = r.status(of: g), let current = r.current(for: g) {
                roadmap = ["goal": .string(g.statement), "status": .string(s.status.rawValue),
                           "current": .string(GoalRoadmap.format(current.value, m)), "expected_today": .string(GoalRoadmap.format(s.expected, m)),
                           "next_checkpoint": .string("week \(s.next.week): \(GoalRoadmap.format(s.next.target, m)) by \(CoachReadTools.ymd.string(from: s.next.dueDate))")]
            } else {
                roadmap = ["goal": .string(g.statement), "status": "no_roadmap"]
            }
        }

        // The block: hard weeks in a row since the last deload or break.
        let (hardWeeks, block) = blockInfo(endingAt: reviewStart)
        let lifts = liftTargets(planStart: planStart)
        let reduceCount = lifts.filter { ["reduce", "deload"].contains($0.code) }.count
        // A deload is for fatigue only (ilan, 2026-12-13): a long block or being behind the roadmap
        // is not enough on its own; it needs a sign of fatigue.
        let sleeps = days.compactMap(\.sleepHours)
        let rhrs = days.compactMap(\.restingHR)
        let avgSleep = sleeps.isEmpty ? nil : sleeps.reduce(0, +) / Double(sleeps.count)
        let avgRHR = rhrs.isEmpty ? nil : rhrs.reduce(0, +) / Double(rhrs.count)
        var fatigue: [String] = []
        if reduceCount >= 1 { fatigue.append("\(reduceCount == 1 ? "a lift is" : "\(reduceCount) lifts are") going backwards (engine says lighter)") }
        if let avgEffort, avgEffort >= 8 { fatigue.append("average effort \(String(format: "%.1f", avgEffort)) this week") }
        if let avgSleep, avgSleep < 6.5 { fatigue.append("sleep averaged \(String(format: "%.1f", avgSleep)) h") }
        if let avgRHR, let base = health?.recovery.restingHRBaseline, avgRHR >= base + 5 {
            fatigue.append("resting heart rate \(Int(avgRHR)) vs \(Int(base)) usual")
        }
        let strongFatigue = reduceCount >= 2 || (hardWeeks >= 4 && (avgEffort ?? 0) >= 8.5)
        var deloadWhy: [String] = []
        if strongFatigue || (hardWeeks >= Self.deloadAfterWeeks && !fatigue.isEmpty) {
            if hardWeeks >= Self.deloadAfterWeeks { deloadWhy.append("\(hardWeeks) hard weeks in a row since the last deload or break") }
            deloadWhy += fatigue
        }

        // The week to plan.
        let schedule = journal.schedule()
        let planEnd = cal.date(byAdding: .day, value: 7, to: planStart)!
        let firstDay = max(planStart, today)
        let dates = stride(from: 0, to: 7, by: 1).compactMap { cal.date(byAdding: .day, value: $0, to: planStart) }.filter { $0 >= firstDay }
        let alreadyPlanned = journal.sessions(from: planStart, to: planEnd).filter { !$0.isHidden && $0.kind == .gym }
        let dayNames = ["", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        let restrictions = ((try? context.fetch(FetchDescriptor<Restriction>())) ?? []).filter(\.isActive)

        return [
            "ref": .string("w:" + CoachReadTools.ymd.string(from: reviewStart)),
            "review_week": [
                "start": .string(CoachReadTools.ymd.string(from: reviewStart)),
                "phase": .string(journal.trainingWeek(startingOn: reviewStart)?.phase.rawValue ?? "accumulate"),
                "gym_planned": .number(Double(gym.count)), "gym_done": .number(Double(done.count)),
                "missed": .number(Double(missed.count)),
                "avg_effort": avgEffort.map { .number(($0 * 10).rounded() / 10) } ?? .null,
                "working_sets_by_muscle": .object(byMuscle.mapValues { .number(Double($0)) }),
                "sessions": .array(sessionRows),
                "other_activities": .array(activities),
            ],
            "recovery": [
                "ref": .string("r:" + CoachReadTools.ymd.string(from: today)),
                "avg_sleep_h": avg(days.compactMap(\.sleepHours)), "avg_rhr": avg(days.compactMap(\.restingHR)),
                "rhr_baseline": health?.recovery.restingHRBaseline.map { .number($0) } ?? .null,
            ],
            "roadmap": roadmap,
            "block": [
                "hard_weeks_in_a_row": .number(Double(hardWeeks)), "weeks": .array(block.map { .string($0) }),
                "fatigue_signs": .array(fatigue.map { .string($0) }),
                "deload_suggested": .bool(!deloadWhy.isEmpty),
                "why": deloadWhy.isEmpty ? .null : .string(deloadWhy.joined(separator: "; ")),
            ],
            "plan_week": [
                "start": .string(CoachReadTools.ymd.string(from: planStart)),
                "dates": .array(dates.map { d in
                    let iso = cal.component(.weekday, from: d) == 1 ? 7 : cal.component(.weekday, from: d) - 1
                    return .string("\(CoachReadTools.ymd.string(from: d)) \(dayNames[iso])")
                }),
                "gym_days": schedule.map { .number(Double($0.gymDaysPerWeek)) } ?? .null,
                "preferred_days": .array((schedule?.preferredDays ?? []).map { .string(dayNames.indices.contains($0) ? dayNames[$0] : "\($0)") }),
                "session_length_min": schedule.map { .number(Double($0.sessionLengthMin)) } ?? .null,
                "already_planned": .array(alreadyPlanned.map { .string("\(read.ref($0)) \($0.title) (\($0.statusRaw))") }),
                "restricted": .array(restrictions.map { .string($0.exerciseKey) }),
                "lifts": .array(lifts.map(\.json)),
            ],
            "note": "Plan with propose_week: one call, every session. Follow each lift's engine target unless the user's words, a deload or pain give a reason; then add that lift's reason.",
        ]
    }

    private static func dropPrivate(_ v: JSONValue) -> JSONValue {
        guard case .object(var o) = v else { return v }
        o.removeValue(forKey: "_target_reps")
        return .object(o)
    }

    /// Consecutive weeks before `start` (and including the reviewed week) with finished gym work,
    /// stopping at a deload week or an empty week.
    func blockInfo(endingAt start: Date) -> (Int, [String]) {
        var count = 0
        var labels: [String] = []
        var week = start
        for _ in 0..<16 {
            let end = cal.date(byAdding: .day, value: 7, to: week)!
            let doneGym = journal.sessions(from: week, to: end).filter { $0.kind == .gym && $0.status.isFinished && !$0.isHidden }
            let phase = journal.trainingWeek(startingOn: week)?.phase ?? .accumulate
            if doneGym.isEmpty || phase == .deload { break }
            count += 1
            labels.append("\(CoachReadTools.ymd.string(from: week)): \(doneGym.count) sessions")
            week = cal.date(byAdding: .day, value: -7, to: week)!
        }
        return (count, labels)
    }

    // MARK: Engine targets

    struct LiftTarget {
        var key: String
        var name: String
        var last: String?
        var lastLoad: Double?
        var lastSets: Int
        var lastRef: String?
        var suggestion: Progression.Suggestion
        var code: String { suggestion.code == .start ? "repeat" : suggestion.code.rawValue }

        var json: JSONValue {
            [
                "exercise_key": .string(key), "exercise": .string(name), "last": last.map { .string($0) } ?? .null,
                "engine": [
                    "target": .string(suggestion.target), "load_kg": .number(suggestion.loadKg), "reps": .number(Double(suggestion.reps)),
                    "sets": .number(Double(suggestion.sets)), "direction": .string(suggestion.direction.rawValue),
                    "code": .string(code), "why": .string(suggestion.text), "principle": .string(suggestion.principle),
                    "evidence": .array(suggestion.evidence.map { .string($0) }),
                ],
            ]
        }
    }

    /// Every strength lift done in the last 5 weeks, with the engine's next target.
    func liftTargets(planStart: Date) -> [LiftTarget] {
        let since = cal.date(byAdding: .day, value: -35, to: today)!
        var keys: [String] = []
        for s in journal.sessions(from: since, to: cal.date(byAdding: .day, value: 1, to: today)!)
            where s.kind == .gym && s.status.isFinished && !s.isHidden {
            for e in s.strengthEntries where !e.isTimed {
                if let k = e.performedExercise?.key, !keys.contains(k) { keys.append(k) }
            }
        }
        return keys.compactMap { key in
            guard let ex = journal.exercise(key: key) else { return nil }
            let history = advisor.exposures(of: key)
            guard let last = history.first else { return nil }
            let sug = Progression.next(history: history, context: advisor.inputs(for: ex, planned: nil, lastDone: last.date))
            return LiftTarget(key: key, name: ex.name, last: "\(Progression.describe(last)) on \(CoachReadTools.ymd.string(from: last.date))",
                              lastLoad: last.load, lastSets: last.sets.count, lastRef: last.ref, suggestion: sug)
        }
    }

    /// A few warm-up drills, stretches and cardio pieces the user's equipment allows.
    func stretchOptions() -> JSONValue {
        let equipment = Set(((try? context.fetch(FetchDescriptor<EquipmentProfile>())) ?? []).flatMap(\.equipment) + ["bodyweight"])
        let all = ExerciseCatalog.ensure(in: context).values.filter { Set($0.equipment).isSubset(of: equipment) }
        func pick(_ kind: ExerciseKind, _ n: Int) -> JSONValue {
            .array(all.filter { $0.kind == kind }.map(\.key).sorted().prefix(n).map { .string($0) })
        }
        return ["mobility": pick(.mobility, 8), "stretch": pick(.stretch, 8), "cardio": pick(.cardio, 4)]
    }

    /// The app's own warm-up (two mobility drills) and cool-down (two stretches), used when the
    /// coach leaves them out, so a week's plan costs fewer output tokens.
    func standardWarmUpAndCoolDown(available: Set<String>, restricted: Set<String>) -> (pre: [PlanProposal.ActivityPart], post: [PlanProposal.ActivityPart]) {
        let all = ExerciseCatalog.ensure(in: context).values
            .filter { Set($0.equipment).isSubset(of: available) && !restricted.contains($0.key) }
        func two(_ kind: ExerciseKind, preferring: [String]) -> [Exercise] {
            let pool = all.filter { $0.kind == kind }.sorted { $0.key < $1.key }
            let preferred = preferring.compactMap { k in pool.first { $0.key == k } }
            return Array((preferred + pool.filter { p in !preferred.contains { $0.key == p.key } }).prefix(2))
        }
        let pre = two(.mobility, preferring: ["worlds_greatest_stretch", "arm_circle", "cat_cow", "hip_circle"]).map {
            PlanProposal.ActivityPart(key: $0.key, rounds: 1, reps: $0.isPerSide ? 5 : 10, seconds: nil, restSeconds: 0, note: "Easy, full range")
        }
        let post = two(.stretch, preferring: ["kneeling_hip_flexor_stretch", "doorway_chest_stretch", "seated_hamstring_stretch", "childs_pose"]).map {
            PlanProposal.ActivityPart(key: $0.key, rounds: 1, reps: nil, seconds: 30, restSeconds: 0, note: "Hold gently")
        }
        return (pre, post)
    }

    // MARK: propose_week

    static let proposeDescription = """
    Plan the week from get_week_review (plan_week): every gym session in one call, with exercises (warm-up and \
    working sets) and any cardio. Leave pre_workout and post_workout empty for the app's standard warm-up and \
    cool-down (or give 2-6 mobility or stretch keys). \
    block_phase: accumulate (normal), deload (about half the sets, same or a little less load) or test. Each \
    session has a reason; give an exercise a reason only when it departs from the engine target (else null). \
    The app checks it and shows a card, or applies it (apply mode).
    """

    static var proposeSchema: JSONValue {
        let reason = CoachPlanTools.proposeSchema["properties"]?["changes"]?["items"]?["properties"]?["reason"] ?? .null
        let nullableReason: JSONValue = {
            guard case .object(var o) = reason else { return reason }
            o["type"] = ["object", "null"]
            return .object(o)
        }()
        let set: JSONValue = ["type": "object", "additionalProperties": false, "required": ["load_kg", "reps"],
                              "properties": ["load_kg": ["type": "number"], "reps": ["type": "integer"]]]
        let activity: JSONValue = [
            "type": "object", "additionalProperties": false, "required": ["key", "rounds", "reps", "seconds", "rest_seconds", "note"],
            "properties": ["key": ["type": "string"], "rounds": ["type": "integer"], "reps": ["type": ["integer", "null"]],
                           "seconds": ["type": ["integer", "null"]], "rest_seconds": ["type": "integer"], "note": ["type": "string"]],
        ]
        let exercise: JSONValue = [
            "type": "object", "additionalProperties": false, "required": ["key", "rest_seconds", "warm_up", "working", "reason"],
            "properties": ["key": ["type": "string"], "rest_seconds": ["type": "integer"],
                           "warm_up": ["type": "array", "items": set], "working": ["type": "array", "items": set],
                           "reason": nullableReason],
        ]
        let session: JSONValue = [
            "type": "object", "additionalProperties": false,
            "required": ["date", "title", "summary", "reason", "pre_workout", "exercises", "cardio", "post_workout"],
            "properties": ["date": ["type": "string", "description": "yyyy-MM-dd, one of plan_week.dates"],
                           "title": ["type": "string"], "summary": ["type": "string"], "reason": reason,
                           "pre_workout": ["type": "array", "items": activity], "exercises": ["type": "array", "items": exercise],
                           "cardio": ["type": "array", "items": activity], "post_workout": ["type": "array", "items": activity]],
        ]
        return ["type": "object", "additionalProperties": false,
                "required": ["summary", "week_start", "block_phase", "focus", "sessions"],
                "properties": ["summary": ["type": "string"], "week_start": ["type": "string"],
                               "block_phase": ["type": "string", "enum": ["accumulate", "deload", "test"]],
                               "focus": ["type": "string", "description": "One line: how this week moves toward the goal."],
                               "sessions": ["type": "array", "items": session]]]
    }

    func propose(_ args: JSONValue) throws -> JSONValue {
        let (_, planStart) = weeks()
        let ymd = CoachReadTools.ymd
        guard let raw = args["week_start"]?.stringValue, let start = ymd.date(from: String(raw.prefix(10))),
              cal.isDate(JournalCalendar.weekStart(for: start), inSameDayAs: planStart) else {
            throw ToolInputError(message: "week_start must be plan_week.start from get_week_review (\(ymd.string(from: planStart))).")
        }
        guard let phase = WeekPhase(rawValue: args["block_phase"]?.stringValue ?? "") else {
            throw ToolInputError(message: "block_phase must be accumulate, deload or test.")
        }
        let focus = (args["focus"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = args["sessions"]?.arrayValue ?? []
        guard !parts.isEmpty else { throw ToolInputError(message: "sessions is empty.") }

        let schedule = journal.schedule()
        let gymDays = schedule?.gymDaysPerWeek ?? 3
        if parts.count > gymDays + 1 {
            throw ToolInputError(message: "\(parts.count) sessions is more than the schedule (\(gymDays) gym days). Plan at most \(gymDays + 1), and more than \(gymDays) only if the user asked.")
        }
        let catalogModels = ExerciseCatalog.ensure(in: context)
        let catalog = catalogModels.mapValues(CatalogItem.init)
        let equipment = (try? context.fetch(FetchDescriptor<EquipmentProfile>()))?.first
        let available = Set((equipment?.equipment ?? []) + ["bodyweight"])
        let steps = (equipment?.loadSteps ?? []).map { PlanProposal.StepPart(equipment: $0.equipment, stepKg: $0.stepKg) }
        let restricted = Set(((try? context.fetch(FetchDescriptor<Restriction>())) ?? []).filter(\.isActive).map(\.exerciseKey))
        let firstDay = max(planStart, today)
        let allowed = stride(from: 0, to: 7, by: 1).compactMap { cal.date(byAdding: .day, value: $0, to: planStart) }
            .filter { $0 >= firstDay }.map { ymd.string(from: $0) }
        let validator = PlanValidator(catalog: catalog, allowedDates: allowed)
        let targets = Dictionary(liftTargets(planStart: planStart).map { ($0.key, $0) }) { a, _ in a }
        let pendingDates = Set(ProposalActions(context: context, now: now).proposals(turn: turnID).flatMap(\.changes)
            .filter { $0.op == .planSession && $0.isPending }.compactMap { $0.weekSession?.session.date })

        let defaults = standardWarmUpAndCoolDown(available: available, restricted: restricted)
        var valid: [ProposedChange] = []
        var rejected: [JSONValue] = []
        var seen = Set<String>()
        for item in parts {
            let date = String((item["date"]?.stringValue ?? "").prefix(10))
            do {
                guard allowed.contains(date) else {
                    throw ToolInputError(message: "date must be one of \(allowed.joined(separator: ", ")).")
                }
                guard seen.insert(date).inserted else { throw ToolInputError(message: "two sessions on \(date).") }
                guard !pendingDates.contains(date) else { throw ToolInputError(message: "\(date) is already on a card from this turn.") }
                let day = ymd.date(from: date)!
                let existing = journal.sessions(from: day, to: cal.date(byAdding: .day, value: 1, to: day)!)
                    .filter { $0.kind == .gym && !$0.isHidden }
                if existing.contains(where: { $0.status != .planned }) {
                    throw ToolInputError(message: "\(date) already has a started or finished workout.")
                }
                let sessionReason = try plan.validateReason(item["reason"])
                var part = try Self.sessionPart(item, date: date)
                // At most 3 warm-up sets: keep the heaviest three rather than reject the session.
                for i in part.exercises.indices where part.exercises[i].warmUp.count > 3 {
                    part.exercises[i].warmUp = Array(part.exercises[i].warmUp.sorted { $0.loadKg < $1.loadKg }.suffix(3))
                }
                if part.preWorkout.isEmpty { part.preWorkout = defaults.pre }
                if part.postWorkout.isEmpty { part.postWorkout = defaults.post }
                var errors = validator.validateSession(&part, sessionLengthMin: schedule?.sessionLengthMin ?? 60, available: available,
                                                       restricted: restricted, steps: steps)
                // Every lift against the engine (or a reason), and deload weeks lighter.
                var reasons: [String: CoachReason] = [:]
                var lastLoads: [String: Double] = [:]
                for (i, ex) in part.exercises.enumerated() {
                    guard let t = targets[ex.key], let top = ex.working.max(by: { $0.loadKg < $1.loadKg }) else { continue }
                    if let l = t.lastLoad { lastLoads[ex.key] = l }
                    let given = (item["exercises"]?.arrayValue ?? []).indices.contains(i) ? item["exercises"]?.arrayValue?[i]["reason"] : nil
                    let ownReason: CoachReason? = given.flatMap { g in
                        if case .object = g { return try? plan.validateReason(g) }
                        return nil
                    }
                    if case .object = given ?? .null, ownReason == nil {
                        errors.append("\(t.name): its reason is invalid (code, one sentence, evidence refs from this turn, principle).")
                        continue
                    }
                    let step = equipment?.step(for: catalogModels[ex.key]?.equipment ?? []) ?? 2.5
                    switch phase {
                    case .deload:
                        let lastSets = t.lastSets
                        let maxSets = max(1, Int((Double(lastSets) * 0.6).rounded(.up)))
                        if ex.working.count > maxSets {
                            errors.append("\(t.name): a deload week has about half the sets: at most \(maxSets) (last time \(lastSets)).")
                        } else if let l = t.lastLoad, top.loadKg > l + 0.01 {
                            errors.append("\(t.name): a deload week keeps the load at or below last time (\(Load.kg(l))).")
                        } else {
                            reasons[ex.key] = ownReason ?? CoachReason(
                                code: "deload", text: "Deload week: \(ex.working.count) sets instead of \(lastSets), at or below last time's load, to shed fatigue.",
                                evidence: t.lastRef.map { [$0] } ?? [], principle: "deload-and-fatigue/deload-week")
                        }
                    case .accumulate, .test:
                        let s = t.suggestion
                        let reps = top.reps
                        let follows = abs(top.loadKg - s.loadKg) < 0.01 && reps == s.reps
                        if let l = t.lastLoad, l > 0, top.loadKg > l * (1 + Progression.maxJumpFraction) + step {
                            errors.append("\(t.name): \(Load.kg(top.loadKg)) is too big a jump from last time (\(Load.kg(l))).")
                        } else if follows {
                            reasons[ex.key] = ownReason ?? CoachReason(code: t.code, text: s.text, evidence: s.evidence, principle: s.principle)
                        } else if let ownReason {
                            reasons[ex.key] = ownReason
                        } else if phase == .test && reps <= 3 {
                            reasons[ex.key] = CoachReason(code: "goal", text: "Test week: a heavy single or triple to check progress.",
                                                          evidence: t.lastRef.map { [$0] } ?? [], principle: "testing/top-set")
                        } else {
                            errors.append("\(t.name): the engine target is \(s.target) (\(s.text)). Use it, or give this exercise a reason.")
                        }
                    }
                }
                if !errors.isEmpty { throw ToolInputError(message: errors.joined(separator: " ")) }
                let spec = WeekSessionSpec(weekStart: planStart, phase: phase.rawValue, focus: focus, session: part,
                                           exerciseReasons: reasons, lastLoads: lastLoads)
                let names = catalogModels.mapValues(\.name)
                let fmt = Date.FormatStyle().weekday(.abbreviated).day().month(.abbreviated)
                valid.append(ProposedChange(
                    op: .planSession, sessionID: UUID(), sessionRef: "s:" + date,
                    exerciseName: "\(day.formatted(fmt)) \(part.title)",
                    weekSession: spec,
                    from: existing.first.map { "planned \($0.title)" } ?? "nothing planned",
                    to: spec.lines(names: names).joined(separator: ", "),
                    direction: .same, reason: sessionReason))
            } catch let e as ToolInputError {
                rejected.append(["item": .string("session \(date)"), "why": .string(e.message)])
            }
        }

        guard !valid.isEmpty else {
            return ["status": "nothing_valid", "rejected": .array(rejected),
                    "note": "Nothing was saved. Call propose_week again now with the rejected sessions fixed."]
        }
        // A retry in the same turn joins the week's card instead of making a second one.
        let earlier = ProposalActions(context: context, now: now).proposals(turn: turnID)
            .last { p in p.changes.contains { $0.op == .planSession } && p.status != .dismissed }
        let proposal: CoachProposal
        if let earlier, applyMode == .askFirst, earlier.changes.contains(where: \.isPending) {
            earlier.changes = (earlier.changes + valid).sorted { ($0.weekSession?.session.date ?? "") < ($1.weekSession?.session.date ?? "") }
            proposal = earlier
        } else {
            proposal = CoachProposal(createdAt: now(), turnID: turnID, summary: args["summary"]?.stringValue ?? "Next week",
                                     changes: valid, autoApplied: applyMode == .automatically)
            context.insert(proposal)
        }
        if applyMode == .automatically { ProposalActions(context: context, now: now).apply(proposal, ids: nil) }
        try? context.save()
        onProposal(proposal)
        return [
            "proposal_id": .string(String(proposal.id.uuidString.prefix(8)).lowercased()),
            "status": .string(applyMode == .automatically ? "applied" : "shown_to_user_waiting_for_apply"),
            "accepted": .array(valid.map { .string($0.title) }),
            "card_sessions": .number(Double(proposal.changes.filter { $0.op == .planSession }.count)),
            "rejected": .array(rejected),
            "note": .string(!rejected.isEmpty ? "Some sessions were rejected. Call propose_week again with only those, fixed."
                            : applyMode == .automatically ? "Applied. Say briefly what the week looks like; they can Undo on the card."
                            : "Shown as a card. Say briefly what the week looks like; they tap Apply."),
        ]
    }

    /// Reads one session of propose_week's arguments into the plan's session shape.
    static func sessionPart(_ item: JSONValue, date: String) throws -> PlanProposal.SessionPart {
        func sets(_ v: JSONValue?) -> [PlanProposal.SetPart] {
            (v?.arrayValue ?? []).compactMap { s in
                guard let load = s["load_kg"]?.doubleValue, let reps = s["reps"]?.intValue else { return nil }
                return PlanProposal.SetPart(loadKg: load, reps: reps)
            }
        }
        func activities(_ v: JSONValue?) -> [PlanProposal.ActivityPart] {
            (v?.arrayValue ?? []).compactMap { a in
                guard let key = a["key"]?.stringValue else { return nil }
                return PlanProposal.ActivityPart(key: key, rounds: a["rounds"]?.intValue ?? 1, reps: a["reps"]?.intValue,
                                                 seconds: a["seconds"]?.intValue, restSeconds: a["rest_seconds"]?.intValue ?? 0,
                                                 note: a["note"]?.stringValue ?? "")
            }
        }
        let title = (item["title"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let exercises = (item["exercises"]?.arrayValue ?? []).compactMap { e -> PlanProposal.ExercisePart? in
            guard let key = e["key"]?.stringValue else { return nil }
            return PlanProposal.ExercisePart(key: key, restSeconds: e["rest_seconds"]?.intValue ?? 120,
                                             warmUp: sets(e["warm_up"]), working: sets(e["working"]))
        }
        return PlanProposal.SessionPart(date: date, title: title.isEmpty ? "Workout" : title,
                                        summary: item["summary"]?.stringValue ?? "", durationMin: 60,
                                        preWorkout: activities(item["pre_workout"]), exercises: exercises,
                                        cardio: activities(item["cardio"]), postWorkout: activities(item["post_workout"]))
    }
}
