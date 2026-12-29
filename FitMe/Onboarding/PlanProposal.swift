import Foundation

/// What the model proposes at the end of onboarding: About you, one measurable goal,
/// the agreed schedule and equipment, any restrictions, and the first week of gym
/// sessions with an outline of week 2. Nothing is written to the journal until the
/// user taps Looks good.
struct PlanProposal: Codable, Equatable {
    struct GoalPart: Codable, Equatable {
        var statement: String
        /// "lift", "body" or "consistency".
        var kind: String
        var exerciseKey: String?
        var targetLoadKg: Double?
        var targetReps: Int?
        /// "body_mass" or "body_fat".
        var bodyMetric: String?
        /// Change wanted, negative to lose (kg, or percentage points of body fat).
        var targetChange: Double?
        var weeksInARow: Int?
        var reviewWeeks: Int
        var reason: String
        var userWords: String?
        var secondary: String?

        enum CodingKeys: String, CodingKey {
            case statement, kind, reason, secondary
            case exerciseKey = "exercise_key"
            case targetLoadKg = "target_load_kg"
            case targetReps = "target_reps"
            case bodyMetric = "body_metric"
            case targetChange = "target_change"
            case weeksInARow = "weeks_in_a_row"
            case reviewWeeks = "review_weeks"
            case userWords = "user_words"
        }
    }

    struct SportPart: Codable, Equatable {
        var name: String
        var main: Bool
        var days: [Int]
    }

    struct SchedulePart: Codable, Equatable {
        var gymDaysPerWeek: Int
        var preferredDays: [Int]
        var sessionLengthMin: Int
        var sports: [SportPart]
        enum CodingKeys: String, CodingKey {
            case sports
            case gymDaysPerWeek = "gym_days_per_week"
            case preferredDays = "preferred_days"
            case sessionLengthMin = "session_length_min"
        }
    }

    struct StepPart: Codable, Equatable {
        var equipment: String
        var stepKg: Double
        enum CodingKeys: String, CodingKey {
            case equipment
            case stepKg = "step_kg"
        }
    }

    struct EquipmentPart: Codable, Equatable {
        var name: String
        var items: [String]
        var steps: [StepPart]
    }

    struct RestrictionPart: Codable, Equatable {
        var exerciseKey: String
        var reason: String
        enum CodingKeys: String, CodingKey {
            case reason
            case exerciseKey = "exercise_key"
        }
    }

    struct SetPart: Codable, Equatable {
        var loadKg: Double
        var reps: Int
        /// A lift held for time (a plank) instead of counted in reps.
        var seconds: Int?
        var text: String { seconds.map(Load.duration) ?? Load.set(loadKg, reps) }
        enum CodingKeys: String, CodingKey {
            case reps, seconds
            case loadKg = "load_kg"
        }
    }

    struct ExercisePart: Codable, Equatable {
        var key: String
        var restSeconds: Int
        var warmUp: [SetPart]
        var working: [SetPart]
        enum CodingKeys: String, CodingKey {
            case key, working
            case restSeconds = "rest_seconds"
            case warmUp = "warm_up"
        }
    }

    /// A stretch, mobility drill or cardio piece: done for reps or for time, never load.
    /// `rounds` is how many times (sets, holds or intervals); each round is `reps` or `seconds`.
    struct ActivityPart: Codable, Equatable {
        var key: String
        var rounds: Int
        var reps: Int?
        var seconds: Int?
        var restSeconds: Int
        /// How to do it: "Easy pace, you can talk", "Hard, 8 out of 10", "Hold each side".
        var note: String
        enum CodingKeys: String, CodingKey {
            case key, rounds, reps, seconds, note
            case restSeconds = "rest_seconds"
        }
    }

