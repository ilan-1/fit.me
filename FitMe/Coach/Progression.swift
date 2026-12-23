import Foundation

/// The next target for a strength exercise, from its recent history, with the reason and the
/// evidence behind it. Pure and deterministic: the same history always gives the same answer,
/// so every load decision has a testable baseline the coach starts from (step 4 lets the model
/// follow it or override it with a reason).
///
/// Rules (kept in sync with the coach prompt and, from step 5, the skill files):
/// - Double progression with RIR: when every working set hit its target with 2 or more reps in
///   reserve, go up. Fixed reps add the smallest load step; when one step is a big jump (over
///   7.5% of the load, common with dumbbells) reps go up first, to target + 2, then the load.
/// - 4 or more reps in reserve on every set: the weight was too light, go up two steps (up to 10%).
/// - Targets hit at 0-1 RIR: repeat the load and own it before adding more.
/// - One short session: repeat. A big shortfall (a quarter of the reps or more): one step down.
///   Two short sessions in a row at this load: drop about 10%. Four or more: a deload.
/// - A break of 3 weeks or more: about 10% lighter to come back. Two missed sessions of this
///   exercise since it was last done: no increase.
/// - Readiness: one recovery flag (short sleep, resting HR up, low HRV) or a hard activity in
///   yesterday or today before lower-body work holds any increase; two or more flags also
///   take a working set off.
/// - Pain: an active pain restriction on the exercise means no increase, ever.
enum Progression {
    /// Matches the reason codes of the plan (step 4 stores them on ChangeRecord).
    enum Code: String, Codable, CaseIterable {
        case start, progress, `repeat`, reduce, deload, recovery, avoidDiscomfort = "avoid_discomfort"
    }

    enum Direction: String, Codable { case up, same, down }

    struct SetResult: Equatable {
        var loadKg: Double
        var targetReps: Int
        /// nil when the set wasn't done.
        var reps: Int?
        var rir: Int?

        var hit: Bool { (reps ?? 0) >= targetReps }
    }

    /// One time the exercise was trained: its working sets.
    struct Exposure: Equatable {
        var date: Date
        /// Evidence ref, the same format the coach's tools use (h:<key>:<yyyy-MM-dd>).
        var ref: String
        var sets: [SetResult]

        var done: [SetResult] { sets.filter { $0.reps != nil } }
        /// Every planned working set done at or above its target reps.
        var allHit: Bool { !sets.isEmpty && sets.allSatisfy(\.hit) }
        /// The heaviest working load (what "this load" means).
        var load: Double { sets.map(\.loadKg).max() ?? 0 }
        var targetReps: Int { sets.map(\.targetReps).max() ?? 0 }
        var minReps: Int { done.compactMap(\.reps).min() ?? 0 }
        /// Lowest RIR logged, or nil if none was.
        var minRIR: Int? { sets.compactMap(\.rir).min() }
        var shortfall: Double {
            let target = sets.reduce(0) { $0 + $1.targetReps }
            let got = sets.reduce(0) { $0 + min($1.reps ?? 0, $1.targetReps) }
            return target > 0 ? Double(target - got) / Double(target) : 0
        }
    }

    struct Planned: Equatable {
        var loadKg: Double
        var reps: Int
        var sets: Int
    }

    struct Context: Equatable {
        var exerciseKey: String
        var exerciseName: String
        var stepKg: Double = 2.5
        var isBodyweight = false
        var isLowerBody = false
        /// The upcoming entry's own targets, when there is one.
        var planned: Planned?
        var now: Date = AppClock.now
        var recoveryFlags: [Metrics.RecoveryFlag] = []
        /// Evidence ref for the recovery data (r:<date>).
        var recoveryRef: String?
        /// A hard activity in the last 36 hours ("Run, 50 min, effort 8"), with its ref.
        var recentHardActivity: String?
        var recentHardActivityRef: String?
        /// Sessions with this exercise that were missed since it was last done.
        var missedSince = 0
        var painRestriction = false
    }

    struct Suggestion: Equatable {
        var loadKg: Double
        var reps: Int
        var sets: Int
        var code: Code
        var direction: Direction
        /// One plain sentence: what changes and why.
        var text: String
        var evidence: [String]
        /// The rule applied, for example progressive-overload/double-progression.
        var principle: String

        /// "80 kg × 5" or "12 reps" for bodyweight, with the set count.
        var target: String { "\(sets) × \(Load.set(loadKg, reps))" }
    }

    static let bigStepFraction = 0.075
    static let maxJumpFraction = 0.10
    static let breakDays = 21
    static let bodyweightRepCap = 20

