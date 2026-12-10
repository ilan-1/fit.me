import Foundation

/// What the model sends back: a short message and 1–3 tappable options, each a list
/// of journal actions. `auto_actions` only ever hold `log_set` for something the user
/// just stated as a fact. Nothing here touches the journal until it is validated.
struct CoachReply: Codable, Equatable {
    enum Safety: String, Codable {
        case none
        case pain
        case redFlag = "red_flag"
    }

    struct Option: Codable, Equatable {
        var label: String
        var primary: Bool
        var actions: [CoachAction]
    }

    var message: String
    var safety: Safety
    var options: [Option]
    var autoActions: [CoachAction]

    enum CodingKeys: String, CodingKey {
        case message, safety, options
        case autoActions = "auto_actions"
    }

    /// Parses model output, tolerating a code fence around the JSON.
    static func parse(_ text: String) throws -> CoachReply {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = body.firstIndex(of: "{"), let end = body.lastIndex(of: "}") {
            body = String(body[start...end])
        }
        do {
            return try JSONDecoder().decode(CoachReply.self, from: Data(body.utf8))
        } catch {
            throw ChatGPTError.badReply
        }
    }
}

/// One journal action as the model writes it. A flat shape with every field
/// present (null when unused) keeps the structured-output schema strict.
struct CoachAction: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case logSet = "log_set"
        case reviseTargets = "revise_targets"
        case swapExercise = "swap_exercise"
        case undoSwap = "undo_swap"
        case extendRest = "extend_rest"
        case shortenSession = "shorten_session"
        case endSession = "end_session"
        case stopExercise = "stop_exercise"
        case setReminder = "set_reminder"
    }

    struct Keep: Codable, Equatable {
        var entryID: String
        var sets: Int
        enum CodingKeys: String, CodingKey {
            case entryID = "entry_id"
            case sets
        }
    }

    var type: Kind
    var entryID: String? = nil
    /// Working set number (1, 2, 3…), or warm-up number when `warmUp` is true.
    var setIndex: Int? = nil
    var setIndexes: [Int]? = nil
    var warmUp: Bool? = nil
    var actualLoadKg: Double? = nil
    var actualReps: Int? = nil
    var repsInReserve: Int? = nil
    var targetLoadKg: Double? = nil
    var targetReps: Int? = nil
    var newExerciseKey: String? = nil
    /// "today" or "today_and_future" for swaps.
    var scope: String? = nil
    var seconds: Int? = nil
    var keep: [Keep]? = nil
    /// ISO date (YYYY-MM-DD) for reminders.
    var day: String? = nil
    var text: String? = nil
    var reason: String? = nil

    enum CodingKeys: String, CodingKey {
        case type
        case entryID = "entry_id"
        case setIndex = "set_index"
        case setIndexes = "set_indexes"
        case warmUp = "warm_up"
        case actualLoadKg = "actual_load_kg"
        case actualReps = "actual_reps"
        case repsInReserve = "reps_in_reserve"
        case targetLoadKg = "target_load_kg"
        case targetReps = "target_reps"
        case newExerciseKey = "new_exercise_key"
        case scope, seconds, keep, day, text, reason
    }
}