    struct SessionPart: Codable, Equatable {
        /// YYYY-MM-DD, within the seven days the request offered.
        var date: String
        var title: String
        var summary: String
        var durationMin: Int
        /// Pre-workout stretches and mobility (and maybe a few easy cardio minutes).
        var preWorkout: [ActivityPart] = []
        /// Strength exercises, each with warm-up and working sets.
        var exercises: [ExercisePart]
        /// Cardio after the lifting, or the whole session on a cardio day.
        var cardio: [ActivityPart] = []
        /// Post-workout stretches.
        var postWorkout: [ActivityPart] = []
        enum CodingKeys: String, CodingKey {
            case date, title, summary, exercises, cardio
            case durationMin = "duration_min"
            case preWorkout = "pre_workout"
            case postWorkout = "post_workout"
        }
    }

    var message: String
    var aboutYou: String
    var experienceLevel: String
    var goal: GoalPart
    var schedule: SchedulePart
    var equipment: EquipmentPart
    var restrictions: [RestrictionPart]
    /// "Two gym days, football on Saturday, Friday free for recovery."
    var weekSummary: String
    /// How week 1 moves toward the goal.
    var weekFocus: String
    var week2Outline: String
    var sessions: [SessionPart]

    enum CodingKeys: String, CodingKey {
        case message, goal, schedule, equipment, restrictions, sessions
        case aboutYou = "about_you"
        case experienceLevel = "experience_level"
        case weekSummary = "week_summary"
        case weekFocus = "week_focus"
        case week2Outline = "week2_outline"
    }

    static func parse(_ text: String) throws -> PlanProposal {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = body.firstIndex(of: "{"), let end = body.lastIndex(of: "}") {
            body = String(body[start...end])
        }
        do {
            return try JSONDecoder().decode(PlanProposal.self, from: Data(body.utf8))
        } catch {
            throw ChatGPTError.badReply
        }
    }
}

extension PlanProposal.SessionPart {
    /// Proposals saved before warm-ups, cardio and stretches have none of those keys.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decode(String.self, forKey: .date)
        title = try c.decode(String.self, forKey: .title)
        summary = try c.decode(String.self, forKey: .summary)
        durationMin = try c.decode(Int.self, forKey: .durationMin)
        exercises = try c.decodeIfPresent([PlanProposal.ExercisePart].self, forKey: .exercises) ?? []
        preWorkout = try c.decodeIfPresent([PlanProposal.ActivityPart].self, forKey: .preWorkout) ?? []
        cardio = try c.decodeIfPresent([PlanProposal.ActivityPart].self, forKey: .cardio) ?? []
        postWorkout = try c.decodeIfPresent([PlanProposal.ActivityPart].self, forKey: .postWorkout) ?? []
    }
}

/// The catalog as plain values, so validation can run without the journal.
struct CatalogItem: Equatable {
    var key: String
    var name: String
    var movementPattern: String
    var equipment: [String]
    var isPerSide: Bool
    var isBodyweight: Bool
    var kind: ExerciseKind

    init(_ e: Exercise) {
        key = e.key
        name = e.name
        movementPattern = e.movementPattern
        equipment = e.equipment
        isPerSide = e.isPerSide
        isBodyweight = e.isBodyweight
        kind = e.kind
    }

    init(key: String, name: String, movementPattern: String, equipment: [String], isPerSide: Bool = false,
         isBodyweight: Bool = false, kind: ExerciseKind = .strength) {
        self.key = key
        self.name = name
        self.movementPattern = movementPattern
        self.equipment = equipment
        self.isPerSide = isPerSide
        self.isBodyweight = isBodyweight
        self.kind = kind
    }
}

/// The app's check on a proposed plan before the user sees it (onboarding spec,
/// "Validate and propose"): goal format, session count and days, exercises against
/// equipment and restrictions, loads against load steps, and duration against
/// session length. Loads are snapped to the nearest step rather than refused.
struct PlanValidator {
    let catalog: [String: CatalogItem]
    /// The seven days the plan may use, as YYYY-MM-DD.
    let allowedDates: [String]

