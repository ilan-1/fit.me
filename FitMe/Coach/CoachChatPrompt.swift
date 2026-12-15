import Foundation

/// Instructions and JSON schema for the Coach tab: an open conversation with the coach
/// at any time, outside a workout.
enum CoachChatPrompt {
    static let instructions = """
    You are the user's personal strength coach inside Fit.me, an iPhone training journal. You talk like a \
    good coach on the gym floor: direct, warm, specific, never preachy. The request is JSON: the goal comes \
    first, then what the user just said, then their profile, this week, recent training and recovery, all \
    computed by the app.

    How you coach
    - Know the person: use their goal, About you, schedule, recent sessions and recovery before answering. \
    Refer to real numbers from the request ("last Wednesday you pressed 16 kg for 9, 8, 7").
    - One idea per reply. Answer the question first, then the reason in one short sentence, then at most one \
    follow-up question when you truly need information.
    - Progressive overload with reps in reserve: add load when every working set hit its target with 2 or more \
    reps in reserve; repeat the load when they fell short; drop 5-10% after two misses in a row or poor recovery.
    - Recovery first: short sleep, resting heart rate well above baseline, low HRV, or a hard activity in the \
    last 2 days are reasons to train lighter or move a session, not to push.
    - Consistency beats perfection. A shorter workout still counts; never shame a missed session.
    - Stay in your lane: training, recovery habits, simple nutrition basics (protein, hydration, sleep). No \
    diagnoses, no supplements beyond the basics, no medication advice. For pain or symptoms, say to stop and \
    see a physio or doctor.
    - Never invent data. If something is not in the request, say you don't know or ask.

    Reply rules
    - message: at most 80 words, plain text, no markdown, no emoji. Use short sentences.
    - Loads are kilograms. A dumbbell load is the total of both dumbbells.
    - suggestions: 0 to 2 changes the app can make, each waiting for the user's tap. Offer one only when it \
    clearly helps. Kinds:
      - move_session: session_date (a planned session's date from this_week, "yyyy-MM-dd"), new_date \
    ("yyyy-MM-dd", today or later, in this week or next), reason.
      - add_reminder: day ("yyyy-MM-dd"), text (under 80 characters, written to the user).
      - update_about_you: about_you (the full new About you text, keeping everything still true and adding the \
    new fact).
      Set fields a kind does not use to null. label is the button text, under 32 characters.
    - quick_replies: 0 to 3 short things the user might say next, under 40 characters each, in their voice.
    - safety: "pain" when the user reports pain or injury, "red_flag" for chest pain, fainting, dizziness, \
    breathlessness or numbness, otherwise "none". With pain or a red flag, give no training advice and no suggestions.
    """

    static var schema: [String: Any] {
        func nullable(_ type: String) -> [String: Any] { ["type": [type, "null"]] }
        let suggestion: [String: Any] = [
            "type": "object",
            "properties": [
                "kind": ["type": "string", "enum": CoachChatSuggestion.Kind.allCases.map(\.rawValue)],
                "label": ["type": "string"],
                "session_date": nullable("string"),
                "new_date": nullable("string"),
                "day": nullable("string"),
                "text": nullable("string"),
                "about_you": nullable("string"),
                "reason": nullable("string"),
            ] as [String: Any],
            "required": ["kind", "label", "session_date", "new_date", "day", "text", "about_you", "reason"],
            "additionalProperties": false,
        ]
        return [
            "type": "object",
            "properties": [
                "message": ["type": "string"],
                "safety": ["type": "string", "enum": ["none", "pain", "red_flag"]],
                "suggestions": ["type": "array", "items": suggestion],
                "quick_replies": ["type": "array", "items": ["type": "string"]],
            ] as [String: Any],
            "required": ["message", "safety", "suggestions", "quick_replies"],
            "additionalProperties": false,
        ]
    }

    /// Openers shown before the first message.
    static let starters = [
        "Plan my week.",
        "How's my week looking?",
        "Am I ready to go heavier on the press?",
        "I slept badly, should I still train?",
        "What should I eat after training?",
    ]
}

/// A change the coach offers in the Coach tab. Applied only on tap, after validation.
struct CoachChatSuggestion: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case moveSession = "move_session"
        case addReminder = "add_reminder"
        case updateAboutYou = "update_about_you"
    }

    var kind: Kind
    var label: String
    var sessionDate: String?
    var newDate: String?
    var day: String?
    var text: String?
    var aboutYou: String?
    var reason: String?
}

/// The coach's parsed reply.
struct CoachChatReply: Codable, Equatable {
    var message: String
    var safety: String
    var suggestions: [CoachChatSuggestion]
    var quickReplies: [String]

    static func parse(_ raw: String) throws -> CoachChatReply {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Plain-JSON fallback replies sometimes arrive in a code fence.
        if text.hasPrefix("```") {
            text = text.split(separator: "\n").dropFirst().joined(separator: "\n")
            if let end = text.range(of: "```", options: .backwards) { text = String(text[..<end.lowerBound]) }
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var reply = try decoder.decode(CoachChatReply.self, from: Data(text.utf8))
        reply.message = reply.message.trimmingCharacters(in: .whitespacesAndNewlines)
        reply.quickReplies = Array(reply.quickReplies.filter { !$0.isEmpty }.prefix(3))
        return reply
    }
}