    /// `history`: newest first. Timed or empty exposures should be left out by the caller.
    static func next(history raw: [Exposure], context c: Context) -> Suggestion {
        let history = raw.filter { !$0.sets.isEmpty }
        let plannedSets = c.planned?.sets ?? history.first?.sets.count ?? 3

        guard let last = history.first else {
            let p = c.planned ?? Planned(loadKg: 0, reps: 8, sets: 3)
            return Suggestion(loadKg: p.loadKg, reps: p.reps, sets: p.sets, code: .start, direction: .same,
                              text: "First time logging this one: use the planned target and note your reps in reserve.",
                              evidence: [], principle: "autoregulation/first-exposure")
        }

        // With added weight, a body weight exercise progresses like any loaded lift.
        let isUnloaded = c.isBodyweight && last.load == 0
        let baseReps = c.planned?.reps ?? baseTarget(history)
        var evidence = [last.ref]
        let lastLine = describe(last)

        // Pain beats everything: hold, never add.
        if c.painRestriction {
            let load = min(last.load, c.planned?.loadKg ?? last.load)
            return Suggestion(loadKg: load, reps: baseReps, sets: plannedSets, code: .avoidDiscomfort, direction: load < last.load ? .down : .same,
                              text: "You reported pain here, so no increase until it's pain-free.",
                              evidence: evidence, principle: "safety/no-progression-with-pain")
        }

        // Back after a break: come in lighter.
        let days = JournalCalendar.calendar.dateComponents([.day], from: last.date, to: c.now).day ?? 0
        if days >= breakDays {
            let load = isUnloaded ? 0 : roundDown(last.load * 0.9, step: c.stepKg, below: last.load)
            let reps = isUnloaded ? max(1, Int(Double(last.minReps) * 0.8)) : baseReps
            return Suggestion(loadKg: load, reps: reps, sets: plannedSets, code: .reduce, direction: .down,
                              text: "It's been \(days / 7) weeks since you last did this, so come back about 10% lighter.",
                              evidence: evidence, principle: "detraining/return-after-break")
        }

        // Misses: how many sessions in a row fell short at this load or heavier.
        let misses = consecutiveMisses(history)
        if misses >= 4 {
            let load = isUnloaded ? 0 : roundDown(last.load * 0.85, step: c.stepKg, below: last.load)
            evidence = history.prefix(misses).map(\.ref)
            return Suggestion(loadKg: load, reps: baseReps, sets: max(2, plannedSets - 1), code: .deload, direction: .down,
                              text: "\(misses) sessions in a row short of target: take a lighter deload session, then build back up.",
                              evidence: evidence, principle: "progressive-overload/deload-after-repeated-misses")
        }
        if misses >= 2 {
            evidence = history.prefix(misses).map(\.ref)
            if isUnloaded {
                return Suggestion(loadKg: 0, reps: max(1, baseReps - 2), sets: plannedSets, code: .reduce, direction: .down,
                                  text: "Short of target twice in a row, so aim 2 reps lower and build back up.",
                                  evidence: evidence, principle: "progressive-overload/reset-after-two-misses")
            }
            let load = roundDown(last.load * 0.9, step: c.stepKg, below: last.load)
            return Suggestion(loadKg: load, reps: baseReps, sets: plannedSets, code: .reduce, direction: .down,
                              text: "Short of target \(misses) sessions in a row at \(Load.kg(last.load)), so drop about 10% and build back up.",
                              evidence: evidence, principle: "progressive-overload/reset-after-two-misses")
        }
        if misses == 1 {
            if last.shortfall >= 0.25 && !isUnloaded {
                let load = max(0, last.load - c.stepKg)
                return Suggestion(loadKg: load, reps: baseReps, sets: plannedSets, code: .reduce, direction: .down,
                                  text: "Last time fell well short (\(lastLine)), so go one step lighter.",
                                  evidence: evidence, principle: "autoregulation/large-shortfall")
            }
            return Suggestion(loadKg: last.load, reps: baseReps, sets: plannedSets, code: .repeat, direction: .same,
                              text: "Last time was a little short (\(lastLine)), so repeat the weight and get every rep.",
                              evidence: evidence, principle: "progressive-overload/repeat-after-miss")
        }

        // Every set hit. Decide how much room there was.
        var proposed = increase(last, history: history, baseReps: baseReps, context: c)

        // Holds: readiness and missed sessions cancel an increase, they never cut a repeat.
        if proposed.direction == .up {
            var holds: [String] = []
            if c.missedSince >= 2 {
                holds.append("you've missed \(c.missedSince) sessions with it since")
            }
            if !c.recoveryFlags.isEmpty {
                holds.append(c.recoveryFlags.map { $0.label.lowercased() }.joined(separator: " and "))
                if let r = c.recoveryRef { evidence.append(r) }
            }
            if c.isLowerBody, let hard = c.recentHardActivity {
                holds.append("a hard \(hard.lowercased()) yesterday or today")
                if let r = c.recentHardActivityRef { evidence.append(r) }
            }
            if !holds.isEmpty {
                let fewer = c.recoveryFlags.count >= 2
                let code: Code = c.missedSince >= 2 && c.recoveryFlags.isEmpty && c.recentHardActivity == nil ? .repeat : .recovery
                return Suggestion(loadKg: last.load, reps: last.targetReps, sets: fewer ? max(2, plannedSets - 1) : plannedSets,
                                  code: code, direction: fewer ? .down : .same,
                                  text: "You'd be ready to go up (\(lastLine)), but \(holds.joined(separator: ", ")), so repeat\(fewer ? " with one set fewer" : "") today.",
                                  evidence: evidence, principle: code == .recovery ? "recovery/readiness-hold" : "consistency/rebuild-before-adding")
            }
        }
        proposed.evidence = evidence
        return proposed
    }

