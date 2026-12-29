import SwiftData
import SwiftUI

/// What the note is about, and the app's own wording of it.
struct HomeNoteFacts: Encodable {
    enum Moment: String, Encodable { case before, during, after, rest }

    var moment: Moment
    var day: String
    var workout: String?
    var lifts: [String] = []
    var doneSets: Int?
    var minutes: Int?
    var volumeKg: Int?
    var recovery: [String] = []
    var next: String?
    /// Not sent: the cache key and the app's note.
    var sessionID: String = ""
    var localNote: String = ""
    /// What the day's workout asks for, so a changed plan gets a new note.
    var plan: String = ""

    enum CodingKeys: String, CodingKey {
        case moment, day, workout, lifts, recovery, next
        case doneSets = "done_sets", minutes, volumeKg = "volume_kg"
    }

    /// Before and after a gym workout. Rest days and mid-workout keep the app's note.
    var asksModel: Bool { moment == .before || moment == .after }
    var cacheKey: String { "\(day).\(moment.rawValue).\(sessionID).\(plan)" }

    var json: String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return (try? e.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    @MainActor
    static func make(session: Session?, next: Session?, recovery: RecoverySnapshot, context: ModelContext) -> HomeNoteFacts {
        let day = JournalCalendar.ymd.string(from: AppClock.now)
        var f = HomeNoteFacts(moment: .rest, day: day)
        f.recovery = recovery.flags.map(\.label)
        f.next = next.map { "\($0.date.formatted(.dateTime.weekday(.wide))): \($0.title)" }
        guard let session else {
            var note = next.map { "Rest today. Next up is \($0.title) on \($0.date.formatted(.dateTime.weekday(.wide)))." }
                ?? "Rest today."
            if recovery.flags.contains(.shortSleep) { note += " Try to catch up on sleep tonight." }
            f.localNote = note
            return f
        }
        f.sessionID = String(session.id.uuidString.prefix(8))
        f.workout = session.title
        if session.status.isFinished {
            f.moment = .after
            f.doneSets = session.doneSetCount
            f.minutes = session.durationMin
            let kg = Int(Metrics.volume(session.samples).kg.rounded())
            f.volumeKg = kg
            var note = "Done: \(session.doneSetCount) sets"
            if let m = session.durationMin { note += " in \(m) min" }
            if kg > 0 { note += ", \(kg.formatted()) kg lifted" }
            note += "."
            if let next { note += " Next up is \(next.title) on \(next.date.formatted(.dateTime.weekday(.wide)))." }
            f.localNote = note
            return f
        }
        f.moment = session.status == .inProgress ? .during : .before
        let advisor = ProgressionAdvisor(context: context, recovery: recovery)
        var first: String?
        for entry in session.entries(in: .main) {
            let s = advisor.suggestion(for: entry)
            let plan = SessionText.entryLine(entry)
            f.plan += "\(entry.exerciseName) \(plan),"
            // The plan is what they'll do; the engine's words only fit when it asks for the same.
            let why: String? = s.flatMap { $0.target == CoachPlanTools.target(entry) ? $0.text : nil }
            f.lifts.append("\(entry.exerciseName): \(plan)" + (why.map { "; \($0)" } ?? ""))
            if first == nil, s != nil { first = "\(entry.exerciseName): \(CoachPlanTools.target(entry))." + (why.map { " \($0)" } ?? "") }
        }
        var note = first ?? "\(session.title): \(session.strengthEntries.count) exercises, about \(session.plannedDurationMin) min."
        if !recovery.flags.isEmpty { note += " \(recovery.flags[0].label), so keep a rep or two in reserve." }
        f.localNote = note
        return f
    }

    static let instructions = """
    You are the user's gym coach inside fit.me. Write the short note on the Home screen from the facts given. \
    before: the one thing to focus on today, with a real number from the lifts as they are planned (the first is the main one). \
    after: one line on how it went with one real number, then what's next. \
    Mention recovery only if it is listed. At most 12 words, plain text, no emoji, no greeting, never invent numbers.
    """

    static let schema: [String: Any] = [
        "type": "object", "additionalProperties": false,
        "properties": ["note": ["type": "string"]], "required": ["note"],
    ]

    static func parse(_ raw: String) -> String? {
        var body = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let a = body.firstIndex(of: "{"), let b = body.lastIndex(of: "}") { body = String(body[a...b]) }
        guard let obj = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
              let note = (obj["note"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty else { return nil }
        return String(note.prefix(240))
    }
}

/// Today's coach notes, kept on the phone. Older days are dropped.
enum HomeNoteCache {
    private static let key = "home.coachNotes"

    static func note(for id: String) -> String? {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: String])?[id]
    }

    static func store(_ note: String, for id: String) {
        let day = id.split(separator: ".").first.map(String.init) ?? ""
        var all = (UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]
        all = all.filter { $0.key.hasPrefix(day) }
        all[id] = note
        UserDefaults.standard.set(all, forKey: key)
    }
}
