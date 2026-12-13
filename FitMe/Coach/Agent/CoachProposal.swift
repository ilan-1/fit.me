import Foundation
import SwiftData

/// Why the coach changed something: a code, one sentence the user reads, the evidence refs it
/// rests on (from tool outputs of the same turn) and the rule applied.
struct CoachReason: Codable, Equatable, Hashable {
    var code: String
    var text: String
    var evidence: [String]
    var principle: String

    static let codes = ["progress", "repeat", "reduce", "deload", "recovery", "time", "equipment", "preference",
                        "goal", "variety", "avoid_discomfort"]

    var label: String {
        switch code {
        case "progress": "Progress"
        case "repeat": "Repeat"
        case "reduce": "Lighter"
        case "deload": "Deload"
        case "recovery": "Recovery"
        case "time": "Time"
        case "equipment": "Equipment"
        case "preference": "Your preference"
        case "goal": "Goal"
        case "variety": "Variety"
        case "avoid_discomfort": "Avoiding discomfort"
        default: code.capitalized
        }
    }
}

/// "Apply coach changes": ask first (default) or apply at once with Undo.
enum CoachApplyMode: String, CaseIterable, Identifiable {
    case askFirst = "ask"
    case automatically = "auto"

    var id: String { rawValue }
    static let storageKey = "coach.applyMode"

    static var current: CoachApplyMode {
        UserDefaults.standard.string(forKey: storageKey).flatMap(CoachApplyMode.init(rawValue:)) ?? .askFirst
    }

    var label: String {
        switch self {
        case .askFirst: "Ask first"
        case .automatically: "Automatically"
        }
    }

    var blurb: String {
        switch self {
        case .askFirst: "The coach shows each change with its reason; nothing changes until you tap Apply."
        case .automatically: "The coach applies changes at once and shows what changed, why, and an Undo."
        }
    }
}

/// One validated change, resolved to journal ids, as the proposal card shows it.
struct ProposedChange: Codable, Equatable, Identifiable {
    enum Op: String, Codable, CaseIterable {
        case setTargets = "set_targets"
        case addSets = "add_sets"
        case removeSets = "remove_sets"
        case swapExercise = "swap_exercise"
        case moveSession = "move_session"
        /// Roadmap ops (step 6): `sessionID` holds the goal's id for these.
        case setCheckpoint = "set_checkpoint"
        case setGoal = "set_goal"
        /// Week planning (step 7): one new planned session; `sessionID` holds the new session's id.
        case planSession = "plan_session"

        static var planOps: [Op] { [.setTargets, .addSets, .removeSets, .swapExercise, .moveSession] }
    }

    var id = UUID()
    var op: Op
    var sessionID: UUID
    var sessionRef: String
    var entryID: UUID?
    var exerciseKey: String?
    var exerciseName: String?
    var setIDs: [UUID] = []
    var loadKg: Double?
    var reps: Int?
    var addCount: Int?
    var newExerciseKey: String?
    var newDate: Date?
    /// set_checkpoint: which week, which metric, the target and the roadmap's start.
    var week: Int?
    var metric: String?
    var target: Double?
    var fromValue: Double?
    var roadmapStart: Date?
    /// set_goal: the new goal, and whether the current one was reached (else it is replaced).
    var newGoal: NewGoalSpec?
    var reachedCurrent: Bool?
    /// plan_session: the session, its week's phase and focus, and a reason per exercise.
    var weekSession: WeekSessionSpec?
    /// What it was and what it becomes, for the card ("3 × 60 kg × 5" → "3 × 62.5 kg × 5").
    var from: String
    var to: String
    var direction: Progression.Direction
    var reason: CoachReason
    /// The progression engine's own suggestion for this lift when the change was made.
    var engine: String?
    /// The change record once applied, and whether it was undone since.
    var recordID: UUID?
    var undone = false
    var dismissed = false

    var isApplied: Bool { recordID != nil && !undone }
    var isPending: Bool { recordID == nil && !dismissed }

    /// "Barbell bench press: 3 × 60 kg × 5 → 3 × 62.5 kg × 5". Moves name the session.
    var title: String { "\(exerciseName ?? "Session"): \(from) → \(to)" }
}

/// One session of a week the coach plans, as the card stores it until the user applies it.
struct WeekSessionSpec: Codable, Equatable {
    var weekStart: Date
    var phase: String
    var focus: String
    var session: PlanProposal.SessionPart
    /// Why each lift's target is what it is, by exercise key (the engine's reason when it was followed).
    var exerciseReasons: [String: CoachReason] = [:]
    /// The last done top working load per lift, for the card ("was 80 kg").
    var lastLoads: [String: Double] = [:]

    /// "Bench press 3 × 80 kg × 5" for each lift, then the stretch and cardio counts.
    func lines(names: [String: String]) -> [String] {
        session.exercises.map { e in
            let name = names[e.key] ?? e.key
            guard let top = e.working.max(by: { $0.loadKg < $1.loadKg }) else { return name }
            return "\(name) \(e.working.count) × \(Load.set(top.loadKg, top.reps))"
        }
    }
}

/// A goal the coach proposes, as the card stores it until the user applies it.
struct NewGoalSpec: Codable, Equatable {
    var id: UUID
    var statement: String
    var kind: String
    var exerciseKey: String?
    var targetLoadKg: Double?
    var targetReps: Int?
    var bodyMetric: String?
    var targetChange: Double?
    var targetWeeks: Int?
    var reviewWeeks: Int
    var replacesGoalID: UUID?
}

enum ProposalStatus: String, Codable {
    case pending, applied, partly, dismissed
}

/// What the coach proposed in one call of propose_plan_changes.
@Model
final class CoachProposal {
    @Attribute(.unique) var id: UUID
    var createdAt: Date
    /// The coach thread turn it belongs to (the card shows under that turn's reply).
    var turnID: UUID
    var summary: String
    var changesJSON: Data
    var statusRaw: String
    var autoApplied: Bool

    init(id: UUID = UUID(), createdAt: Date = .now, turnID: UUID, summary: String, changes: [ProposedChange], autoApplied: Bool = false) {
        self.id = id
        self.createdAt = createdAt
        self.turnID = turnID
        self.summary = summary
        self.changesJSON = (try? JSONEncoder().encode(changes)) ?? Data()
        self.statusRaw = ProposalStatus.pending.rawValue
        self.autoApplied = autoApplied
    }

    var changes: [ProposedChange] {
        get { (try? JSONDecoder().decode([ProposedChange].self, from: changesJSON)) ?? [] }
        set {
            changesJSON = (try? JSONEncoder().encode(newValue)) ?? changesJSON
            let applied = newValue.filter(\.isApplied).count
            let pending = newValue.filter(\.isPending).count
            statusRaw = (applied == 0 ? (pending > 0 ? ProposalStatus.pending : .dismissed)
                         : applied == newValue.count ? .applied : .partly).rawValue
        }
    }

    var status: ProposalStatus { ProposalStatus(rawValue: statusRaw) ?? .pending }
}
