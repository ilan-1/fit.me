import Foundation

// Enums used by the journal. SwiftData stores them as raw strings (see the
// `…Raw` properties on each model), which keeps them stable across releases.

enum SessionKind: String, Codable, CaseIterable {
    /// A coached gym session with exercise entries.
    case gym
    /// Any other sport, logged for load management but never programmed.
    case activity
    case rest
}

enum SessionStatus: String, Codable, CaseIterable {
    case planned
    case inProgress
    case done
    /// Covers "short on time".
    case endedEarly
    case missed

    var isFinished: Bool { self == .done || self == .endedEarly }
}

enum SessionSource: String, Codable {
    case plan
    case manual
    case appleHealth
}

enum SetType: String, Codable {
    case warmUp
    case working
}

enum SetStatus: String, Codable {
    case toDo
    case done
    case skipped
}

enum SkipReason: String, Codable, CaseIterable {
    case shortOnTime
    case pain
    case notDone
    case other

    var label: String {
        switch self {
        case .shortOnTime: "Short on time"
        case .pain: "Pain"
        case .notDone: "Not done"
        case .other: "Other"
        }
    }
}

enum LoggedVia: String, Codable {
    case setCard
    case coach
    case laterEdit
}

enum SwapScope: String, Codable {
    case none
    case today
    case todayAndFuture
}

enum ChangeActor: String, Codable {
    case user
    case coach
    case plan
    case healthImport
}

enum ChangeScope: String, Codable {
    case thisSet
    case today
    case todayAndFuture
    case none

    var label: String {
        switch self {
        case .thisSet: "This set"
        case .today: "Today"
        case .todayAndFuture: "Today and future"
        case .none: ""
        }
    }
}

enum GoalStatus: String, Codable {
    case active
    case reached
    case replaced
}

/// Action names shared by change records and coach actions.
enum JournalAction: String, Codable {
    case startSession = "start_session"
    case logSet = "log_set"
    case editSet = "edit_set"
    case skipSet = "skip_set"
    case addSet = "add_set"
    case deleteSet = "delete_set"
    case reviseTargets = "revise_targets"
    case swapExercise = "swap_exercise"
    case undoSwap = "undo_swap"
    case extendRest = "extend_rest"
    case shortenSession = "shorten_session"
    case stopExercise = "stop_exercise"
    case setReminder = "set_reminder"
    case endSession = "end_session"
    case importActivity = "import_activity"
    case undo = "undo"
    case createPlan = "create_plan"
    case editProfile = "edit_profile"
    case moveSession = "move_session"
}

/// Formatting helpers for loads. Kilograms only, by decision.
enum Load {
    static func kg(_ value: Double) -> String { "\(number(value)) kg" }

    /// The load without its unit: "16" or "17.5".
    static func number(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        return rounded == rounded.rounded() ? "\(Int(rounded))" : String(format: "%.1f", rounded)
    }

    /// "16 kg × 10", or "12 reps" for bodyweight.
    static func set(_ load: Double, _ reps: Int) -> String {
        load == 0 ? "\(reps) reps" : "\(kg(load)) × \(reps)"
    }
}
