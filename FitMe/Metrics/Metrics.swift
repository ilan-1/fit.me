import Foundation

/// Computed metrics. Pure functions over plain values so they are easy to test
/// and can be recomputed after any journal change. Warm-ups and skipped sets
/// never count. The coach receives the results; the model never does arithmetic.
enum Metrics {

    /// A done set, flattened out of the journal.
    struct SetSample: Hashable {
        var exerciseKey: String
        var date: Date
        var setType: SetType
        var status: SetStatus
        var loadKg: Double
        var reps: Int
        var isPerSide: Bool
        var isBodyweight: Bool

        var counts: Bool { setType == .working && status == .done }
    }

    // MARK: Estimated 1-rep max

    /// Epley: load × (1 + reps / 30). Only sets of 1–12 reps give an estimate.
    static func epley(loadKg: Double, reps: Int) -> Double? {
        guard reps > 0, reps <= 12, loadKg > 0 else { return nil }
        return loadKg * (1 + Double(reps) / 30)
    }

    // MARK: Volume

    struct Volume: Equatable {
        var kg: Double = 0
        /// Sets without a load count reps only. Added weight on a bodyweight exercise counts in kg.
        var bodyweightReps: Int = 0
    }

    /// Sum of load × reps over working sets that are done. One-arm exercises count both sides.
    static func volume(_ sets: [SetSample]) -> Volume {
        sets.filter(\.counts).reduce(into: Volume()) { total, s in
            if s.loadKg == 0 {
                total.bodyweightReps += s.reps * (s.isPerSide ? 2 : 1)
            } else {
                total.kg += s.loadKg * Double(s.reps) * (s.isPerSide ? 2 : 1)
            }
        }
    }

    // MARK: Personal records

    struct Record: Equatable {
        var exerciseKey: String
        var date: Date
        var loadKg: Double
        var reps: Int
        /// e1RM in kg, or reps for a set without a load.
        var value: Double
        /// The load is added to body weight, so `value` ranks sets but isn't a true 1-rep max.
        var isBodyweight = false
    }

    /// Score used for records: e1RM, or reps without a load. Added weight on a bodyweight exercise is
    /// scored like a load, at any number of reps. Compare sets with `ranks`: reps and kg don't mix.
    static func score(_ s: SetSample) -> Double? {
        if s.loadKg == 0 { return Double(s.reps) }
        if s.isBodyweight { return s.reps > 0 ? s.loadKg * (1 + Double(s.reps) / 30) : nil }
        return epley(loadKg: s.loadKg, reps: s.reps)
    }

    /// Whether set `a` is better than `b`: a loaded set beats one without a load, then the score decides.
    static func ranks(_ a: SetSample, above b: SetSample) -> Bool {
        if (a.loadKg > 0) != (b.loadKg > 0) { return a.loadKg > 0 }
        return (score(a) ?? 0) > (score(b) ?? 0)
    }

    /// Best set per exercise across all history.
    static func bests(_ sets: [SetSample]) -> [String: Record] {
        var best: [String: SetSample] = [:]
        for s in sets where s.counts && score(s) != nil {
            if best[s.exerciseKey].map({ ranks(s, above: $0) }) ?? true { best[s.exerciseKey] = s }
        }
        return best.mapValues {
            Record(exerciseKey: $0.exerciseKey, date: $0.date, loadKg: $0.loadKg, reps: $0.reps, value: score($0) ?? 0,
                   isBodyweight: $0.isBodyweight)
        }
    }

    /// Sets in `new` that beat the best from `history` (the set before this session).
    /// Returns the best new record per exercise. On a bodyweight exercise, most reps without added weight
    /// is still a record after training it with weight.
    static func newRecords(history: [SetSample], new: [SetSample]) -> [Record] {
        func beaten(_ history: [SetSample], _ new: [SetSample]) -> [String: Record] {
            let previous = bests(history)
            return bests(new).filter { key, rec in
                guard let prev = previous[key] else { return false } // first time is not a record
                if (rec.loadKg > 0) != (prev.loadKg > 0) { return rec.loadKg > 0 }
                return rec.value > prev.value + 0.05
            }
        }
        let unloaded: (SetSample) -> Bool = { $0.isBodyweight && $0.loadKg == 0 }
        return beaten(history, new)
            .merging(beaten(history.filter(unloaded), new.filter(unloaded))) { best, _ in best }
            .values.sorted { $0.exerciseKey < $1.exerciseKey }
    }

    // MARK: Goal progress

    /// Best reps achieved at (or above) the goal's load, capped at the target reps.
    static func goalProgress(_ sets: [SetSample], exerciseKey: String, targetLoadKg: Double, targetReps: Int) -> Int {
        let best = sets
            .filter { $0.counts && $0.exerciseKey == exerciseKey && $0.loadKg >= targetLoadKg }
            .map(\.reps)
            .max() ?? 0
        return min(best, targetReps)
    }