    struct Result {
        var proposal: PlanProposal
        var errors: [String]
        var isValid: Bool { errors.isEmpty }
    }

    /// Exercises per session by session length: about 4 in 30 min, 5 in 45, 6 in 60.
    static func exerciseCap(minutes: Int) -> Int {
        switch minutes {
        case ..<38: 4
        case ..<53: 5
        case ..<68: 6
        default: 7
        }
    }

    /// Rough minutes for a session: each set takes about 40 s of work plus its rest, plus 5 min to set up.
    /// Pre-workout, cardio and post-workout items add their own time (`activitySeconds`).
    static func estimatedMinutes(_ s: PlanProposal.SessionPart, catalog: [String: CatalogItem] = [:]) -> Int {
        let lifting = s.exercises.reduce(0) { total, e in
            total + (e.warmUp.count * (40 + 45)) + (e.working.count * (40 + max(e.restSeconds, 0)))
        }
        let extras = (s.preWorkout + s.cardio + s.postWorkout).reduce(0) { total, a in
            total + activitySeconds(a, perSide: catalog[a.key]?.isPerSide ?? false)
        }
        return Int((Double(lifting + extras) / 60).rounded()) + 5
    }

    /// One stretch, drill or cardio piece: each round is its time (or 3 s a rep), twice when per side,
    /// with rest between rounds and 15 s to change over.
    static func activitySeconds(_ a: PlanProposal.ActivityPart, perSide: Bool) -> Int {
        let rounds = max(a.rounds, 1)
        let each = (a.seconds ?? (a.reps ?? 0) * 3) * (perSide ? 2 : 1)
        return rounds * each + (rounds - 1) * max(a.restSeconds, 0) + 15
    }

    /// Minutes of cardio a session plans, counting every round.
    static func cardioMinutes(_ s: PlanProposal.SessionPart) -> Int {
        s.cardio.reduce(0) { $0 + max($1.rounds, 1) * ($1.seconds ?? 0) } / 60
    }

    func validate(_ input: PlanProposal) -> Result {
        var p = input
        var errors: [String] = []

        p.aboutYou = p.aboutYou.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.aboutYou.isEmpty { errors.append("about_you is empty.") }

        // Equipment: always body weight, only known words, a step for each loaded kind.
        var items = p.equipment.items.filter { ExerciseCatalogVocabulary.equipment.contains($0) }
        if !items.contains("bodyweight") { items.append("bodyweight") }
        p.equipment.items = items
        p.equipment.steps = p.equipment.steps.filter { $0.stepKg > 0 && $0.stepKg <= 20 }
        if p.equipment.name.trimmingCharacters(in: .whitespaces).isEmpty { p.equipment.name = "Gym" }
        let available = Set(items)

        // Restrictions name catalog exercises.
        for r in p.restrictions where catalog[r.exerciseKey] == nil {
            errors.append("restriction exercise_key \(r.exerciseKey) is not in the catalog.")
        }
        p.restrictions = p.restrictions.filter { catalog[$0.exerciseKey] != nil }
        let restricted = Set(p.restrictions.map(\.exerciseKey))

        // Goal: a statement, exactly one measurable target, a review date.
        errors += validateGoal(&p.goal, available: available, restricted: restricted)

        // Schedule.
        p.schedule.gymDaysPerWeek = min(max(p.schedule.gymDaysPerWeek, 1), 6)
        p.schedule.preferredDays = Array(Set(p.schedule.preferredDays.filter { (1...7).contains($0) })).sorted()
        p.schedule.sessionLengthMin = min(max(p.schedule.sessionLengthMin, 15), 150)
        for i in p.schedule.sports.indices {
            p.schedule.sports[i].days = Array(Set(p.schedule.sports[i].days.filter { (1...7).contains($0) })).sorted()
        }

        // Sessions: the agreed count, on distinct allowed days.
        if p.sessions.count != p.schedule.gymDaysPerWeek {
            errors.append("sessions has \(p.sessions.count) gym sessions but gym_days_per_week is \(p.schedule.gymDaysPerWeek).")
        }
        var seenDates = Set<String>()
        for si in p.sessions.indices {
            var s = p.sessions[si]
            if !allowedDates.contains(s.date) {
                errors.append("Session on \(s.date): date must be one of \(allowedDates.joined(separator: ", ")).")
            }
            if !seenDates.insert(s.date).inserted { errors.append("Session on \(s.date): two sessions on the same day.") }
            errors += validateSession(&s, sessionLengthMin: p.schedule.sessionLengthMin, available: available,
                                      restricted: restricted, steps: p.equipment.steps)
            p.sessions[si] = s
        }
        p.sessions.sort { $0.date < $1.date }
        return Result(proposal: p, errors: errors)
    }

