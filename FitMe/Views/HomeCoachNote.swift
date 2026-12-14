import SwiftData
import SwiftUI

/// The coach's note on Home. Before a workout: what to watch today. After: a one-line summary.
/// On a rest day: what's next. The app writes a plain note itself at once, so there is always one,
/// even signed out; signed in, the coach rewrites it with one short model call, cached for the day
/// (about two calls a day: before and after the workout).
struct HomeCoachNoteView: View {
    @Environment(\.modelContext) private var context
    @Environment(HealthService.self) private var health
    @Environment(ChatGPTAccount.self) private var account
    @Environment(AppChrome.self) private var chrome
    let session: Session?
    let next: Session?
    /// Something is planned from today on. Without it Home shows the plan nudge instead.
    let hasPlan: Bool

    @State private var written: String?

    var body: some View {
        if session != nil || hasPlan {
            let facts = HomeNoteFacts.make(session: session, next: next, recovery: health.recovery, context: context)
            Button { chrome.tab = .coach } label: {
                HStack(alignment: .top, spacing: Theme.Spacing.m) {
                    CoachAvatar(size: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Coach").overline()
                        Text(written ?? facts.localNote)
                            .font(Theme.Typography.caption)
                            .foregroundStyle(Theme.Palette.ink)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Theme.Spacing.m)
                .padding(.vertical, Theme.Spacing.s)
                .background(Theme.Palette.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.Palette.line))
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the coach")
            .task(id: facts.cacheKey) { await write(facts) }
        }
    }

    private func write(_ facts: HomeNoteFacts) async {
        written = HomeNoteCache.note(for: facts.cacheKey)
        guard written == nil, account.isSignedIn, facts.asksModel else { return }
        let model = ChatGPTResponses(account: account, mode: "home")
        guard let raw = try? await model.complete(instructions: HomeNoteFacts.instructions, input: facts.json,
                                                  schema: HomeNoteFacts.schema),
              let note = HomeNoteFacts.parse(raw) else { return }
        HomeNoteCache.store(note, for: facts.cacheKey)
        written = note
    }
}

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

    enum CodingKeys: String, CodingKey {
        case moment, day, workout, lifts, recovery, next
        case doneSets = "done_sets", minutes, volumeKg = "volume_kg"
    }

    /// Before and after a gym workout. Rest days and mid-workout keep the app's note.
    var asksModel: Bool { moment == .before || moment == .after }
    var cacheKey: String { "\(day).\(moment.rawValue).\(sessionID)" }

    var json: String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return (try? e.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    @MainActor
    static func make(session: Session?, next: Session?, recovery: RecoverySnapshot, context: ModelContext) -> HomeNoteFacts {
        let day = CoachReadTools.ymd.string(from: AppClock.now)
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
            f.lifts.append("\(entry.exerciseName): plan \(plan)" + (s.map { "; engine \($0.target), \($0.text)" } ?? ""))
            if first == nil, let s { first = "\(entry.exerciseName): \(s.target). \(s.text)" }
        }
        var note = first ?? "\(session.title): \(session.strengthEntries.count) exercises, about \(session.plannedDurationMin) min."
        if !recovery.flags.isEmpty { note += " \(recovery.flags[0].label), so keep a rep or two in reserve." }
        f.localNote = note
        return f
    }

    static let instructions = """
    You are the user's gym coach inside fit.me. Write the short note on the Home screen from the facts given. \
    before: the one thing to focus on today, with a real number from the lifts (prefer the engine target). \
    after: one line on how it went with one real number, then what's next. \
    Mention recovery only if it is listed. At most 28 words, plain text, no emoji, no greeting, never invent numbers.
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
