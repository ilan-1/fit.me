import Foundation
import SwiftData

/// A goal's roadmap: the metric the goal is measured by, where it is now, the 4, 8 and 12 week
/// checkpoints and whether the user is on track. All numbers are computed here, never by the model.
@MainActor
struct GoalRoadmap {
    let context: ModelContext
    var now: Date = AppClock.now
    var health: RecoverySnapshot?

    private var cal: Calendar { JournalCalendar.calendar }
    private var journal: Journal { Journal(context: context, now: { now }) }
    private var today: Date { cal.startOfDay(for: now) }

    static let weeks = [4, 8, 12]

    // MARK: Metric

    /// How a goal is measured.
    struct Metric: Equatable {
        var key: String
        var unit: String
        var label: String
        /// +1 when the goal means going up (e1RM, sessions), -1 when down (losing weight).
        var direction: Double
        /// Rounding for targets.
        var step: Double
    }

    func metric(for g: Goal) -> Metric {
        switch g.kindRaw {
        case GoalKind.body.rawValue:
            let fat = g.bodyMetric == "body_fat"
            let down = (g.targetChange ?? -1) < 0
            return Metric(key: fat ? "body_fat_pct" : "body_mass_kg", unit: fat ? "%" : "kg",
                          label: fat ? "Body fat" : "Body weight", direction: down ? -1 : 1, step: fat ? 0.1 : 0.1)
        case GoalKind.consistency.rawValue:
            return Metric(key: "sessions_per_week", unit: "sessions a week", label: "Sessions a week", direction: 1, step: 0.5)
        default:
            let name = g.exerciseKey.flatMap { journal.exercise(key: $0)?.name } ?? "Lift"
            return Metric(key: "e1rm_kg", unit: "kg", label: "\(name) e1RM", direction: 1, step: 0.5)
        }
    }

    /// The metric's current value and the ref of the data it came from.
    func current(for g: Goal) -> (value: Double, ref: String)? {
        switch metric(for: g).key {
        case "e1rm_kg":
            guard let key = g.exerciseKey else { return nil }
            return bestE1RM(key, from: cal.date(byAdding: .day, value: -28, to: today)!, to: now)
                ?? bestE1RM(key, from: .distantPast, to: now)
        case "body_mass_kg":
            // Apple Health first, else what the user logged in fit.me (or the profile weight).
            return (health?.bodyMassKg ?? journal.latestBody(fat: false)).map { ($0, "r:" + JournalCalendar.ymd.string(from: today)) }
        case "body_fat_pct":
            return (health?.bodyFatPercent ?? journal.latestBody(fat: true)).map { ($0, "r:" + JournalCalendar.ymd.string(from: today)) }
        default:
            let start = cal.date(byAdding: .day, value: -28, to: today)!
            let done = journal.sessions(from: start, to: today).filter { $0.kind == .gym && $0.status.isFinished && !$0.isHidden }
            return ((Double(done.count) / 4 * 2).rounded() / 2, "c:4w")
        }
    }

    /// The goal's end value: e1RM of the target set, body value after the change, or the schedule.
    func finalTarget(for g: Goal, baseline: Double?) -> Double? {
        switch metric(for: g).key {
        case "e1rm_kg":
            guard let load = g.targetLoadKg, let reps = g.targetReps else { return nil }
            return Metrics.epley(loadKg: load, reps: reps).map { ($0 * 2).rounded() / 2 }
        case "body_mass_kg", "body_fat_pct":
            guard let change = g.targetChange, let baseline else { return nil }
            return ((baseline + change) * 10).rounded() / 10
        default:
            return Double(journal.schedule()?.gymDaysPerWeek ?? 3)
        }
    }

    private func bestE1RM(_ key: String, from: Date, to: Date) -> (value: Double, ref: String)? {
        let sessions = journal.allSessions().filter { $0.kind == .gym && $0.status.isFinished && !$0.isHidden && $0.date >= from && $0.date <= to }
        var best: (Double, String)?
        for s in sessions {
            for sample in s.samples where sample.exerciseKey == key && sample.counts {
                guard let e = Metrics.epley(loadKg: sample.loadKg, reps: sample.reps) else { continue }
                if e > (best?.0 ?? 0) { best = (e, "h:\(key):\(JournalCalendar.ymd.string(from: s.date))") }
            }
        }
        return best.map { (($0.0 * 10).rounded() / 10, $0.1) }
    }

    // MARK: Checkpoints

    func checkpoints(for g: Goal) -> [GoalCheckpoint] {
        let id = g.id
        let d = FetchDescriptor<GoalCheckpoint>(predicate: #Predicate { $0.goalID == id && $0.statusRaw == "active" },
                                                sortBy: [SortDescriptor(\.week)])
        return (try? context.fetch(d)) ?? []
    }

