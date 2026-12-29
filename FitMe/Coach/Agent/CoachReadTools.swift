import Foundation
import SwiftData

/// Errors a tool returns to the model (it reads the message and can try again).
struct ToolInputError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// The coach's read tools. They answer at once from the journal, Metrics and Apple Health,
/// change nothing, and tag every row with a short ref (for example `s:2026-12-05`,
/// `h:bench_press:2026-12-05`) so later reasons can point at real data. All arithmetic
/// happens here, never in the model.
@MainActor
struct CoachReadTools {
    let context: ModelContext
    var health: CoachHealthSource?
    var now: () -> Date = { AppClock.now }
    /// Collects every tool output of the turn, so proposals can check their evidence refs.
    var ledger: TurnLedger?

    private var journal: Journal { Journal(context: context, now: now) }
    private var cal: Calendar { JournalCalendar.calendar }
    private var today: Date { cal.startOfDay(for: now()) }

    static let names = ["get_profile", "get_calendar", "get_session", "get_exercise_history", "compute_progress",
                        "get_recovery", "get_health_workouts", "search_exercises", "get_changes", "get_consistency",
                        "load_skill"]

    var tools: [AgentTool] {
        var list: [AgentTool] = [
            tool("get_profile", "The user's goal, About you, schedule, equipment, active exercise restrictions and when they joined. Call it before coaching advice you haven't grounded yet.",
                 object([:], required: [])) { _ in profile() },
            tool("get_calendar", "Sessions between two dates (planned, done, missed, other sports and rest days), one row each with its ref. At most 62 days.",
                 object(["from": date, "to": date], required: ["from", "to"])) { try calendar($0.args) },
            tool("get_session", "One session in full: every exercise and set (planned, target, actual, RIR, skips), notes and the changes made to it.",
                 object(["ref": ["type": "string", "description": "A session ref from get_calendar, like s:2026-12-05 or s:2026-12-05#2."]], required: ["ref"])) { try session($0.args) },
            tool("get_exercise_history", "Every finished session of one exercise over the last N weeks, newest first: sets, top set, e1RM, volume, RIR and whether targets were hit.",
                 object(["exercise_key": ["type": "string"], "weeks": ["type": "integer", "minimum": 1, "maximum": 52]], required: ["exercise_key", "weeks"])) { try exerciseHistory($0.args) },
            tool("compute_progress", "Weekly series and trend of a metric, computed by the app. Never compute numbers yourself; call this.",
                 object(["metric": ["type": "string", "enum": .array(Self.metrics.map { .string($0) })],
                         "exercise_key": ["type": ["string", "null"]],
                         "muscle": ["type": ["string", "null"], "description": "chest, back, shoulders, biceps, triceps, quads, hamstrings, glutes, calves, core, full_body"],
                         "weeks": ["type": "integer", "minimum": 1, "maximum": 52]],
                        required: ["metric", "exercise_key", "muscle", "weeks"])) { try progress($0.args) },
            tool("get_recovery", "Sleep, resting heart rate, HRV and steps per day from Apple Health, the user's baselines, recovery flags and training load (last 7 days vs 28-day weekly average).",
                 object(["days": ["type": "integer", "minimum": 1, "maximum": 60]], required: ["days"])) { await recovery($0.args) },
            tool("get_health_workouts", "Workouts imported from Apple Health (runs, rides, sports) between two dates, with duration, effort and heart rate.",
                 object(["from": date, "to": date], required: ["from", "to"])) { try healthWorkouts($0.args) },
            tool("search_exercises", "Exercises from the library that fit the user's equipment and avoid their active restrictions.",
                 object(["query": ["type": ["string", "null"]], "muscle": ["type": ["string", "null"]],
                         "limit": ["type": "integer", "minimum": 1, "maximum": 30]], required: ["query", "muscle", "limit"])) { searchExercises($0.args) },
            tool("get_changes", "Changes made to the plan and journal (by the user, the coach, the plan or Apple Health) between two dates, newest first, with reasons.",
                 object(["from": date, "to": date, "limit": ["type": "integer", "minimum": 1, "maximum": 50]], required: ["from", "to", "limit"])) { try changes($0.args) },
            tool("get_consistency", "How consistent the user has been: sessions per week, adherence, streaks, gaps, usual and most-missed days, total time.",
                 object(["weeks": ["type": "integer", "minimum": 1, "maximum": 104]], required: ["weeks"])) { consistency($0.args) },
        ]
        if !CoachSkills.all.isEmpty {
            list.append(tool("load_skill", "Loads one coaching skill (evidence-based rules, reason templates, principle names). The list is in your instructions.",
                             object(["name": ["type": "string", "enum": .array(CoachSkills.all.keys.sorted().map { .string($0) })]], required: ["name"])) { try loadSkill($0.args) })
        }
        return list
    }