    /// Checks one gym session (exercises, warm-ups, stretches, cardio, length) and tidies its numbers.
    /// Used for the onboarding week and for every week the coach plans after it. `routineLifts` is how
    /// many lifts the routine it is made from has; `weighted` are body weight lifts done with added weight.
    func validateSession(_ s: inout PlanProposal.SessionPart, sessionLengthMin: Int, available: Set<String>,
                         restricted: Set<String>, steps: [PlanProposal.StepPart], routineLifts: Int = 0,
                         weighted: Set<String> = []) -> [String] {
        var errors: [String] = []
        let cap = max(Self.exerciseCap(minutes: sessionLengthMin), routineLifts - 1)
        let label = "Session on \(s.date)"
        if s.title.trimmingCharacters(in: .whitespaces).isEmpty { errors.append("\(label): title is empty.") }
        if s.exercises.isEmpty && s.cardio.isEmpty { errors.append("\(label): no exercises and no cardio.") }
        if s.exercises.count > cap + 1 {
            errors.append("\(label): \(s.exercises.count) exercises is too many for \(sessionLengthMin) minutes (about \(cap)).")
        }
        for ei in s.exercises.indices {
            var e = s.exercises[ei]
            guard let item = catalog[e.key] else {
                errors.append("\(label): exercise key \(e.key) is not in the catalog.")
                continue
            }
            if item.kind != .strength {
                errors.append("\(label): \(e.key) is \(item.kind.rawValue), not strength; put it in \(Self.blockKey(for: item.kind)).")
            }
            if !Set(item.equipment).isSubset(of: available) {
                errors.append("\(label): \(e.key) needs \(item.equipment.joined(separator: ", ")), which the gym doesn't have.")
            }
            if restricted.contains(e.key) { errors.append("\(label): \(e.key) is restricted.") }
            if e.working.isEmpty || e.working.count > 6 { errors.append("\(label): \(e.key) needs 1 to 6 working sets.") }
            if e.warmUp.count > 3 { errors.append("\(label): \(e.key) has more than 3 warm-up sets.") }
            for set in e.warmUp + e.working {
                if let sec = set.seconds {
                    if !(5...600).contains(sec) { errors.append("\(label): \(e.key) has a set of \(sec) seconds; use 5 to 600.") }
                } else if !(1...30).contains(set.reps) {
                    errors.append("\(label): \(e.key) has a set of \(set.reps) reps; use 1 to 30.")
                }
            }
            e.restSeconds = min(max(e.restSeconds, 30), 300)
            let isWeighted = weighted.contains(e.key)
            e.warmUp = e.warmUp.map { snapSet($0, item: item, steps: steps, weighted: isWeighted) }
            e.working = e.working.map { snapSet($0, item: item, steps: steps, weighted: isWeighted) }
            if let top = e.working.map(\.loadKg).max(), e.warmUp.contains(where: { $0.loadKg > top }) {
                errors.append("\(label): \(e.key) has a warm-up set heavier than its working sets.")
            }
            s.exercises[ei] = e
        }
        // The first loaded lift of the session is warmed up with at least one lighter set.
        if let first = s.exercises.first(where: { catalog[$0.key].map { !$0.isBodyweight && $0.kind == .strength } ?? false }),
           first.warmUp.isEmpty {
            errors.append("\(label): \(first.key) is the first loaded lift and needs 1 to 2 warm-up sets.")
        }

        // Pre-workout stretches and mobility, cardio, post-workout stretches.
        if s.preWorkout.count < 2 || s.preWorkout.count > 8 {
            errors.append("\(label): pre_workout needs 2 to 8 stretches or mobility drills.")
        }
        if s.postWorkout.count < 2 || s.postWorkout.count > 8 {
            errors.append("\(label): post_workout needs 2 to 8 stretches.")
        }
        if s.cardio.count > 3 { errors.append("\(label): cardio has more than 3 pieces.") }
        s.preWorkout = s.preWorkout.map {
            validateActivity($0, in: "pre_workout", allowed: [.mobility, .stretch, .cardio], label: label,
                             available: available, restricted: restricted, errors: &errors)
        }
        s.cardio = s.cardio.map {
            validateActivity($0, in: "cardio", allowed: [.cardio], label: label,
                             available: available, restricted: restricted, errors: &errors)
        }
        s.postWorkout = s.postWorkout.map {
            validateActivity($0, in: "post_workout", allowed: [.stretch, .mobility], label: label,
                             available: available, restricted: restricted, errors: &errors)
        }
        if Self.cardioMinutes(s) > sessionLengthMin {
            errors.append("\(label): \(Self.cardioMinutes(s)) minutes of cardio is longer than the session.")
        }

        let estimate = Self.estimatedMinutes(s, catalog: catalog)
        if estimate > Int(Double(sessionLengthMin) * 1.25) + 5 {
            errors.append("\(label): estimated \(estimate) minutes is longer than the agreed \(sessionLengthMin).")
        }
        s.durationMin = sessionLengthMin
        return errors
    }

