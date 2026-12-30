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

    /// Multi-word red flags, matched on whole words ("light-headed" reads as "light headed").
    private static let redFlagPhrases = [
        "chest pain", "chest hurts", "chest tight", "tight chest", "pain in my chest", "passed out", "pass out",
        "blacked out", "black out", "light headed", "can't breathe", "cant breathe", "cannot breathe", "short of breath",
    ]

    /// Single-word red flags, matched as whole words, so "number" is not "numb".
    private static let redFlagWords: Set<String> = [
        "faint", "fainted", "fainting", "dizzy", "dizziness", "lightheaded", "breathless", "numb", "numbness", "numbed",
    ]

    /// Word prefixes for pain ("hurts", "injured", "tweaked"); "pain" itself only in its own forms, so "paint" is not pain.
    private static let painPrefixes = ["hurt", "sharp", "twinge", "injur", "tweak", "popped", "sprain", "ouch"]
    private static let painWords: Set<String> = ["pain", "pains", "painful"]

    /// Clear ways to say it stopped hurting, and the app's own name for a paused exercise. They count as no pain
    /// only when nothing in the message holds back ("mostly", "but", "when I squat").
    private static let painGone = [
        "doesn't hurt anymore", "doesnt hurt anymore", "does not hurt anymore", "doesn't hurt any more", "does not hurt any more",
        "don't hurt anymore", "don't hurt any more", "no longer hurts", "no longer hurt", "stopped hurting", "no more pain",
        "pain is gone", "pain's gone", "pain has gone", "pain free", "pain block", "pain blocks",
    ]
    private static let holdsBack: Set<String> = [
        "almost", "mostly", "nearly", "but", "still", "except", "unless", "until", "sometimes", "when", "if", "not", "isn't", "wasn't", "never", "less", "bit",
    ]

    /// The app's keyword check on what the user typed. Red flags win over pain.
    static func classify(_ text: String) -> Level {
        let t = text.lowercased().replacingOccurrences(of: "’", with: "'")
        let words = t.split { !($0.isLetter || $0 == "'") }.map(String.init)
        let joined = " " + words.joined(separator: " ") + " "
        if redFlagPhrases.contains(where: { joined.contains(" \($0) ") }) || words.contains(where: { redFlagWords.contains($0) }) {
            return .redFlag
        }
        // What is left after "it doesn't hurt anymore" decides, so a second pain in the message still counts.
        if !words.contains(where: holdsBack.contains) {
            let rest = painGone.reduce(joined) { $0.replacingOccurrences(of: " \($1) ", with: " ") }
            if rest != joined { return hurts(rest.split(separator: " ").map(String.init)) ? .pain : .none }
        }
        return hurts(words) ? .pain : .none
    }

    private static func hurts(_ words: [String]) -> Bool {
        words.contains { w in painWords.contains(w) || painPrefixes.contains { w.hasPrefix($0) } }
    }
}

extension CoachSafety {
    /// The app's reply to pain in the chat: no training advice, see someone who can examine it.
    static let chatPainMessage = "I'm sorry it hurts. I won't suggest training around pain, because I can't assess injuries. Rest that area, and if the pain is sharp, swelling, or still there in a day or two, see a physio or doctor. Tell me what they say and I'll plan around it."
}
