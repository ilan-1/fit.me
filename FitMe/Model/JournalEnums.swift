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

    var isFinished: Bool { self == .done || self == .endedEarly }

    /// As the user reads it, inside a sentence.
    var words: String {
        switch self {
        case .planned: "planned"
        case .inProgress: "in progress"
        case .done: "done"
        case .endedEarly: "ended early"
        }
    }
}

enum SessionSource: String, Codable {
    case plan
    case manual
    case appleHealth
}

/// What an exercise is for. Only strength work counts toward volume, bests and the set count.
enum ExerciseKind: String, Codable, CaseIterable, Identifiable {
    case strength
    /// Dynamic moves that prepare the body: leg swings, hip openers, arm circles.
    case mobility
    /// Static holds for after training.
    case stretch
    /// Steady or interval work on a machine or with body weight.
    case cardio

    var id: String { rawValue }

    var label: String {
        switch self {
        case .strength: "Strength"
        case .mobility: "Mobility"
        case .stretch: "Stretch"
        case .cardio: "Cardio"
        }
    }

    /// Where the app files this kind when the user adds it by hand.
    var defaultBlock: SessionBlock {
        switch self {
        case .strength: .main
        case .mobility: .preWorkout
        case .stretch: .postWorkout
        case .cardio: .cardio
        }
    }
}

/// The parts of a gym session, in the order they are done.
enum SessionBlock: String, Codable, CaseIterable, Identifiable {
    /// Pre-workout stretches and mobility, sometimes a few easy minutes of cardio.
    case preWorkout
    /// Strength exercises with warm-up and working sets.
    case main
    /// Conditioning after the lifting.
    case cardio
    /// Post-workout stretches.
    case postWorkout

    var id: String { rawValue }

    var label: String {
        switch self {
        case .preWorkout: "Pre-workout"
        case .main: "Strength"
        case .cardio: "Cardio"
        case .postWorkout: "Post-workout stretches"
        }
    }

    var rank: Int { Self.allCases.firstIndex(of: self) ?? 1 }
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
    /// Entered after the fact with Log a workout.
    case manual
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
    /// The user took it off their list.
    case removed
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
    case endSession = "end_session"
    case importActivity = "import_activity"
    case undo = "undo"
    case createPlan = "create_plan"
    case pauseSession = "pause_session"
    case resumeSession = "resume_session"
    case saveRoutine = "save_routine"
    case deleteRoutine = "delete_routine"
    case logBody = "log_body"
    case editProfile = "edit_profile"
    case moveSession = "move_session"
    case deleteSession = "delete_session"
    case discardSession = "discard_session"
    case createExercise = "create_exercise"
    case editExercise = "edit_exercise"
    case planWorkout = "plan_workout"
    case logWorkout = "log_workout"
    case coachAddSets = "coach_add_sets"
    case coachRemoveSets = "coach_remove_sets"
    case coachSetCheckpoint = "coach_set_checkpoint"
    case coachSetGoal = "coach_set_goal"
    case setGoal = "set_goal"
    case removeGoal = "remove_goal"
    case mainGoal = "main_goal"
    case coachPlanSession = "coach_plan_session"
    case importHistory = "import_history"
    case coachAddExercise = "coach_add_exercise"
    case coachRemoveExercise = "coach_remove_exercise"
    case coachMoveExercise = "coach_move_exercise"
    case changeSetup = "change_setup"
}

/// The main muscle an exercise trains, for the library filter.
enum MuscleGroup: String, Codable, CaseIterable, Identifiable {
    case chest, back, shoulders, biceps, triceps, quads, hamstrings, glutes, calves, core
    case fullBody = "full_body"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .fullBody: "Full body"
        default: rawValue.prefix(1).uppercased() + rawValue.dropFirst()
        }
    }

    /// The usual muscle for a movement pattern, for exercises saved without one.
    static func from(pattern: String) -> MuscleGroup {
        switch pattern {
        case "horizontal_push", "chest_fly": .chest
        case "vertical_push", "shoulder_raise", "rear_delt": .shoulders
        case "horizontal_pull", "vertical_pull", "shrug": .back
        case "squat", "lunge", "knee_extension": .quads
        case "hinge", "knee_flexion": .hamstrings
        case "hip_extension", "hip_abduction": .glutes
        case "elbow_flexion": .biceps
        case "elbow_extension": .triceps
        case "calf": .calves
        case "core": .core
        default: .fullBody
        }
    }
}

/// Equipment words in the library, with labels. Same vocabulary as onboarding.
enum EquipmentLabel {
    static let order = ["bodyweight", "dumbbells", "barbell", "rack", "bench", "kettlebells", "cable", "machines", "bands", "pull_up_bar"]

    static func label(_ word: String) -> String {
        switch word {
        case "pull_up_bar": "Pull-up bar"
        case "bodyweight": "Body weight"
        default: word.prefix(1).uppercased() + word.dropFirst()
        }
    }

    static func summary(_ words: [String]) -> String {
        let shown = words.filter { $0 != "bodyweight" }
        return shown.isEmpty ? "Body weight" : shown.map(label).joined(separator: ", ")
    }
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

    /// "45 s", "5 min", "2:30".
    static func duration(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds) s" }
        if seconds % 60 == 0 { return "\(seconds / 60) min" }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// "3.2 km".
    static func km(_ value: Double) -> String { "\(number(value)) km" }
}