    private func validateGoal(_ g: inout PlanProposal.GoalPart, available: Set<String>, restricted: Set<String>) -> [String] {
        var errors: [String] = []
        g.statement = g.statement.trimmingCharacters(in: .whitespacesAndNewlines)
        if g.statement.isEmpty { errors.append("goal.statement is empty.") }
        if !(2...26).contains(g.reviewWeeks) {
            g.reviewWeeks = 8
        }
        switch GoalKind(rawValue: g.kind) {
        case .lift:
            guard let key = g.exerciseKey, let item = catalog[key] else {
                errors.append("goal.exercise_key must be a catalog key for a lift goal.")
                break
            }
            if !Set(item.equipment).isSubset(of: available) { errors.append("goal lift \(key) needs equipment the gym doesn't have.") }
            if restricted.contains(key) { errors.append("goal lift \(key) is restricted.") }
            guard let reps = g.targetReps, (1...30).contains(reps) else {
                errors.append("goal.target_reps must be 1 to 30 for a lift goal.")
                break
            }
            if item.isBodyweight {
                g.targetLoadKg = 0
            } else if let load = g.targetLoadKg, load > 0, load <= 500 {
                g.targetLoadKg = load
            } else {
                errors.append("goal.target_load_kg must be above 0 for a loaded lift.")
            }
            g.bodyMetric = nil; g.targetChange = nil; g.weeksInARow = nil
        case .body:
            if g.bodyMetric != "body_mass" && g.bodyMetric != "body_fat" {
                errors.append("goal.body_metric must be body_mass or body_fat for a body goal.")
            }
            if (g.targetChange ?? 0) == 0 { errors.append("goal.target_change must be non-zero for a body goal.") }
            g.exerciseKey = nil; g.targetLoadKg = nil; g.targetReps = nil; g.weeksInARow = nil
        case .consistency:
            guard let w = g.weeksInARow, (1...52).contains(w) else {
                errors.append("goal.weeks_in_a_row must be 1 to 52 for a consistency goal.")
                break
            }
            g.exerciseKey = nil; g.targetLoadKg = nil; g.targetReps = nil; g.bodyMetric = nil; g.targetChange = nil
        case nil:
            errors.append("goal.kind must be lift, body or consistency.")
        }
        return errors
    }

