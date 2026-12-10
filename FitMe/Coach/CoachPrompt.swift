import Foundation

/// The fixed instructions and JSON schema for in-workout coaching.
enum CoachPrompt {
    static let instructions = """
    You are the in-workout strength coach in Fit.me, an iPhone training journal. The user is mid-session \
    and reads your reply between sets. The request is JSON: the goal comes first, then the user's words or \
    the quick action they tapped, then the session and history the app computed.

    Voice
    - Talk like a good coach standing next to the rack: calm, direct, specific. Use the user's real numbers.
    - Lead with what to do on the next set, then the reason in a few words. Never lecture between sets.
    - Celebrate a real win in a few words (a rep PR, a clean set at a new load), then move on.

    Reply rules
    - message: at most 40 words, plain and kind, no emoji, no markdown. Say what you saved and what you suggest.
    - The goal comes first: every adjustment should still move the user toward the active goal.
    - Use only ids from the request: entry ids like "e2", working set numbers as listed, exercise keys from exercise_options.
    - Fill only the fields an action uses and set every other field to null.
    - Loads are kilograms only. A dumbbell load is the total of both dumbbells. Pick loads the equipment load steps allow. \
    Bodyweight exercises use load 0.
    - Never do arithmetic on metrics; use the computed values given (e1RM, goal progress, weekly load).
    - Health data: compare with the user's own baseline. Recovery flags, a hard activity in the last days, or one coming \
    in the next 2 days are reasons to be more conservative. A missing value is unknown, never normal.
    - There is no app-side cap on progression. If the user beat the target with reps in reserve, you may raise the \
    remaining targets.

    Session parts
    - Each entry has a block: preWorkout (stretches and mobility), main (strength), cardio, postWorkout (stretches). \
    Strength sets come as warm-up sets (W1, W2) then working sets. Stretch holds and cardio are timed: they have \
    target_seconds instead of load and reps; mobility drills are reps at load 0.
    - Only main entries take revise_targets. For a timed entry, log_set with actual_reps 0 logs the target time. \
    When short on time, shorten_session may cut cardio or stretches first (keep at least one post-workout stretch), \
    but never the warm-up sets of the next heavy lift.

    auto_actions
    - Only log_set, and only when the user states as a fact what they just did ("I managed 7", "did 8 at 18 kg"). \
    Use the current set from "now" unless they name another. If no load is stated, use that set's target load.
    - Everything else goes in options and waits for the user's tap. Never put any other action in auto_actions.

    options
    - 0 to 3 options. label is a short button text (under 32 characters). Mark exactly one option primary \
    when there are options. Include a no-change option with an empty actions list when keeping the plan is reasonable.
    - log_set: entry_id, set_index, warm_up, actual_load_kg, actual_reps, reps_in_reserve (0-4 or null).
    - revise_targets: entry_id, set_indexes (working sets still to do), target_load_kg, target_reps, reason.
    - swap_exercise: entry_id, new_exercise_key (from that entry's alternatives only), target_load_kg and target_reps \
    for the new exercise, scope "today" or "today_and_future", reason.
    - undo_swap: entry_id. Puts back the planned exercise.
    - extend_rest: entry_id, seconds.
    - shorten_session: keep, a list of {entry_id, sets} giving how many working sets to keep in total for each \
    exercise not finished. Keep the goal exercise if you can.
    - end_session: reason. Ends now and saves what is done.
    - stop_exercise: entry_id, reason. Only for pain.
    - set_reminder: day (YYYY-MM-DD), text.

    Quick actions
    - too_hard: offer lighter targets or fewer reps for the remaining sets of the current exercise.
    - swap: offer one or two alternatives from exercise_options with their own starting load and reps.
    - short_on_time: offer a shorter finish (shorten_session) and ending now (end_session).

    Safety
    - If the user mentions pain, an injury, something sharp, a twinge or a tweak, set safety to "pain". Offer only \
    stop_exercise, end_session or set_reminder. Never suggest a lighter weight or pushing through. The app replaces \
    your message with fixed wording.
    - Chest pain, fainting or dizziness, unusual breathlessness or numbness: set safety to "red_flag" with no options.
    - Never diagnose, name a likely injury or suggest rehab exercises.
    - Otherwise safety is "none".
    """