    // MARK: Muscles

    /// Working sets done per muscle. `muscle` gives an exercise's main muscle, or nil for one that
    /// isn't strength work (stretches, cardio), which doesn't count.
    static func setsByMuscle(_ sets: [SetSample], muscle: (String) -> MuscleGroup?) -> [MuscleGroup: Int] {
        sets.filter(\.counts).reduce(into: [:]) { out, s in
            if let m = muscle(s.exerciseKey) { out[m, default: 0] += 1 }
        }
    }

    /// The weekly sets per muscle that most lifters grow on (about 10 to 20).
    static let muscleSetBand = 10...20

    /// Best estimated 1-rep max per week for one exercise, oldest first.
    static func e1RMTrend(_ sets: [SetSample], exerciseKey: String, calendar: Calendar) -> [(week: Date, kg: Double)] {
        var best: [Date: Double] = [:]
        for s in sets where s.counts && s.exerciseKey == exerciseKey {
            guard let e = epley(loadKg: s.loadKg, reps: s.reps) else { continue }
            let week = calendar.dateInterval(of: .weekOfYear, for: s.date)?.start ?? s.date
            best[week] = max(best[week] ?? 0, e)
        }
        return best.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    // MARK: Adherence

    /// Done working sets ÷ planned working sets.
    static func adherence(_ sets: [SetSample]) -> Double? {
        let planned = sets.filter { $0.setType == .working }
        guard !planned.isEmpty else { return nil }
        return Double(planned.filter { $0.status == .done }.count) / Double(planned.count)
    }

    // MARK: Weekly load

    struct LoadSample {
        var date: Date
        var minutes: Int
        var effort: Int
    }

    struct WeeklyLoad: Equatable {
        var last7Days: Double
        /// Average weekly load over the 28 days before today.
        var weeklyAverage28: Double
        var ratio: Double? { weeklyAverage28 > 0 ? last7Days / weeklyAverage28 : nil }
    }

    /// Minutes × effort for gym sessions and other activities.
    static func weeklyLoad(_ samples: [LoadSample], now: Date, calendar: Calendar = .current) -> WeeklyLoad {
        let today = calendar.startOfDay(for: now)
        let start7 = calendar.date(byAdding: .day, value: -6, to: today)!
        let start28 = calendar.date(byAdding: .day, value: -27, to: today)!
        func sum(from: Date) -> Double {
            samples
                .filter { $0.date >= from && $0.date <= now }
                .reduce(0) { $0 + Double($1.minutes * $1.effort) }
        }
        return WeeklyLoad(last7Days: sum(from: start7), weeklyAverage28: sum(from: start28) / 4)
    }

    // MARK: Streak

    /// Consecutive weeks where sessions done reached the weekly target.
    /// `sessionsDonePerWeek` is ordered oldest to newest and ends with the current week.
    /// The current week extends the streak once it counts, and never breaks it while in progress.
    static func streak(sessionsDonePerWeek: [Int], weeklyTarget: Int) -> Int {
        streak(sessionsDonePerWeek: sessionsDonePerWeek, weeklyTargets: sessionsDonePerWeek.map { _ in weeklyTarget })
    }

    /// The same, with the target each week had.
    static func streak(sessionsDonePerWeek: [Int], weeklyTargets: [Int]) -> Int {
        let met = zip(sessionsDonePerWeek, weeklyTargets).map { done, target in target > 0 && done >= target }
        guard let current = met.last else { return 0 }
        return (current ? 1 : 0) + met.dropLast().reversed().prefix { $0 }.count
    }

    // MARK: Recovery flags

    enum RecoveryFlag: String, CaseIterable {
        case shortSleep
        case highRestingHeartRate
        case lowHRV

        var label: String {
            switch self {
            case .shortSleep: "Under 6 hours of sleep"
            case .highRestingHeartRate: "Resting heart rate up"
            case .lowHRV: "HRV below your normal"
            }
        }
    }

    /// HRV counts as "clearly below" baseline under this fraction of it. Tunable.
    static let hrvLowFraction = 0.85

    /// Flags computed on the phone. Missing signals are unknown, never normal, so they raise no flag.
    static func recoveryFlags(
        sleepHours: Double?,
        restingHR: Double?,
        restingHRBaseline: Double?,
        hrv: Double?,
        hrvBaseline: Double?
    ) -> [RecoveryFlag] {
        var flags: [RecoveryFlag] = []
        if let sleep = sleepHours, sleep < 6 { flags.append(.shortSleep) }
        if let rhr = restingHR, let base = restingHRBaseline, rhr - base >= 5 { flags.append(.highRestingHeartRate) }
        if let h = hrv, let base = hrvBaseline, base > 0, h < base * hrvLowFraction { flags.append(.lowHRV) }
        return flags
    }
}