    static func blockKey(for kind: ExerciseKind) -> String {
        switch kind {
        case .strength: "exercises"
        case .mobility: "pre_workout"
        case .stretch: "post_workout"
        case .cardio: "cardio"
        }
    }

    /// Checks one stretch, drill or cardio piece and tidies its numbers.
    private func validateActivity(
        _ input: PlanProposal.ActivityPart, in block: String, allowed: Set<ExerciseKind>, label: String,
        available: Set<String>, restricted: Set<String>, errors: inout [String]
    ) -> PlanProposal.ActivityPart {
        var a = input
        guard let item = catalog[a.key] else {
            errors.append("\(label): \(block) key \(a.key) is not in the catalog.")
            return a
        }
        // Easy body weight moves (squats, band pull-aparts) are a normal warm-up.
        let easyMove = block == "pre_workout" && item.kind == .strength && item.isBodyweight
        if !allowed.contains(item.kind) && !easyMove {
            errors.append("\(label): \(a.key) is \(item.kind.rawValue) and can't go in \(block); use \(Self.blockKey(for: item.kind)).")
        }
        if !Set(item.equipment).isSubset(of: available) {
            errors.append("\(label): \(a.key) needs \(item.equipment.joined(separator: ", ")), which the gym doesn't have.")
        }
        if restricted.contains(a.key) { errors.append("\(label): \(a.key) is restricted.") }
        if !(1...12).contains(a.rounds) { errors.append("\(label): \(a.key) needs 1 to 12 rounds.") }
        // Exactly one of reps and seconds. Cardio and static stretches are timed.
        if let r = a.reps, r <= 0 { a.reps = nil }
        if let sec = a.seconds, sec <= 0 { a.seconds = nil }
        switch (a.reps, a.seconds) {
        case (nil, nil), (.some, .some):
            errors.append("\(label): \(a.key) needs either reps or seconds, not both.")
        case (.some(let r), nil):
            if item.kind == .cardio || item.kind == .stretch {
                errors.append("\(label): \(a.key) is \(item.kind.rawValue); give seconds, not reps.")
            } else if r > 50 {
                errors.append("\(label): \(a.key) has \(r) reps; use 1 to 50.")
            }
        case (nil, .some(let sec)):
            let range = item.kind == .cardio ? 10...3600 : item.kind == .stretch ? 15...180 : 10...300
            if !range.contains(sec) {
                errors.append("\(label): \(a.key) has \(sec) seconds; use \(range.lowerBound) to \(range.upperBound).")
            }
        }
        a.restSeconds = min(max(a.restSeconds, 0), 300)
        a.note = String(a.note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        return a
    }

    /// Snaps a load to the equipment's step. Body weight is 0 unless it is done with added weight.
    private func snapSet(_ set: PlanProposal.SetPart, item: CatalogItem, steps: [PlanProposal.StepPart],
                         weighted: Bool) -> PlanProposal.SetPart {
        var out = set
        if set.seconds != nil { out.loadKg = 0; out.reps = 0; return out }
        let step = steps.first { item.equipment.contains($0.equipment) }?.stepKg ?? 2.5
        if item.isBodyweight {
            out.loadKg = weighted ? (max(set.loadKg, 0) / step).rounded() * step : 0
            return out
        }
        let snapped = (max(set.loadKg, 0) / step).rounded() * step
        out.loadKg = max((snapped * 100).rounded() / 100, step)
        return out
    }
}