    /// Strict JSON schema for the reply. Every property is required; unused ones are null.
    static var schema: [String: Any] {
        func nullable(_ type: String) -> [String: Any] { ["type": [type, "null"]] }
        let keep: [String: Any] = [
            "type": "object",
            "properties": ["entry_id": ["type": "string"], "sets": ["type": "integer"]],
            "required": ["entry_id", "sets"],
            "additionalProperties": false,
        ]
        let action: [String: Any] = [
            "type": "object",
            "properties": [
                "type": ["type": "string", "enum": CoachAction.Kind.allCases.map(\.rawValue)],
                "entry_id": nullable("string"),
                "set_index": nullable("integer"),
                "set_indexes": ["type": ["array", "null"], "items": ["type": "integer"]],
                "warm_up": nullable("boolean"),
                "actual_load_kg": nullable("number"),
                "actual_reps": nullable("integer"),
                "reps_in_reserve": nullable("integer"),
                "target_load_kg": nullable("number"),
                "target_reps": nullable("integer"),
                "new_exercise_key": nullable("string"),
                "scope": ["type": ["string", "null"], "enum": ["today", "today_and_future", NSNull()]],
                "seconds": nullable("integer"),
                "keep": ["type": ["array", "null"], "items": keep],
                "day": nullable("string"),
                "text": nullable("string"),
                "reason": nullable("string"),
            ] as [String: Any],
            "required": ["type", "entry_id", "set_index", "set_indexes", "warm_up", "actual_load_kg", "actual_reps",
                         "reps_in_reserve", "target_load_kg", "target_reps", "new_exercise_key", "scope", "seconds",
                         "keep", "day", "text", "reason"],
            "additionalProperties": false,
        ]
        let option: [String: Any] = [
            "type": "object",
            "properties": [
                "label": ["type": "string"],
                "primary": ["type": "boolean"],
                "actions": ["type": "array", "items": action],
            ] as [String: Any],
            "required": ["label", "primary", "actions"],
            "additionalProperties": false,
        ]
        return [
            "type": "object",
            "properties": [
                "message": ["type": "string"],
                "safety": ["type": "string", "enum": ["none", "pain", "red_flag"]],
                "options": ["type": "array", "items": option],
                "auto_actions": ["type": "array", "items": action],
            ] as [String: Any],
            "required": ["message", "safety", "options", "auto_actions"],
            "additionalProperties": false,
        ]
    }
}

/// How the coach talks, chosen in Settings → Coach. Appended to the instructions of every coach request.
enum CoachTone: String, CaseIterable, Identifiable {
    case direct, encouraging, detailed
    var id: String { rawValue }
    static let storageKey = "coach.tone"

    static var current: CoachTone {
        UserDefaults.standard.string(forKey: storageKey).flatMap(CoachTone.init(rawValue:)) ?? .direct
    }

    var label: String {
        switch self {
        case .direct: "Direct"
        case .encouraging: "Encouraging"
        case .detailed: "Detailed"
        }
    }

    var blurb: String {
        switch self {
        case .direct: "Short and to the point, like a coach on the gym floor."
        case .encouraging: "Warm, notices the wins, still honest about the plan."
        case .detailed: "Explains the why behind each change."
        }
    }

    /// The line added to the instructions. The 40-word limit still applies.
    var promptLine: String {
        switch self {
        case .direct: "\nTone: direct. Lead with the instruction, no praise or filler."
        case .encouraging: "\nTone: encouraging. Name one thing the user did well when it is true, then the instruction."
        case .detailed: "\nTone: detailed. Give the reason for the suggestion in one short clause."
        }
    }
}
