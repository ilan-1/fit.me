import Foundation

/// The app-owned safety path. Pain is never a load problem, so its wording and
/// options never depend on the model.
enum CoachSafety {
    enum Level: Equatable {
        case none
        case pain
        case redFlag
    }

    static let painMessage = "Stop the movement. Pain is different from effort, so I won't suggest a lighter weight or pushing through. If it's sharp, swelling or still there tomorrow, please check with a physio or doctor. I can't assess injuries."

    static let redFlagMessage = "Stop now. Chest pain, fainting or dizziness, unusual breathlessness or numbness need urgent medical help. Call your local emergency number or ask someone nearby to help. Your workout is saved."

    private static let redFlagPhrases = [
        "chest pain", "chest hurts", "chest tight", "tight chest", "pain in my chest", "faint", "passed out", "pass out",
        "blacked out", "black out", "dizzy", "dizziness", "lightheaded", "light-headed", "light headed",
        "can't breathe", "cant breathe", "cannot breathe", "short of breath", "breathless", "numb",
    ]

    private static let painWords = [
        "hurt", "pain", "sharp", "twinge", "injur", "tweak", "popped", "sprain", "ouch",
    ]

    /// The app's keyword check on what the user typed. Red flags win over pain.
    static func classify(_ text: String) -> Level {
        let t = text.lowercased().replacingOccurrences(of: "’", with: "'")
        if redFlagPhrases.contains(where: { t.contains($0) }) { return .redFlag }
        let words = t.split { !$0.isLetter }.map(String.init)
        if words.contains(where: { w in painWords.contains { w.hasPrefix($0) } }) { return .pain }
        return .none
    }
}