    // MARK: Schema helpers

    private var date: JSONValue { ["type": "string", "description": "yyyy-MM-dd"] }

    private func object(_ props: [String: JSONValue], required: [String]) -> JSONValue {
        ["type": "object", "properties": .object(props), "required": .array(required.map { .string($0) }), "additionalProperties": false]
    }

    private func tool(_ name: String, _ description: String, _ parameters: JSONValue,
                      _ run: @escaping @MainActor (ToolCall) async throws -> JSONValue) -> AgentTool {
        let ledger = ledger
        return AgentTool(spec: ToolSpec(name: name, description: description, parameters: parameters)) { call in
            let out = try await run(call).jsonText
            ledger?.add(out)
            return out
        }
    }

    // MARK: Formatting

    private static let weekday: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "EEE"
        return f
    }()

    private func day(_ d: Date) -> JSONValue { .string(JournalCalendar.ymd.string(from: d)) }
    private func num(_ v: Double?, _ places: Double = 10) -> JSONValue {
        guard let v, v.isFinite else { return .null }
        return .number((v * places).rounded() / places)
    }
    private func int(_ v: Int?) -> JSONValue { v.map { .number(Double($0)) } ?? .null }
    private func str(_ s: String?) -> JSONValue { s.map { .string($0) } ?? .null }

    private func parseDate(_ value: JSONValue?, _ name: String) throws -> Date {
        guard let text = value?.stringValue, let d = JournalCalendar.parseDay(text) else {
            throw ToolInputError(message: "\(name) must be a date as yyyy-MM-dd.")
        }
        return cal.startOfDay(for: d)
    }

    private func range(_ args: JSONValue, maxDays: Int = 62) throws -> (Date, Date) {
        let from = try parseDate(args["from"], "from")
        let to = try parseDate(args["to"], "to")
        guard from <= to else { throw ToolInputError(message: "from must be on or before to.") }
        guard let days = cal.dateComponents([.day], from: from, to: to).day, days <= maxDays else {
            throw ToolInputError(message: "Ask for at most \(maxDays) days at a time.")
        }
        return (from, cal.date(byAdding: .day, value: 1, to: to)!)
    }

    private var exercises: [Exercise] { (try? context.fetch(FetchDescriptor<Exercise>())) ?? [] }

    /// Finds an exercise by key, or by name when the model used the name.
    private func exercise(_ value: JSONValue?) throws -> Exercise {
        guard let raw = value?.stringValue?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else {
            throw ToolInputError(message: "exercise_key is required.")
        }
        let all = exercises
        let lower = raw.lowercased()
        if let e = all.first(where: { $0.key == raw }) ?? all.first(where: { $0.key.lowercased() == lower })
            ?? all.first(where: { $0.name.lowercased() == lower }) { return e }
        let close = all.filter { $0.name.lowercased().contains(lower) || $0.key.contains(lower.replacingOccurrences(of: " ", with: "_")) }
            .prefix(5).map(\.key)
        throw ToolInputError(message: "No exercise \"\(raw)\". " + (close.isEmpty ? "Use search_exercises." : "Did you mean: \(close.joined(separator: ", "))?"))
    }

    // MARK: Session refs

    /// Sessions of one day in a stable order, so `#2` always means the same one.
    private func sessions(on date: Date) -> [Session] {
        journal.sessions(from: date, to: cal.date(byAdding: .day, value: 1, to: date)!)
            .filter { !$0.isHidden }
            .sorted { ($0.kindRaw, $0.title, $0.id.uuidString) < ($1.kindRaw, $1.title, $1.id.uuidString) }
    }

    func ref(_ s: Session) -> String {
        let base = "s:" + JournalCalendar.ymd.string(from: s.date)
        let same = sessions(on: s.date)
        guard same.count > 1, let i = same.firstIndex(where: { $0.id == s.id }), i > 0 else { return base }
        return base + "#\(i + 1)"
    }

    func session(ref: String) -> Session? {
        let body = ref.hasPrefix("s:") ? String(ref.dropFirst(2)) : ref
        let parts = body.split(separator: "#")
        guard let first = parts.first, let d = JournalCalendar.ymd.date(from: String(first)) else { return nil }
        let list = sessions(on: cal.startOfDay(for: d))
        let index = parts.count > 1 ? (Int(parts[1]) ?? 1) - 1 : 0
        return list.indices.contains(index) ? list[index] : nil
    }

    // MARK: get_profile

    func profile() -> JSONValue {
        let p = try? context.fetch(FetchDescriptor<Profile>()).first
        let schedule = journal.schedule()
        let equipment = (try? context.fetch(FetchDescriptor<EquipmentProfile>())) ?? []
        let restrictions = ((try? context.fetch(FetchDescriptor<Restriction>())) ?? []).filter(\.isActive)
        let names = Dictionary(exercises.map { ($0.key, $0.name) }) { a, _ in a }
        let joined = (try? context.fetch(FetchDescriptor<OnboardingRecord>()))?.compactMap(\.completedAt).min()
        let dayNames = ["", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        func dayName(_ i: Int) -> JSONValue { .string(dayNames.indices.contains(i) ? dayNames[i] : "\(i)") }

        // The user's name is never sent: not as a field, and not inside their own text.
        func text(_ s: String?) -> String? {
            guard let p, let s, !s.isEmpty else { return nil }
            return p.withoutName(s)
        }

        var goal: JSONValue = .null
        if let g = journal.activeGoal() {
            var progress: JSONValue = .null
            if let key = g.exerciseKey, let load = g.targetLoadKg, let reps = g.targetReps {
                let best = Metrics.goalProgress(journal.samples(before: now().addingTimeInterval(1)), exerciseKey: key, targetLoadKg: load, targetReps: reps)
                progress = .string("\(best) of \(reps) reps at \(Load.kg(load))")
            }
            goal = ["ref": .string(Journal.goalRef(g)), "statement": .string(g.statement),
                    "kind": .string(g.kindRaw), "exercise_key": str(g.exerciseKey), "target_load_kg": num(g.targetLoadKg),
                    "target_reps": int(g.targetReps), "body_metric": str(g.bodyMetric), "target_change": num(g.targetChange),
                    "start_date": day(g.startDate), "review_date": day(g.reviewDate), "why": str(g.reason.isEmpty ? nil : g.reason),
                    "secondary": str(g.secondary.isEmpty ? nil : g.secondary), "progress": progress]
        }
        return [
            "ref": "profile",
            "gender": str(p?.gender.isEmpty == false ? p?.gender : nil),
            "height_cm": num(p?.heightCm, 1),
            "about_you": str(text(p?.aboutYou)),
            "experience": str(p?.experienceLevel),
            "preferences": str(text(p?.preferences)),
            "past_bests": str(text(p?.pastBests)),
            "medical_note": str(p?.medicalFlag == true ? p.map { $0.withoutName($0.medicalNote) } : nil),
            "member_since": joined.map(day) ?? (p.map { day($0.createdAt) } ?? .null),
            "goal": goal,
            "other_goals": .array(journal.activeGoals().dropFirst().map { JSONValue.string($0.statement) }),
            "schedule": schedule.map { s -> JSONValue in
                ["gym_days_per_week": int(s.gymDaysPerWeek), "preferred_days": .array(s.preferredDays.map(dayName)),
                 "session_length_min": int(s.sessionLengthMin),
                 "other_sports": .array(s.otherSports.map { o -> JSONValue in ["name": .string(o.name), "usual_days": .array(o.usualDays.map(dayName)), "main": .bool(o.isMain)] })]
            } ?? .null,
            "equipment": .array(equipment.map { e -> JSONValue in
                ["name": .string(e.name), "equipment": .array(e.equipment.map { .string($0) }),
                 "load_steps_kg": .object(Dictionary(e.loadSteps.map { ($0.equipment, num($0.stepKg, 100)) }) { a, _ in a })]
            }),
            "restrictions": .array(restrictions.map { r -> JSONValue in
                ["exercise_key": .string(r.exerciseKey), "exercise": str(names[r.exerciseKey]), "reason": .string(r.reason), "since": day(r.startDate)]
            }),
            "body_mass_kg": num(health?.recovery.bodyMassKg ?? journal.latestBody(fat: false), 10),
            "today": day(today),
        ]
    }

    // MARK: get_calendar

    func calendar(_ args: JSONValue) throws -> JSONValue {
        let (from, to) = try range(args)
        let rows = journal.sessions(from: from, to: to).filter { !$0.isHidden }.map(row)
        return ["from": day(from), "to": day(cal.date(byAdding: .day, value: -1, to: to)!), "today": day(today), "sessions": .array(rows)]
    }

    private func row(_ s: Session) -> JSONValue {
        var o: [String: JSONValue] = [
            "ref": .string(ref(s)), "date": day(s.date), "weekday": .string(Self.weekday.string(from: s.date)),
            "kind": .string(s.kindRaw), "title": .string(s.activityType ?? s.title), "status": .string(s.isMissed(on: today) ? "missed" : s.statusRaw),
            "source": .string(s.sourceRaw),
        ]
        if s.kind != .rest {
            o["planned_min"] = int(s.plannedDurationMin)
            o["duration_min"] = int(s.durationMin)
            o["effort"] = int(s.effort)
        }
        if s.kind == .gym {
            o["working_sets_done"] = int(s.doneSetCount)
            o["working_sets_planned"] = int(s.workingSetCount)
            o["exercises"] = .array(s.strengthEntries.map { .string($0.exerciseName) })
        }
        if !s.summary.isEmpty { o["why"] = .string(s.summary) }
        return .object(o)
    }

    // MARK: get_session

    func session(_ args: JSONValue) throws -> JSONValue {
        guard let r = args["ref"]?.stringValue, let s = session(ref: r) else {
            throw ToolInputError(message: "No session with that ref. Use get_calendar to find refs.")
        }
        var o = row(s).objectValue ?? [:]
        o["entries"] = .array(s.orderedEntries.map { e -> JSONValue in
            var entry: [String: JSONValue] = [
                "exercise": .string(e.exerciseName), "exercise_key": str(e.performedExercise?.key),
                "block": .string(e.blockRaw), "rest_s": int(e.restSeconds),
                "sets": .array(e.orderedSets.map(setRow)),
            ]
            if e.isSwapped { entry["swapped_from"] = str(e.plannedExercise?.name) }
            if !e.note.isEmpty { entry["note"] = .string(e.note) }
            return .object(entry)
        })
        o["changes"] = .array(journal.changes(for: s).suffix(20).map(changeRow))
        return .object(o)
    }

    private func setRow(_ w: WorkoutSet) -> JSONValue {
        var o: [String: JSONValue] = ["label": .string(w.label), "type": .string(w.setTypeRaw), "status": .string(w.statusRaw)]
        if w.isTimed {
            o["planned_s"] = int(w.plannedSeconds)
            o["target_s"] = int(w.targetSeconds)
            o["actual_s"] = int(w.actualSeconds)
            o["distance_km"] = num(w.actualDistanceKm, 100)
        } else {
            o["planned"] = .string(Load.set(w.plannedLoadKg, w.plannedReps))
            o["target"] = .string(Load.set(w.targetLoadKg, w.targetReps))
            if w.status == .done {
                o["actual_load_kg"] = num(w.actualLoadKg ?? w.targetLoadKg, 100)
                o["actual_reps"] = int(w.actualReps)
            }
            o["rir"] = int(w.repsInReserve)
        }
        if let why = w.skipReasonRaw { o["skip_reason"] = .string(why) }
        return .object(o)
    }

    private func changeRow(_ c: ChangeRecord) -> JSONValue {
        var o: [String: JSONValue] = [
            "ref": .string("c:" + String(c.id.uuidString.prefix(8)).lowercased()),
            "at": .string(JournalCalendar.ymd.string(from: c.at)), "by": .string(c.actorRaw), "action": .string(c.action),
        ]
        if !c.reason.isEmpty { o["reason"] = .string(c.reason) }
        // An About you edit holds the text itself, which can have the user's name in it.
        let p = c.before["aboutYou"] == nil && c.after["aboutYou"] == nil ? nil : (try? context.fetch(FetchDescriptor<Profile>()))?.first
        func clean(_ fields: [String: String]) -> JSONValue {
            .object(fields.mapValues { v in .string(p?.withoutName(v) ?? v) })
        }
        if !c.before.isEmpty { o["before"] = clean(c.before) }
        if !c.after.isEmpty { o["after"] = clean(c.after) }
        return .object(o)
    }

    // MARK: get_exercise_history

    /// Newest sessions get_exercise_history lists set by set (calibrated in step 5).
    static let fullHistoryRows = 8

    func exerciseHistory(_ args: JSONValue) throws -> JSONValue {
        let ex = try exercise(args["exercise_key"])
        let weeks = min(52, max(1, args["weeks"]?.intValue ?? 8))
        let since = cal.date(byAdding: .day, value: -7 * weeks, to: today)!
        let sessions = journal.sessions(from: since, to: cal.date(byAdding: .day, value: 1, to: today)!)
            .filter { $0.kind == .gym && ($0.status.isFinished || $0.status == .inProgress) && !$0.isHidden }
            .reversed()
        var rows: [JSONValue] = []
        for s in sessions {
            let entries = s.orderedEntries.filter { $0.performedExercise?.key == ex.key }
            guard !entries.isEmpty else { continue }
            let sets = entries.flatMap(\.orderedSets)
            let samples = sets.compactMap(\.sample).filter(\.counts)
            let top = samples.max { Metrics.ranks($1, above: $0) }
            let working = entries.flatMap(\.workingSets)
            let hit = !working.isEmpty && working.allSatisfy { w in
                w.status == .done && (w.actualReps ?? 0) >= w.targetReps && (w.actualLoadKg ?? w.targetLoadKg) >= w.targetLoadKg - 0.01
            }
            let rirs = working.compactMap(\.repsInReserve)
            if rows.count >= Self.fullHistoryRows {
                // Older sessions: one compact row, so a year of history stays a few thousand tokens.
                rows.append([
                    "ref": .string("h:\(ex.key):\(JournalCalendar.ymd.string(from: s.date))"),
                    "date": day(s.date),
                    "top_set": top.map { JSONValue.string(Load.set($0.loadKg, $0.reps)) } ?? .null,
                    "e1rm_kg": num(top.flatMap { Metrics.epley(loadKg: $0.loadKg, reps: $0.reps) }),
                    "target_hit": .bool(hit),
                ])
                continue
            }
            rows.append([
                "ref": .string("h:\(ex.key):\(JournalCalendar.ymd.string(from: s.date))"),
                "date": day(s.date),
                "sets": .array(sets.map(setRow)),
                "top_set": top.map { JSONValue.string(Load.set($0.loadKg, $0.reps)) } ?? .null,
                "e1rm_kg": num(top.flatMap { Metrics.epley(loadKg: $0.loadKg, reps: $0.reps) }),
                "volume_kg": num(Metrics.volume(samples).kg, 1),
                "rir_avg": rirs.isEmpty ? .null : num(Double(rirs.reduce(0, +)) / Double(rirs.count)),
                "target_hit": .bool(hit),
            ])
        }
        return ["exercise": .string(ex.name), "exercise_key": .string(ex.key), "weeks": int(weeks),
                "per_side": .bool(ex.isPerSide), "sessions": .array(rows),
                "condensed": rows.count > Self.fullHistoryRows
                    ? .string("Only the newest \(Self.fullHistoryRows) sessions list every set; older rows show the top set. Use get_session for one in full.")
                    : .null,
                "note": rows.isEmpty ? .string("No finished sessions of this exercise in that time.") : .null]
    }

    // MARK: compute_progress

    static let metrics = ["e1rm", "top_set", "volume", "weekly_sets_by_muscle", "adherence", "goal_progress", "streak",
                          "cardio_minutes", "time_in_zone", "pace", "session_load"]

    /// Monday of each of the last `weeks` weeks, oldest first, ending with this week.
    private func weekStarts(_ weeks: Int) -> [Date] {
        let thisWeek = JournalCalendar.weekStart(for: now())
        return (0..<weeks).reversed().compactMap { cal.date(byAdding: .weekOfYear, value: -$0, to: thisWeek) }
    }

    func progress(_ args: JSONValue) throws -> JSONValue {
        guard let metric = args["metric"]?.stringValue, Self.metrics.contains(metric) else {
            throw ToolInputError(message: "metric must be one of: \(Self.metrics.joined(separator: ", ")).")
        }
        let weeks = min(52, max(1, args["weeks"]?.intValue ?? 8))
        let starts = weekStarts(weeks)
        let end = cal.date(byAdding: .day, value: 1, to: today)!
        let all = journal.sessions(from: starts.first ?? today, to: end).filter { !$0.isHidden }
        func inWeek(_ i: Int) -> [Session] {
            let s = starts[i]
            let e = cal.date(byAdding: .weekOfYear, value: 1, to: s)!
            return all.filter { $0.date >= s && $0.date < e }
        }
        var values: [Double?] = []
        var refBase = "p:\(metric)"
        var note: String?

        switch metric {
        case "e1rm", "top_set", "volume":
            let ex = try exercise(args["exercise_key"])
            refBase += ":\(ex.key)"
            values = starts.indices.map { i in
                let samples = inWeek(i).flatMap(\.samples).filter { $0.counts && $0.exerciseKey == ex.key }
                guard !samples.isEmpty else { return nil }
                switch metric {
                case "volume": return Metrics.volume(samples).kg
                case "top_set": return samples.map(\.loadKg).max()
                default: return samples.max { Metrics.ranks($1, above: $0) }.flatMap(Metrics.score)
                }
            }
            if metric == "top_set" { note = "Heaviest working set load per week, kg." }
        case "weekly_sets_by_muscle":
            guard let raw = args["muscle"]?.stringValue, let muscle = MuscleGroup(rawValue: raw.lowercased()) else {
                throw ToolInputError(message: "muscle is required for weekly_sets_by_muscle.")
            }
            refBase += ":\(muscle.rawValue)"
            values = starts.indices.map { i in
                Double(inWeek(i).flatMap(\.strengthEntries)
                    .filter { $0.performedExercise?.muscleGroup == muscle }
                    .flatMap(\.workingSets).filter { $0.status == .done }.count)
            }
            note = "Done working sets per week for \(muscle.label)."
        case "adherence":
            values = starts.indices.map { i in
                // Finished sessions and past ones that never happened count; today's unfinished one doesn't yet.
                let gym = inWeek(i).filter { $0.kind == .gym && ($0.status.isFinished || $0.date < today) }
                let planned = gym.reduce(0) { $0 + $1.workingSetCount }
                let done = gym.reduce(0) { $0 + $1.doneSetCount }
                return planned > 0 ? Double(done) / Double(planned) * 100 : nil
            }
            note = "Percent of planned working sets done, missed sessions included."
        case "goal_progress":
            guard let g = journal.activeGoal(), let key = g.exerciseKey, let load = g.targetLoadKg, let reps = g.targetReps else {
                return ["metric": .string(metric), "note": "The current goal isn't a lift target, so there's no rep progress to chart."]
            }
            refBase += ":\(key)"
            values = starts.indices.map { i in
                let upTo = cal.date(byAdding: .weekOfYear, value: 1, to: starts[i])!
                return Double(Metrics.goalProgress(journal.samples(before: min(upTo, end)), exerciseKey: key, targetLoadKg: load, targetReps: reps))
            }
            note = "Best reps at \(Load.kg(load)) so far, out of \(reps)."
        case "streak":
            let target = journal.schedule()?.weeklySessionTarget ?? 3
            let done = journal.sessionsDonePerWeek(weeks: weeks, now: now())
            let targets = journal.weeklyTargets(weeks: weeks, now: now())
            values = done.indices.map { i in Double(Metrics.streak(sessionsDonePerWeek: Array(done[...i]), weeklyTargets: Array(targets[...i]))) }
            note = "Weeks in a row meeting the weekly target of \(target) sessions."
        case "cardio_minutes":
            values = starts.indices.map { i in
                let s = inWeek(i).filter { $0.status.isFinished }
                let activity = s.filter { $0.kind == .activity }.reduce(0) { $0 + ($1.durationMin ?? 0) }
                let gymCardio = s.filter { $0.kind == .gym }.flatMap { $0.entries(in: .cardio) }.flatMap(\.sets)
                    .filter { $0.status == .done }.reduce(0) { $0 + ($1.actualSeconds ?? $1.targetSeconds) } / 60
                return Double(activity + gymCardio)
            }
            note = "Minutes of other sports plus gym cardio per week."
        case "session_load":
            values = starts.indices.map { i in
                Double(inWeek(i).compactMap(\.loadSample).reduce(0) { $0 + $1.minutes * $1.effort })
            }
            note = "Weekly load = minutes × effort (1-10), summed."
        default:
            return ["metric": .string(metric), "note": "Not tracked yet: heart-rate zones and pace arrive with cardio coaching."]
        }

        let series: [JSONValue] = zip(starts, values).map { d, v -> JSONValue in ["week": day(d), "value": num(v)] }
        let known = values.compactMap { $0 }
        var change: JSONValue = .null
        var trend = "flat"
        if let first = known.first(where: { $0 > 0 }), let last = known.last, known.count >= 2 {
            let pct = (last - first) / first * 100
            change = num(pct)
            if pct > 2 { trend = "up" } else if pct < -2 { trend = "down" }
        }
        // Weeks since the best value was last beaten (meaningful for strength metrics).
        var stalled: JSONValue = .null
        if ["e1rm", "top_set"].contains(metric), let bestIndex = values.indices.filter({ values[$0] != nil }).max(by: { (values[$0] ?? 0) <= (values[$1] ?? 0) }) {
            stalled = int(values.count - 1 - bestIndex)
        }
        return ["ref": .string("\(refBase):\(weeks)w"), "metric": .string(metric), "series": .array(series),
                "change_pct": change, "trend": .string(trend), "stalled_weeks": stalled, "note": str(note)]
    }

    // MARK: get_recovery

    func recovery(_ args: JSONValue) async -> JSONValue {
        let days = min(60, max(1, args["days"]?.intValue ?? 7))
        let snap = health?.recovery ?? RecoverySnapshot()
        let rows = await health?.dailyRecovery(days: days, now: now()) ?? []
        let start28 = cal.date(byAdding: .day, value: -28, to: today)!
        let recent = journal.sessions(from: start28, to: cal.date(byAdding: .day, value: 1, to: today)!).filter { !$0.isHidden }
        let load = Metrics.weeklyLoad(recent.compactMap(\.loadSample), now: now(), calendar: cal)
        let hard = recent.filter { $0.status.isFinished && ($0.effort ?? 0) >= 7 && $0.date >= cal.date(byAdding: .day, value: -2, to: today)! }
        return [
            "ref": .string("r:" + JournalCalendar.ymd.string(from: today)),
            "days": .array(rows.map { r -> JSONValue in
                ["date": day(r.date), "sleep_h": num(r.sleepHours), "rhr": num(r.restingHR, 1), "hrv_ms": num(r.hrv, 1), "steps": num(r.steps, 1)]
            }),
            "today": ["sleep_h": num(snap.sleepHours), "rhr": num(snap.restingHR, 1), "hrv_ms": num(snap.hrv, 1), "steps": num(snap.stepsToday, 1)],
            "baselines": ["rhr": num(snap.restingHRBaseline, 1), "hrv_ms": num(snap.hrvBaseline, 1)],
            "flags": .array(snap.flags.map { JSONValue.string($0.label) }),
            "load": ["last_7d": num(load.last7Days, 1), "weekly_avg_28d": num(load.weeklyAverage28, 1), "ratio": num(load.ratio, 100)],
            "hard_sessions_last_2_days": .array(hard.map { JSONValue.string("\($0.activityType ?? $0.title) on \(JournalCalendar.ymd.string(from: $0.date)), effort \($0.effort ?? 0)") }),
            "note": health == nil || (rows.isEmpty && snap.isEmpty) ? .string("No Apple Health data: access not given or nothing recorded.") : .null,
        ]
    }

    // MARK: get_health_workouts

    func healthWorkouts(_ args: JSONValue) throws -> JSONValue {
        let (from, to) = try range(args, maxDays: 90)
        let rows = journal.sessions(from: from, to: to).filter { $0.source == .appleHealth }.map { s -> JSONValue in
            ["ref": .string(ref(s)), "date": day(s.date), "activity": .string(s.activityType ?? s.title),
             "duration_min": int(s.durationMin), "effort": int(s.effort), "avg_hr": num(s.avgHeartRate, 1),
             "max_hr": num(s.maxHeartRate, 1), "kcal": num(s.activeEnergyKcal, 1), "hidden": .bool(s.isHidden)]
        }
        return ["workouts": .array(rows), "note": rows.isEmpty ? .string("No Apple Health workouts in that range.") : .null]
    }

    // MARK: search_exercises

    func searchExercises(_ args: JSONValue) -> JSONValue {
        let query = args["query"]?.stringValue?.lowercased().trimmingCharacters(in: .whitespaces) ?? ""
        let muscle = args["muscle"]?.stringValue.flatMap { MuscleGroup(rawValue: $0.lowercased()) }
        let limit = min(30, max(1, args["limit"]?.intValue ?? 10))
        let owned = Set(((try? context.fetch(FetchDescriptor<EquipmentProfile>())) ?? []).flatMap(\.equipment))
        let restricted = Set(((try? context.fetch(FetchDescriptor<Restriction>())) ?? []).filter(\.isActive).map(\.exerciseKey))
        let words = query.split(separator: " ").map(String.init)
        let matches = exercises
            .filter { !restricted.contains($0.key) }
            .filter { owned.isEmpty || $0.isBodyweight || $0.equipment.isEmpty || $0.equipment.allSatisfy { owned.contains($0) || $0 == "bodyweight" } }
            .filter { muscle == nil || $0.muscleGroup == muscle }
            .filter { e in words.isEmpty || words.allSatisfy { w in e.name.lowercased().contains(w) || e.key.contains(w) || e.movementPattern.contains(w) } }
            .sorted { $0.name < $1.name }
        return [
            "results": .array(matches.prefix(limit).map { e -> JSONValue in
                ["exercise_key": .string(e.key), "name": .string(e.name), "muscle": .string(e.muscleGroup.rawValue),
                 "kind": .string(e.kindRaw), "equipment": .array(e.equipment.map { .string($0) }),
                 "per_side": .bool(e.isPerSide), "alternatives": .array(e.alternativeKeys.prefix(4).map { .string($0) })]
            }),
            "total": int(matches.count),
            "excluded_by_restrictions": .array(restricted.sorted().map { .string($0) }),
        ]
    }

    // MARK: get_changes

    func changes(_ args: JSONValue) throws -> JSONValue {
        let (from, to) = try range(args, maxDays: 120)
        let limit = min(50, max(1, args["limit"]?.intValue ?? 20))
        let d = FetchDescriptor<ChangeRecord>(predicate: #Predicate { $0.at >= from && $0.at < to }, sortBy: [SortDescriptor(\.at, order: .reverse)])
        // Loading training history is bookkeeping, not a change to the plan or a workout: the sessions
        // themselves are the record of what happened.
        let rows = ((try? context.fetch(d)) ?? []).filter { $0.journalAction != .importHistory }.prefix(limit).map(changeRow)
        return ["changes": .array(Array(rows))]
    }

    // MARK: get_consistency

    func consistency(_ args: JSONValue) -> JSONValue {
        let weeks = min(104, max(1, args["weeks"]?.intValue ?? 12))
        let starts = weekStarts(weeks)
        let all = journal.allSessions().filter { !$0.isHidden }
        let counted = all.filter(\.countsTowardWeek)
        let joined = (try? context.fetch(FetchDescriptor<OnboardingRecord>()))?.compactMap(\.completedAt).min()
            ?? (try? context.fetch(FetchDescriptor<Profile>()).first?.createdAt) ?? counted.first?.date
        let target = journal.schedule()?.weeklySessionTarget ?? 3
        let perWeekCounts = journal.sessionsDonePerWeek(weeks: weeks, now: now())
        var perWeek: [JSONValue] = []
        var plannedTotal = 0
        var doneTotal = 0
        for (i, s) in starts.enumerated() {
            let e = cal.date(byAdding: .weekOfYear, value: 1, to: s)!
            let week = all.filter { $0.date >= s && $0.date < e }
            let planned = week.filter { $0.kind == .gym && $0.source != .appleHealth }.count
            let done = perWeekCounts.indices.contains(i) ? perWeekCounts[i] : 0
            let minutes = week.filter(\.countsTowardWeek).reduce(0) { $0 + ($1.durationMin ?? 0) }
            let pastPlanned = week.filter { $0.kind == .gym && $0.date < today }
            plannedTotal += pastPlanned.count
            doneTotal += pastPlanned.filter { $0.status.isFinished }.count
            perWeek.append(["week": day(s), "done": int(done), "planned_gym": int(planned), "minutes": int(minutes)])
        }
        let targets = journal.weeklyTargets(weeks: weeks, now: now())
        let streaks = perWeekCounts.indices.map { Metrics.streak(sessionsDonePerWeek: Array(perWeekCounts[...$0]), weeklyTargets: Array(targets[...$0])) }
        let dates = counted.map(\.date).sorted()
        let longestGap = zip(dates, dates.dropFirst()).map { cal.dateComponents([.day], from: $0, to: $1).day ?? 0 }.max() ?? 0
        let weekdayNames = ["", "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        let window = all.filter { $0.date >= (starts.first ?? today) }
        var doneByDay: [Int: Int] = [:]
        var missedByDay: [Int: Int] = [:]
        for s in window where s.kind == .gym {
            let w = cal.component(.weekday, from: s.date)
            if s.status.isFinished { doneByDay[w, default: 0] += 1 }
            if s.isMissed(on: today) { missedByDay[w, default: 0] += 1 }
        }
        let usual = doneByDay.sorted { $0.value > $1.value }.prefix(3).map { JSONValue.string(weekdayNames[$0.key]) }
        let mostMissed = missedByDay.max { $0.value < $1.value }.map { weekdayNames[$0.key] }
        let finishedInWindow = window.filter(\.countsTowardWeek)
        let minutes = finishedInWindow.compactMap(\.durationMin)
        var byKind: [String: JSONValue] = [:]
        for (k, v) in Dictionary(grouping: finishedInWindow, by: { $0.kind == .activity ? ($0.activityType ?? "activity") : $0.kindRaw }) {
            byKind[k] = int(v.count)
        }
        return [
            "ref": .string("k:\(weeks)w:" + JournalCalendar.ymd.string(from: today)),
            "member_since": joined.map(day) ?? .null,
            "weeks_with_app": joined.map { int(max(1, (cal.dateComponents([.day], from: $0, to: now()).day ?? 0) / 7 + 1)) } ?? .null,
            "total_sessions": int(counted.count),
            "weekly_target": int(target),
            "sessions_by_kind": .object(byKind),
            "per_week": .array(perWeek),
            "adherence_pct": plannedTotal > 0 ? num(Double(doneTotal) / Double(plannedTotal) * 100, 1) : .null,
            "current_streak_weeks": int(streaks.last ?? 0),
            "longest_streak_weeks": int(streaks.max() ?? 0),
            "longest_gap_days": int(longestGap),
            "usual_days": .array(usual),
            "most_missed_day": str(mostMissed),
            "avg_session_min": minutes.isEmpty ? .null : num(Double(minutes.reduce(0, +)) / Double(minutes.count), 1),
            "total_training_hours": num(Double(counted.compactMap(\.durationMin).reduce(0, +)) / 60),
        ]
    }

    // MARK: load_skill

    func loadSkill(_ args: JSONValue) throws -> JSONValue {
        guard let name = args["name"]?.stringValue, let text = CoachSkills.all[name] else {
            throw ToolInputError(message: "Unknown skill. Available: \(CoachSkills.all.keys.sorted().joined(separator: ", ")).")
        }
        return ["name": .string(name), "skill": .string(text)]
    }
}

/// Coaching skills the model can load on demand (`CoachSkillLibrary`); `load_skill` is offered
/// only when there is at least one.
enum CoachSkills {
    static let all: [String: String] = Dictionary(uniqueKeysWithValues: CoachSkillLibrary.skills.map { ($0.name, $0.text) })
}