    // MARK: Pieces

    private static func increase(_ last: Exposure, history: [Exposure], baseReps: Int, context c: Context) -> Suggestion {
        let sets = c.planned?.sets ?? last.sets.count
        let line = describe(last)
        guard let rir = last.minRIR else {
            // Hit without RIR logged: the standard single step, and ask for RIR next time.
            return step(last, baseReps: baseReps, sets: sets, steps: 1, context: c,
                        why: "All sets hit (\(line)). Log reps in reserve so the next jump fits.",
                        principle: "progressive-overload/double-progression")
        }
        if rir <= 1 {
            return Suggestion(loadKg: last.load, reps: last.targetReps, sets: sets, code: .repeat, direction: .same,
                              text: "You hit it, but with \(rir == 0 ? "nothing" : "1 rep") left (\(line)). Repeat and own it before adding more.",
                              evidence: [], principle: "autoregulation/rir-target")
        }
        let steps = rir >= 4 ? 2 : 1
        let why = rir >= 4 ? "Every set had \(rir)+ reps in reserve (\(line)), so take a bigger jump."
                           : "All sets hit with \(rir)+ reps in reserve (\(line))."
        return step(last, baseReps: baseReps, sets: sets, steps: steps, context: c, why: why,
                    principle: rir >= 4 ? "autoregulation/rir-gap" : "progressive-overload/double-progression")
    }

    /// Add load, or reps first when one load step is a big jump.
    private static func step(_ last: Exposure, baseReps: Int, sets: Int, steps: Int, context c: Context,
                             why: String, principle: String) -> Suggestion {
        if last.load == 0 {
            let reps = min(bodyweightRepCap, last.minReps + steps)
            if reps <= last.minReps {
                return Suggestion(loadKg: 0, reps: reps, sets: sets, code: .repeat, direction: .same,
                                  text: "\(why) You're at \(bodyweightRepCap) reps: time for a harder variation.",
                                  evidence: [], principle: "progressive-overload/bodyweight-rep-cap")
            }
            return Suggestion(loadKg: 0, reps: reps, sets: sets, code: .progress, direction: .up,
                              text: "\(why) Add \(reps - last.minReps == 1 ? "a rep" : "\(reps - last.minReps) reps") per set.",
                              evidence: [], principle: "progressive-overload/bodyweight-reps")
        }
        let bigStep = c.stepKg / last.load > bigStepFraction
        let topReps = baseReps + 2
        if bigStep && baseReps >= 6 && last.minReps < topReps {
            let reps = min(topReps, last.minReps + 1)
            return Suggestion(loadKg: last.load, reps: reps, sets: sets, code: .progress, direction: .up,
                              text: "\(why) One \(Load.kg(c.stepKg)) step is a big jump at this weight, so add a rep first (aim for \(topReps) before going heavier).",
                              evidence: [], principle: "progressive-overload/double-progression")
        }
        var add = c.stepKg * Double(steps)
        while steps > 1 && add > c.stepKg && add / last.load > maxJumpFraction { add -= c.stepKg }
        let load = last.load + add
        // A heavier weight goes back to the base reps (the bottom of the double-progression range).
        let reps = baseReps
        return Suggestion(loadKg: load, reps: reps, sets: sets, code: .progress, direction: .up,
                          text: "\(why) Up \(Load.kg(add)) to \(Load.kg(load)).",
                          evidence: [], principle: principle)
    }

    /// Sessions in a row, newest first, that fell short at the newest load or heavier.
    static func consecutiveMisses(_ history: [Exposure]) -> Int {
        guard let newest = history.first else { return 0 }
        var n = 0
        for e in history {
            guard !e.allHit, e.load >= newest.load - 0.01 else { break }
            n += 1
        }
        return n
    }

    /// The usual target reps when there's no upcoming plan: the most common recent target.
    static func baseTarget(_ history: [Exposure]) -> Int {
        let targets = history.prefix(4).map(\.targetReps)
        let counts = Dictionary(targets.map { ($0, 1) }, uniquingKeysWith: +)
        return counts.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key ?? 8
    }

    /// Rounds down to a whole number of steps, always at least one step under `below`.
    static func roundDown(_ value: Double, step: Double, below: Double) -> Double {
        guard step > 0 else { return value }
        let rounded = (value / step).rounded(.down) * step
        return max(0, min(rounded, below - step))
    }

    /// "77.5 kg × 5, 5, 5 at RIR 2"
    static func describe(_ e: Exposure) -> String {
        let reps = e.sets.map { $0.reps.map(String.init) ?? "–" }.joined(separator: ", ")
        var s = e.load == 0 ? "\(reps) reps" : "\(Load.kg(e.load)) × \(reps)"
        if let rir = e.minRIR { s += " at RIR \(rir)" }
        return s
    }
}
