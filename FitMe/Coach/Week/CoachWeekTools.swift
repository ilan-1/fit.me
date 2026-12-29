import Foundation
import SwiftData

/// Planning workouts: `get_week_review` (read: the week, the routines, every lift's next weight) and
/// `plan_workouts` (write, offered only after the review ran in the same turn). One call plans a week or
/// a single workout on any day; the app checks each workout, checks every lift against the progression
/// engine (or a reason), and checks deload weeks really are lighter.
@MainActor
struct CoachWeekTools {
    let context: ModelContext
    var health: CoachHealthSource?
    var now: () -> Date = { AppClock.now }
    let ledger: TurnLedger
    let turnID: UUID
    var applyMode: CoachApplyMode = .current
    var onProposal: (CoachProposal) -> Void = { _ in }

    static let names = ["get_week_review", "plan_workouts"]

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
                description: "The weekly review: the week's sessions (planned vs done, top sets, misses, effort), working sets per muscle, recovery, roadmap status, the training block (weeks since the last deload, whether one is due), and for the week to plan: dates, schedule, restrictions and the progression engine's target per lift. Also the saved routines with their refs. Call before reviewing a week, planning any workout (a week or just one) or changing routines. rest_of_week: true to re-plan the days left of this week (a missed workout, a changed week), else false.",
                parameters: ["type": "object", "additionalProperties": false, "required": ["rest_of_week"],
                             "properties": ["rest_of_week": ["type": "boolean"]]])) { call in
                let out = await review(restOfWeek: call.args["rest_of_week"]?.boolValue ?? false).jsonText
                ledger.add(out)
                return out
            },
            AgentTool(spec: ToolSpec(name: "plan_workouts", description: Self.proposeDescription, parameters: Self.proposeSchema),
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

    /// `restOfWeek`: this week is reviewed so far and its days left are the ones to plan.
    func review(restOfWeek: Bool = false) async -> JSONValue {
        let thisWeek = JournalCalendar.weekStart(for: now())
        let (reviewStart, planStart) = restOfWeek ? (thisWeek, thisWeek) : weeks()
        let reviewEnd = cal.date(byAdding: .day, value: 7, to: reviewStart)!
        let inWeek = journal.sessions(from: reviewStart, to: reviewEnd).filter { !$0.isHidden }
        let gym = inWeek.filter { $0.kind == .gym }
        let done = gym.filter { $0.status.isFinished }
        let missed = gym.filter { $0.isMissed(on: today) }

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
                "ref": .string(read.ref(s)), "date": .string(JournalCalendar.ymd.string(from: s.date)), "title": .string(s.title),
                "status": .string(s.isMissed(on: today) ? "missed" : s.statusRaw),
                "sets": .string("\(s.doneSetCount) of \(s.workingSetCount)"),
                "effort": s.effort.map { .number(Double($0)) } ?? .null,
                "cardio_min": .number(Double(s.cardioMinutes)),
                "muscles": .array(Self.names(s.liftedMuscles)),
                "lifts": .array(lifts.map(Self.dropPrivate)),
            ]
        }
        let activities: [JSONValue] = inWeek.filter { $0.kind == .activity && $0.status.isFinished }.map { s in
            ["ref": .string(read.ref(s)), "date": .string(JournalCalendar.ymd.string(from: s.date)),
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
                           "next_checkpoint": .string("week \(s.next.week): \(GoalRoadmap.format(s.next.target, m)) by \(JournalCalendar.ymd.string(from: s.next.dueDate))")]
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

        var planWeek: [String: JSONValue] = [
            "start": .string(JournalCalendar.ymd.string(from: planStart)),
            "dates": .array(dates.map { d in
                let iso = cal.component(.weekday, from: d) == 1 ? 7 : cal.component(.weekday, from: d) - 1
                return .string("\(JournalCalendar.ymd.string(from: d)) \(dayNames[iso])")
            }),
            "gym_days": schedule.map { .number(Double($0.gymDaysPerWeek)) } ?? .null,
            "preferred_days": .array((schedule?.preferredDays ?? []).map { .string(dayNames.indices.contains($0) ? dayNames[$0] : "\($0)") }),
            "session_length_min": schedule.map { .number(Double($0.sessionLengthMin)) } ?? .null,
            "other_sports": .array((schedule?.otherSports ?? []).map { .string("\($0.name): \(Schedule.names($0.usualDays))") }),
            "already_planned": .array(alreadyPlanned.map { .string("\(read.ref($0)) \($0.title) (\(standing($0)))") }),
            "restricted": .array(restrictions.map { .string($0.exerciseKey) }),
            "routines": .array(routineRows()),
            "lifts": .array(lifts.map(\.json)),
        ]
        if restOfWeek {
            // Days that are already spoken for: trained, or a workout the user put there.
            let taken = Set(alreadyPlanned.filter { $0.status != .planned || ($0.date >= today && journal.isUsersOwn($0)) }
                .map { cal.startOfDay(for: $0.date) })
            let free = dates.filter { !taken.contains($0) }.count
            planWeek["gym_days_left"] = .number(Double(min(free, max(0, (schedule?.gymDaysPerWeek ?? 3) - taken.count))))
            let week = journal.trainingWeek(startingOn: planStart)
            planWeek["block_phase"] = .string(week?.phase.rawValue ?? "accumulate")
            planWeek["focus"] = .string(week?.focus ?? "")
        }

        return [
            "ref": .string("w:" + JournalCalendar.ymd.string(from: reviewStart)),
            "review_week": [
                "start": .string(JournalCalendar.ymd.string(from: reviewStart)),
                "phase": .string(journal.trainingWeek(startingOn: reviewStart)?.phase.rawValue ?? "accumulate"),
                "gym_planned": .number(Double(gym.count)), "gym_done": .number(Double(done.count)),
                "missed": .number(Double(missed.count)),
                "avg_effort": avgEffort.map { .number(($0 * 10).rounded() / 10) } ?? .null,
                "working_sets_by_muscle": .object(byMuscle.mapValues { .number(Double($0)) }),
                "sessions": .array(sessionRows),
                "other_activities": .array(activities),
            ],
            "recovery": [
                "ref": days.isEmpty ? .null : .string("r:" + JournalCalendar.ymd.string(from: today)),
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
            "plan_week": .object(planWeek),
            "note": "Plan with plan_workouts: one call, every workout, from the routines when there are any. You suggest each lift's weight: judge last, before and engine together, and raise what is ready. A weight other than the engine's needs that lift's reason.",
        ]
    }

    private static func names(_ muscles: Set<MuscleGroup>) -> [JSONValue] { muscles.map(\.rawValue).sorted().map { .string($0) } }

    /// Where a workout of the week stands, for already_planned.
    private func standing(_ s: Session) -> String {
        if s.isMissed(on: today) { return "missed" }
        return s.status == .planned && journal.isUsersOwn(s) ? "planned by the user" : s.statusRaw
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
            labels.append("\(JournalCalendar.ymd.string(from: week)): \(doneGym.count) sessions")
            week = cal.date(byAdding: .day, value: -7, to: week)!
        }
        return (count, labels)
    }

    // MARK: Engine targets

    struct LiftTarget {
        var key: String
        var name: String
        var last: String?
        /// The two times before the last one, newest first.
        var before: [String] = []
        var lastLoad: Double?
        var lastSets: Int
        var lastRef: String?
        var suggestion: Progression.Suggestion
        var code: String { suggestion.code == .start ? "repeat" : suggestion.code.rawValue }

        var json: JSONValue {
            [
                "exercise_key": .string(key), "exercise": .string(name), "last": last.map { .string($0) } ?? .null,
                "before": .array(before.map { .string($0) }),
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
            func line(_ e: Progression.Exposure) -> String { "\(Progression.describe(e)) on \(JournalCalendar.ymd.string(from: e.date))" }
            return LiftTarget(key: key, name: ex.name, last: line(last), before: history.dropFirst().prefix(2).map(line),
                              lastLoad: last.load, lastSets: last.sets.count, lastRef: last.ref, suggestion: sug)
        }
    }

    // MARK: Routines and default warm-ups

    static func ref(_ r: Routine) -> String { "rt:" + String(r.id.uuidString.prefix(8)).lowercased() }

    /// The saved routines as the coach plans from them, in the shape plan_workouts takes.
    private func routineRows() -> [JSONValue] {
        journal.routines().map { r in
            ["ref": .string(Self.ref(r)), "name": .string(r.name), "minutes": .number(Double(r.plannedMinutes)),
             "exercises": .array(journal.items(of: r).map(Self.row))]
        }
    }

    /// One exercise as the coach's tools show it; equal sets in a row are one line with a count.
    static func row(_ item: WorkoutItem) -> JSONValue {
        var sets: [(set: WorkoutItem.Set, count: Int)] = []
        for s in item.sets {
            if let last = sets.last?.set, last.text == s.text, last.isWarmUp == s.isWarmUp { sets[sets.count - 1].count += 1 }
            else { sets.append((s, 1)) }
        }
        return [
            "key": .string(item.exerciseKey), "part": .string(PlanValidator.partName(item.block ?? .main)),
            "rest_seconds": item.restSeconds.map { .number(Double($0)) } ?? .null,
            "sets": .array(sets.map { s, count in
                var o: [String: JSONValue] = ["count": .number(Double(count))]
                if s.seconds > 0 { o["seconds"] = .number(Double(s.seconds)) } else {
                    o["load_kg"] = .number(s.loadKg)
                    o["reps"] = .number(Double(s.reps))
                }
                if s.isWarmUp { o["warm_up"] = true }
                return .object(o)
            }),
        ]
    }

    /// The routine a planned session is made from, by ref or name; nil when it isn't made from one.
    func routine(_ value: JSONValue?) throws -> Routine? {
        guard let raw = value?.stringValue?.trimmingCharacters(in: .whitespaces).lowercased(), !raw.isEmpty else { return nil }
        let all = journal.routines()
        if let r = all.first(where: { Self.ref($0) == raw }) ?? all.first(where: { $0.name.lowercased() == raw }) { return r }
        throw ToolInputError(message: "No routine \(raw). Use a ref from plan_week.routines, or null.")
    }

    /// The app's own warm-up drills and cool-down stretches for a session without a routine, used
    /// when the coach leaves them out: three of each, for the muscles its lifts train.
    func warmUpAndCoolDown(for lifts: [String], available: Set<String>, restricted: Set<String>)
        -> (pre: [WorkoutItem], post: [WorkoutItem]) {
        let catalog = ExerciseCatalog.ensure(in: context)
        let usable = catalog.values.filter { Set($0.equipment).isSubset(of: available) && !restricted.contains($0.key) }
            .sorted { $0.key < $1.key }
        var muscles: [MuscleGroup] = []
        for m in lifts.compactMap({ catalog[$0]?.muscleGroup }) where !muscles.contains(m) { muscles.append(m) }
        let legs: Set<MuscleGroup> = [.quads, .hamstrings, .glutes, .calves]
        // Then the rest of the same half of the body, then full-body moves.
        let main = muscles.filter { $0 != .core && $0 != .fullBody }
        let near = MuscleGroup.allCases.filter { m in
            m != .fullBody && !muscles.contains(m) && main.contains { legs.contains($0) == legs.contains(m) }
        }
        func three(_ kind: ExerciseKind) -> [Exercise] {
            var picked: [Exercise] = []
            for m in muscles + near + [.fullBody] {
                if picked.count == 3 { break }
                if let e = usable.first(where: { $0.kind == kind && $0.muscleGroup == m }) { picked.append(e) }
            }
            // Few muscles covered (a shoulders-only day): more for the same ones.
            for e in usable where picked.count < 3 && e.kind == kind && !picked.contains(where: { $0.key == e.key }) { picked.append(e) }
            return picked
        }
        return (three(.mobility).map {
            WorkoutItem(exerciseKey: $0.key, sets: [.init(loadKg: 0, reps: $0.isPerSide ? 5 : 10)], restSeconds: 0, block: .preWorkout, note: "Easy, full range")
        }, three(.stretch).map {
            WorkoutItem(exerciseKey: $0.key, sets: [.init(loadKg: 0, reps: 0, seconds: 30)], restSeconds: 0, block: .postWorkout, note: "Hold gently")
        })
    }

    // MARK: plan_workouts

    static let proposeDescription = """
    Plan gym workouts on any day from today: a whole week, or one workout for a day ("only shoulders today"). One \
    call with every workout. A day can have more than one. replaces: refs of the planned workouts it takes the place of \
    (the one the user wants to change, or what is already planned that day when planning a week); [] adds it beside them. \
    routine: the ref of the routine it is made from, or null. exercises: each has its part (warm_up, main, cardio, \
    stretches) and its sets; count is how many equal sets. A set is load_kg and reps, or seconds when it is timed \
    (cardio, stretches, a plank). Start every loaded lift with 1 to 2 lighter sets marked warm_up, then its working \
    sets. Always give the main lifts. A part you leave out comes from the routine; without one the app adds a warm-up \
    and stretches for the muscles trained, and cardio is only what you give; cardio alone gets nothing around it. no_cardio true drops the routine's cardio. \
    minutes: the length, or null for the usual one. block_phase and focus are for a whole week: accumulate (normal), \
    deload (about half the sets, same or a little less load) or test; null for a workout on its own. Each workout has \
    a reason; you choose each load, and an exercise needs a reason when it differs from the engine (else null). \
    The app checks it and shows a card, or applies it (apply mode). It is not saved as a routine.
    """

    /// One exercise with its sets. `reason` is asked for only when planning.
    static func exerciseSchema(reason: JSONValue?) -> JSONValue {
        let set: JSONValue = [
            "type": "object", "additionalProperties": false, "required": ["count", "load_kg", "reps", "seconds", "warm_up"],
            "properties": ["count": ["type": "integer"], "load_kg": ["type": ["number", "null"]], "reps": ["type": ["integer", "null"]],
                           "seconds": ["type": ["integer", "null"]], "warm_up": ["type": "boolean"]],
        ]
        var required: [JSONValue] = ["key", "part", "rest_seconds", "note", "sets"]
        var properties: [String: JSONValue] = [
            "key": ["type": "string"], "part": ["type": "string", "enum": .array(CoachPlanTools.partNames)],
            "rest_seconds": ["type": "integer"], "note": ["type": ["string", "null"]], "sets": ["type": "array", "items": set],
        ]
        if let reason {
            required.append("reason")
            properties["reason"] = reason
        }
        return ["type": "object", "additionalProperties": false, "required": .array(required), "properties": .object(properties)]
    }

    static var proposeSchema: JSONValue {
        let reason = CoachPlanTools.reasonSchema
        let nullableReason: JSONValue = {
            guard case .object(var o) = reason else { return reason }
            o["type"] = ["object", "null"]
            return .object(o)
        }()
        let session: JSONValue = [
            "type": "object", "additionalProperties": false,
            "required": ["date", "routine", "replaces", "title", "summary", "minutes", "no_cardio", "reason", "exercises"],
            "properties": ["date": ["type": "string", "description": "yyyy-MM-dd, today or later"],
                           "routine": ["type": ["string", "null"]],
                           "replaces": ["type": "array", "items": ["type": "string"]],
                           "title": ["type": "string"], "summary": ["type": "string"],
                           "minutes": ["type": ["integer", "null"]], "no_cardio": ["type": "boolean"], "reason": reason,
                           "exercises": ["type": "array", "items": exerciseSchema(reason: nullableReason)]],
        ]
        return ["type": "object", "additionalProperties": false,
                "required": ["summary", "block_phase", "focus", "sessions"],
                "properties": ["summary": ["type": "string"],
                               "block_phase": ["type": ["string", "null"], "enum": ["accumulate", "deload", "test", .null]],
                               "focus": ["type": ["string", "null"], "description": "One line: how this week moves toward the goal. No weights: they can still change."],
                               "sessions": ["type": "array", "items": session]]]
    }

    func propose(_ args: JSONValue) throws -> JSONValue {
        let ymd = JournalCalendar.ymd
        /// Given when planning a week, rather than a workout on its own.
        var weekPhase: WeekPhase?
        if let raw = args["block_phase"]?.stringValue {
            guard let phase = WeekPhase(rawValue: raw) else { throw ToolInputError(message: "block_phase must be accumulate, deload, test or null.") }
            weekPhase = phase
        }
        let isWeek = weekPhase != nil
        var focus = (args["focus"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if isWeek && focus.isEmpty { focus = args["summary"]?.stringValue ?? "This week's plan" }
        let parts = (args["sessions"]?.arrayValue ?? []).sorted { ($0["date"]?.stringValue ?? "") < ($1["date"]?.stringValue ?? "") }
        guard !parts.isEmpty else { throw ToolInputError(message: "sessions is empty.") }

        let schedule = journal.schedule()
        let lastDay = cal.date(byAdding: .day, value: Self.maxDaysAhead, to: today)!
        func dayOf(_ item: JSONValue) -> Date? {
            JournalCalendar.parseDay(item["date"]?.stringValue ?? "").map { cal.startOfDay(for: $0) }
        }
        let gymDays = schedule?.gymDaysPerWeek ?? 3
        let daysPerWeek = Dictionary(grouping: Set(parts.compactMap(dayOf))) { JournalCalendar.weekStart(for: $0) }
        if isWeek, let most = daysPerWeek.values.map(\.count).max(), most > gymDays + 1 {
            throw ToolInputError(message: "\(most) days is more than the schedule (\(gymDays) gym days). Plan at most \(gymDays + 1), and more than \(gymDays) only if the user asked.")
        }
        let targets = Dictionary(liftTargets(planStart: today).map { ($0.key, $0) }) { a, _ in a }
        // Body weight lifts the user does, or has a goal to do, with added weight.
        let weighted = Set(targets.values.filter { ($0.lastLoad ?? 0) > 0 }.map(\.key)
            + journal.activeGoals().filter { ($0.targetLoadKg ?? 0) > 0 }.compactMap(\.exerciseKey))
        let onCards = ProposalActions(context: context, now: now).proposals(turn: turnID).flatMap(\.changes)
            .filter { $0.op == .planSession && ($0.isPending || $0.isApplied) }.compactMap(\.weekSession)
        func id(_ date: String, _ title: String) -> String { date + " " + title.lowercased() }
        var taken = Set(onCards.map { id($0.session.date, $0.session.title) })
        var replacedIDs = Set(onCards.flatMap { $0.replaces ?? [] })
        // Re-planning a week that is under way: what is done, and what stays, counts too.
        let thisWeek = JournalCalendar.weekStart(for: now())
        let onlyThisWeek = parts.compactMap(dayOf).allSatisfy { JournalCalendar.weekStart(for: $0) == thisWeek }
        let current: [Session] = isWeek && onlyThisWeek ? journal.gymThisWeek() : []
        let replanning = current.contains { $0.status.isFinished || $0.isMissed(on: today) }
        var around: [(day: Date, title: String, muscles: Set<MuscleGroup>)] = []
        if replanning {
            var leaving = replacedIDs
            for raw in parts.flatMap({ $0["replaces"]?.arrayValue ?? [] }).compactMap(\.stringValue) {
                if let s = read.session(ref: raw) { leaving.insert(s.id) }
            }
            around = current.filter { !$0.isMissed(on: today) && !leaving.contains($0.id) }
                .map { (cal.startOfDay(for: $0.date), $0.title, $0.liftedMuscles) }
            for spec in onCards {
                guard let day = JournalCalendar.parseDay(spec.session.date) else { continue }
                around.append((cal.startOfDay(for: day), spec.session.title, muscles(of: spec.session)))
            }
            let days = Set(around.map(\.day)).union(parts.compactMap(dayOf)).count
            if days > gymDays + 1 {
                throw ToolInputError(message: "With what is done and what stays planned that makes \(days) gym days this week; the schedule has \(gymDays). Don't cram: merge workouts or leave one out.")
            }
        }
        /// This call's top weight per lift so far, so a lift done twice in a week is compared with its first day.
        var earlier: [String: Double] = [:]

        var valid: [ProposedChange] = []
        var rejected: [JSONValue] = []
        for item in parts {
            let date = String((item["date"]?.stringValue ?? "").prefix(10))
            do {
                guard let day = dayOf(item), day >= today, day <= lastDay else {
                    throw ToolInputError(message: "date must be from today (\(ymd.string(from: today))) to \(ymd.string(from: lastDay)), as yyyy-MM-dd.")
                }
                let planned = journal.sessions(from: day, to: cal.date(byAdding: .day, value: 1, to: day)!)
                    .filter { $0.kind == .gym && !$0.isHidden && !replacedIDs.contains($0.id) }
                var replaces: [Session] = []
                for raw in item["replaces"]?.arrayValue?.compactMap(\.stringValue) ?? [] {
                    guard let s = read.session(ref: raw), s.kind == .gym, s.status == .planned else {
                        throw ToolInputError(message: "replaces: \(raw) isn't a planned workout.")
                    }
                    if replanning, s.date >= today, journal.isUsersOwn(s) {
                        throw ToolInputError(message: "The user put \(s.title) on that day themselves. Leave it and pick another day.")
                    }
                    guard !replacedIDs.contains(s.id) else { throw ToolInputError(message: "\(raw) is already replaced by another workout.") }
                    replaces.append(s)
                }
                // Planning a week over days that have workouts: each one is replaced on purpose, never doubled by accident.
                if isWeek, let other = planned.first(where: { p in !replaces.contains { $0.id == p.id } }) {
                    if replanning, journal.isUsersOwn(other), other.status == .planned {
                        throw ToolInputError(message: "The user put \(other.title) on \(date) themselves. Leave it and pick another day.")
                    }
                    throw ToolInputError(message: other.status == .planned
                        ? "\(other.title) is already planned on \(date). Put its ref \(read.ref(other)) in replaces, or pick another day."
                        : "\(date) already has a started or finished workout.")
                }
                let sessionReason = try plan.validateReason(item["reason"])
                var part = Self.workout(item, date: date)
                guard !taken.contains(id(date, part.title)) else { throw ToolInputError(message: "\(part.title) on \(date) is already on a card from this turn.") }

                let routine = try self.routine(item["routine"])
                let phase = weekPhase ?? journal.trainingWeek(startingOn: day)?.phase ?? .accumulate
                let minutes = item["minutes"]?.intValue.map { min(max($0, 10), 240) }
                    ?? max(schedule?.sessionLengthMin ?? 60, routine?.plannedMinutes ?? 0)
                let (validator, found) = complete(&part, from: routine, minutes: minutes,
                                                  noCardio: item["no_cardio"]?.boolValue ?? false, weighted: weighted)
                var errors = found
                let catalog = validator.catalog
                // Every lift against the engine (or a reason), and deload weeks lighter.
                var reasons: [String: CoachReason] = [:]
                var lastLoads: [String: Double] = [:]
                for ex in part.lifts {
                    let key = ex.exerciseKey
                    let given = item["exercises"]?.arrayValue?
                        .first { $0["key"]?.stringValue == key && $0["part"]?.stringValue == "main" }?["reason"]
                    let ownReason: CoachReason? = given.flatMap { g in
                        if case .object = g { return try? plan.validateReason(g) }
                        return nil
                    }
                    guard let t = targets[key], let top = ex.top, top.seconds == 0 else {
                        reasons[key] = ownReason
                        continue
                    }
                    if let l = earlier[key] ?? t.lastLoad { lastLoads[key] = l }
                    if case .object = given ?? .null, ownReason == nil {
                        errors.append("\(t.name): its reason is invalid (code, one sentence, evidence refs from this turn, principle).")
                        continue
                    }
                    let step = validator.step(for: key)
                    switch phase {
                    case .deload:
                        let lastSets = t.lastSets
                        let maxSets = max(1, Int((Double(lastSets) * 0.6).rounded(.up)))
                        if ex.working.count > maxSets {
                            errors.append("\(t.name): a deload week has about half the sets: at most \(maxSets) (last time \(lastSets)).")
                        } else if let l = t.lastLoad, top.loadKg > l + 0.01 {
                            errors.append("\(t.name): a deload week keeps the load at or below last time (\(Load.kg(l))).")
                        } else {
                            reasons[key] = ownReason ?? CoachReason(
                                code: "deload", text: "Deload week: \(ex.working.count) sets instead of \(lastSets), at or below last time's load, to shed fatigue.",
                                evidence: t.lastRef.map { [$0] } ?? [], principle: "deload-and-fatigue/deload-week")
                        }
                    case .accumulate, .test:
                        let s = t.suggestion
                        let reps = top.reps
                        // Within half a step is the same weight: loads are snapped to the gym's steps.
                        let follows = abs(top.loadKg - s.loadKg) <= step / 2 + 0.01 && reps == s.reps
                        if let l = t.lastLoad, l > 0, top.loadKg > l * (1 + Progression.maxJumpFraction) + step {
                            errors.append("\(t.name): \(Load.kg(top.loadKg)) is too big a jump from last time (\(Load.kg(l))).")
                        } else if follows {
                            reasons[key] = ownReason ?? CoachReason(code: t.code, text: s.text, evidence: s.evidence, principle: s.principle)
                        } else if let ownReason {
                            reasons[key] = ownReason
                        } else if phase == .test && reps <= 3 {
                            reasons[key] = CoachReason(code: "goal", text: "Test week: a heavy single or triple to check progress.",
                                                          evidence: t.lastRef.map { [$0] } ?? [], principle: "testing/top-set")
                        } else {
                            errors.append("\(t.name): this differs from the engine (engine target is \(s.target): \(s.text)). Give this exercise your reason for it.")
                        }
                    }
                }
                let trains = muscles(of: part)
                if replanning, sessionReason.code != "preference" {
                    for other in around where abs(cal.dateComponents([.day], from: other.day, to: day).day ?? 0) == 1 {
                        let both = other.muscles.intersection(trains).map(\.label).sorted()
                        guard !both.isEmpty else { continue }
                        errors.append("\(both.joined(separator: ", ")) would be trained two days in a row (\(other.title) on \(ymd.string(from: other.day))). Pick another day, change its lifts, merge it or leave it out. Only if the user chose this day themselves, use the reason code preference.")
                    }
                }
                if !errors.isEmpty { throw ToolInputError(message: errors.joined(separator: " ")) }
                around.append((day, part.title, trains))
                for ex in part.lifts { if let top = ex.top, top.seconds == 0 { earlier[ex.exerciseKey] = top.loadKg } }
                taken.insert(id(date, part.title))
                replacedIDs.formUnion(replaces.map(\.id))
                let spec = WeekSessionSpec(weekStart: JournalCalendar.weekStart(for: day), phase: phase.rawValue, focus: isWeek ? focus : "",
                                           session: part, replaces: replaces.map(\.id), exerciseReasons: reasons, lastLoads: lastLoads)
                let fmt = Date.FormatStyle().weekday(.abbreviated).day().month(.abbreviated)
                valid.append(ProposedChange(
                    op: .planSession, sessionID: UUID(), sessionRef: "s:" + date,
                    exerciseName: "\(day.formatted(fmt)) \(part.title)",
                    weekSession: spec,
                    from: replaces.isEmpty ? "nothing planned" : "planned " + replaces.map(\.title).joined(separator: ", "),
                    to: spec.lines(names: catalog.mapValues(\.name)).joined(separator: ", "),
                    direction: .same, reason: sessionReason))
            } catch let e as ToolInputError {
                rejected.append(["item": .string("session \(date)"), "why": .string(e.message)])
            }
        }

        guard !valid.isEmpty else {
            return ["status": "nothing_valid", "rejected": .array(rejected),
                    "note": "Nothing was saved. Call plan_workouts again now with the rejected workouts fixed."]
        }
        let proposal = ProposalActions(context: context, now: now)
            .propose(valid, summary: args["summary"]?.stringValue ?? "Workouts", turnID: turnID, mode: applyMode)
        onProposal(proposal)
        guard case .object(var out) = ProposalActions.result(proposal) else { return .null }
        out["accepted"] = .array(valid.map { .string($0.title) })
        out["card_sessions"] = .number(Double(proposal.changes.count))
        out["rejected"] = .array(rejected)
        // What stays in those weeks beside the new workouts, so nothing is left behind by accident.
        let weeks = Set(valid.compactMap { $0.weekSession?.weekStart })
        let new = Set(proposal.changes.map(\.sessionID))
        let inWeeks: [Session] = weeks.sorted().flatMap { journal.sessions(from: max($0, today), to: cal.date(byAdding: .day, value: 7, to: $0)!) }
        let staying: [Session] = inWeeks
            .filter { $0.kind == .gym && $0.status == .planned && !$0.isHidden && !replacedIDs.contains($0.id) && !new.contains($0.id) }
        if applyMode == .askFirst, !staying.isEmpty { out["also_stay_planned"] = .array(staying.map { .string("\(read.ref($0)) \($0.title)") }) }
        if !rejected.isEmpty { out["note"] = "Some workouts were rejected. Call plan_workouts again with only those, fixed." }
        return .object(out)
    }

    /// The muscles a workout's lifts train, as `Session.liftedMuscles` counts them.
    private func muscles(of w: PlannedWorkout) -> Set<MuscleGroup> {
        Set(w.lifts.filter { ($0.top?.seconds ?? 0) == 0 }.compactMap { journal.exercise(key: $0.exerciseKey)?.muscleGroup })
            .subtracting(MuscleGroup.everyDay)
    }

    /// How far ahead a workout can be planned.
    static let maxDaysAhead = 60

    /// Makes a workout whole and checks it: the first loaded lift gets a warm-up set, and parts the coach
    /// left out come from the routine, else a warm-up and stretches for the muscles trained.
    func complete(_ part: inout PlannedWorkout, from routine: Routine?, minutes: Int, noCardio: Bool = false,
                  weighted: Set<String> = []) -> (validator: PlanValidator, errors: [String]) {
        let saved = routine.map { journal.items(of: $0) } ?? []
        // A saved routine shows what the gym has, whatever the equipment list says.
        let known = ExerciseCatalog.ensure(in: context)
        let validator = PlanValidator(context: context, weighted: weighted, extra: Set(saved.flatMap { known[$0.exerciseKey]?.equipment ?? [] }))
        let catalog = validator.catalog
        let routineItems = saved.filter { !validator.restricted.contains($0.exerciseKey) }
        if part.lifts.isEmpty, part.items.isEmpty || routineItems.contains(where: { $0.block == .main }) {
            return (validator, ["give the main exercises."])
        }

        // At most 3 warm-up sets: keep the heaviest three rather than reject the workout.
        for i in part.items.indices where part.items[i].block == .main && part.items[i].warmUps.count > 3 {
            let heaviest = part.items[i].warmUps.sorted { $0.loadKg < $1.loadKg }.suffix(3)
            part.items[i].sets = Array(heaviest) + part.items[i].working
        }
        // The first loaded lift always starts lighter: the routine's warm-up sets, else about half the load.
        if let i = part.items.firstIndex(where: { i in
            i.block == .main && catalog[i.exerciseKey].map { !$0.isBodyweight && $0.kind == .strength } == true
        }), part.items[i].warmUps.isEmpty {
            let key = part.items[i].exerciseKey
            let own = routineItems.first { $0.block == .main && $0.exerciseKey == key }?.warmUps ?? []
            part.items[i].sets = (own.isEmpty ? [Journal.warmUpSet(for: part.items[i], step: validator.step(for: key))] : own) + part.items[i].sets
        }
        if noCardio { part.items.removeAll { $0.block == .cardio } }
        for block in [SessionBlock.preWorkout, .cardio, .postWorkout] where part.items(in: block).isEmpty && !(noCardio && block == .cardio) {
            part.items += routineItems.filter { $0.block == block }
        }
        let defaults = part.lifts.isEmpty ? (pre: [], post: []) : warmUpAndCoolDown(for: part.lifts.map(\.exerciseKey), available: validator.available, restricted: validator.restricted)
        for (block, extra) in [(SessionBlock.preWorkout, defaults.pre), (.postWorkout, defaults.post)] where part.items(in: block).count < 2 {
            let has = Set(part.items(in: block).map(\.exerciseKey))
            part.items += extra.filter { !has.contains($0.exerciseKey) }
        }
        part.items = SessionBlock.allCases.flatMap { part.items(in: $0) }
        let errors = validator.check(&part, sessionLengthMin: minutes, routineLifts: routineItems.filter { $0.block == .main }.count)
        return (validator, errors)
    }

    /// Reads one workout as the coach's tools give it.
    static func workout(_ item: JSONValue, date: String) -> PlannedWorkout {
        let items = (item["exercises"]?.arrayValue ?? []).compactMap { e -> WorkoutItem? in
            guard let key = e["key"]?.stringValue else { return nil }
            let sets = (e["sets"]?.arrayValue ?? []).flatMap { s in
                (0..<min(max(s["count"]?.intValue ?? 1, 1), 12)).map { _ in
                    WorkoutItem.Set(loadKg: s["load_kg"]?.doubleValue ?? 0, reps: s["reps"]?.intValue ?? 0,
                                    seconds: max(s["seconds"]?.intValue ?? 0, 0), isWarmUp: s["warm_up"]?.boolValue ?? false)
                }
            }
            let note = e["note"]?.stringValue ?? ""
            return WorkoutItem(exerciseKey: key, sets: sets, restSeconds: e["rest_seconds"]?.intValue,
                               block: PlanValidator.block(named: e["part"]?.stringValue) ?? .main, note: note.isEmpty ? nil : note)
        }
        let title = (item["title"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return PlannedWorkout(date: date, title: title.isEmpty ? "Workout" : title,
                              summary: item["summary"]?.stringValue ?? "", durationMin: 60, items: items)
    }
}