    enum Status: String {
        case onTrack = "on_track", ahead, behind, met, missed, upcoming
        var label: String {
            switch self {
            case .onTrack: "On track"
            case .ahead: "Ahead"
            case .behind: "Behind"
            case .met: "Met"
            case .missed: "Missed"
            case .upcoming: "Upcoming"
            }
        }
    }

    /// Where the user should be today on the line from the last set point to the next checkpoint,
    /// and whether they're ahead, on track or behind it.
    func status(of g: Goal) -> (next: GoalCheckpoint, expected: Double, status: Status)? {
        let m = metric(for: g)
        guard let current = current(for: g)?.value,
              let next = checkpoints(for: g).first(where: { cal.startOfDay(for: $0.dueDate) >= today }) else { return nil }
        let span = max(1, next.dueDate.timeIntervalSince(next.setAt))
        let done = min(1, max(0, now.timeIntervalSince(next.setAt) / span))
        let expected = next.fromValue + (next.target - next.fromValue) * done
        let tolerance = m.key == "sessions_per_week" ? 0.25 : max(m.step, abs(expected) * 0.015)
        let diff = (current - expected) * m.direction
        let status: Status = diff > tolerance ? .ahead : diff < -tolerance ? .behind : .onTrack
        return (next, (expected * 10).rounded() / 10, status)
    }

    /// Past checkpoints: met or missed.
    func outcome(_ c: GoalCheckpoint, goal g: Goal) -> Status {
        guard cal.startOfDay(for: c.dueDate) < today else { return .upcoming }
        let m = metric(for: g)
        guard let value = current(for: g)?.value else { return .upcoming }
        return (value - c.target) * m.direction >= -m.step ? .met : .missed
    }

    // MARK: Rate limits

    enum Experience: String { case novice, intermediate, advanced }

    func experience() -> Experience {
        let text = ((try? context.fetch(FetchDescriptor<Profile>()))?.first?.experienceLevel ?? "").lowercased()
        if text.contains("new") || text.contains("under 6") || text.contains("beginner") { return .novice }
        if text.contains("2+") || text.contains("more than 2") || text.contains("years") && !text.contains("to 2") { return .advanced }
        return .intermediate
    }

    /// Largest believable change a week, as a fraction of the current value (sessions: absolute).
    func maxWeeklyChange(_ m: Metric) -> Double {
        switch m.key {
        case "e1rm_kg":
            switch experience() {
            case .novice: return 0.015
            case .intermediate: return 0.0075
            case .advanced: return 0.004
            }
        case "body_mass_kg": return m.direction < 0 ? 0.01 : 0.005
        case "body_fat_pct": return 0.5   // percentage points a week
        default: return 0.25              // sessions a week, per week
        }
    }

    func snap(_ v: Double, _ m: Metric) -> Double { (v / m.step).rounded() * m.step }

    /// Checks proposed targets for one goal: weeks 4/8/12, in the goal's direction, monotonic,
    /// within the weekly limit from now, and not past the goal's end value. Returns a reason to
    /// reject, or nil.
    func problem(week: Int, target: Double, previous: Double?, current: Double, final: Double?, m: Metric, weeksLeft: Double) -> String? {
        guard Self.weeks.contains(week) else { return "week must be 4, 8 or 12." }
        if (target - current) * m.direction < -m.step {
            return "\(m.label) at week \(week) (\(Self.format(target, m))) goes the wrong way from now (\(Self.format(current, m)))."
        }
        if let previous, (target - previous) * m.direction < -0.001 {
            return "Week \(week) must not be behind the earlier checkpoint (\(Self.format(previous, m)))."
        }
        let change = abs(target - current)
        let limit = maxWeeklyChange(m)
        let perWeek = change / max(1, weeksLeft)
        let allowed = (m.key == "e1rm_kg" || m.key == "body_mass_kg") ? limit * current : limit
        if perWeek > allowed + 0.001 {
            let most = snap(current + m.direction * allowed * weeksLeft - m.direction * m.step / 2, m)
            return "Week \(week): \(Self.format(change, m)) in \(Int(weeksLeft)) weeks is faster than believable. Use at most \(Self.format(most, m)) for week \(week)."
        }
        if let final, (target - final) * m.direction > m.step {
            return "Week \(week) (\(Self.format(target, m))) goes past the goal itself (\(Self.format(final, m)))."
        }
        return nil
    }

    static func format(_ v: Double, _ m: Metric) -> String {
        switch m.key {
        case "sessions_per_week": return String(format: v.rounded() == v ? "%.0f" : "%.1f", v) + " a week"
        case "body_fat_pct": return String(format: "%.1f%%", v)
        default: return Load.kg(v)
        }
    }
}
