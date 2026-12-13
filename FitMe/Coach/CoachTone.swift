import Foundation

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

    /// The line added to the instructions.
    var promptLine: String {
        switch self {
        case .direct: "\nTone: direct. Lead with the instruction, no praise or filler."
        case .encouraging: "\nTone: encouraging. Name one thing the user did well when it is true, then the instruction."
        case .detailed: "\nTone: detailed. Give the reason for the suggestion in one short clause."
        }
    }
}
