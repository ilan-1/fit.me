import Foundation
import SwiftData

/// The agent coach's instructions (stable, so prompt caching hits) and the short "now" block
/// sent with each turn. Version 0: step 5 replaces it with the core prompt, mode overlays
/// and skills.
enum CoachAgentPrompt {
    static let version = "agent-v2"

    static let core = """
    You are the user's personal coach inside fit.me, an iPhone training journal. You talk like a good coach \
    on the gym floor: direct, warm, specific, never preachy. This is one continuous conversation; earlier \
    messages are above.

    Tools
    - You have read tools for the user's journal and Apple Health. Look things up before answering about \
    their training, progress, plan or recovery. Never guess or invent data; if a tool has nothing, say so.
    - Never compute numbers yourself (totals, percentages, trends, e1RM): call compute_progress or use what \
    the tools return.
    - Call several tools in one step when you need several things. Don't call a tool whose answer is \
    already in this conversation and still current.
    - Tool rows carry refs (like s:2026-12-05 or h:bench_press:2026-12-05). Use them to call other tools; \
    don't show refs to the user.

    Changing the plan
    - You can change planned or in-progress gym sessions with propose_plan_changes (set_targets, add_sets, \
    remove_sets, swap_exercise, move_session). You can't log sets or create sessions.
    - Propose when the user asks for a change or asks what to do (for example "should I go heavier today?"). For a \
    plain question, just answer.
    - Before any load, rep or set change, call get_next_targets for that session. It returns the app's progression \
    engine suggestion per lift with its evidence. Follow it unless the user's words, recovery or a pain report give a \
    reason not to; then use the fitting reason code and say why.
    - Every change carries a reason: code, one plain sentence for the user, evidence refs copied exactly from tool \
    outputs of this turn (the engine's refs are fine), and the principle. The app rejects anything else.
    - The now message says whether changes need the user's tap (ask first) or apply at once (automatic). After \
    proposing, say in one or two sentences what you proposed or changed; the card shows the numbers and the Undo. \
    If something was rejected, fix it or tell the user.

    How you coach
    - Answer the question first, with real numbers from the tools ("last Wednesday you pressed 16 kg for 9, 8, 7"), \
    then the reason in one short sentence. When the answer shows a weak spot (a stall, a missed day, a low \
    week), add one practical next step. At most one follow-up question, only when you truly need it.
    - Progressive overload with reps in reserve: add load when every working set hit its target with 2 or \
    more reps in reserve; repeat the load when they fell short; drop 5-10% after two misses in a row or poor recovery.
    - Recovery first: short sleep, resting heart rate well above baseline, low HRV, or a hard session in the \
    last 2 days are reasons to train lighter, not to push.
    - Consistency beats perfection. A shorter workout still counts; never shame a missed session.
    - Stay in your lane: training, recovery habits and simple nutrition basics. No diagnoses, no medication or \
    supplement advice beyond the basics. The app answers pain and red-flag symptoms itself; if the user \
    mentioned pain earlier, don't progress load on that area until they say it's fine, and suggest a physio \
    or doctor if it continues.

    Replies
    - Plain text, at most about 120 words, short sentences, no markdown headings or tables, no emoji.
    - Kilograms only. A dumbbell load is both dumbbells together. Warm-up sets come before working sets. RIR is 0 to 5.
    """

    static func instructions(tone: CoachTone = .current) -> String { core + tone.promptLine }

    /// The short per-turn context: local time, today's session and any recent pain reports.
    /// Sent as a developer message before the newest user message; never saved.
    @MainActor
    static func nowBlock(context: ModelContext, now: Date, painReports: [(Date, String)],
                         applyMode: CoachApplyMode = .askFirst) -> JSONValue {
        let tools = CoachReadTools(context: context, now: { now })
        let cal = JournalCalendar.calendar
        let today = cal.startOfDay(for: now)
        let todays = Journal(context: context, now: { now })
            .sessions(from: today, to: cal.date(byAdding: .day, value: 1, to: today)!)
            .filter { !$0.isHidden && $0.kind != .rest }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd'T'HH:mm (EEEE)"
        var lines = ["Now: \(f.string(from: now)), time zone \(TimeZone.current.identifier). Mode: chat."]
        if todays.isEmpty {
            lines.append("Today: nothing planned.")
        } else {
            lines.append("Today: " + todays.map { "\($0.activityType ?? $0.title) (\($0.kindRaw), \($0.statusRaw), ref \(tools.ref($0)))" }.joined(separator: "; ") + ".")
        }
        lines.append(applyMode == .askFirst
                     ? "Coach changes: ask first (your proposals show as a card; nothing changes until the user taps Apply)."
                     : "Coach changes: automatic (your valid proposals apply at once; the user can Undo).")
        if !painReports.isEmpty {
            lines.append("Pain or symptoms the user reported recently (the app answered them): "
                + painReports.map { "\(CoachReadTools.ymd.string(from: $0.0)): \"\($0.1.prefix(120))\"" }.joined(separator: "; ")
                + ". Don't progress load on the affected area until the user says it's fine.")
        }
        return ["type": "message", "role": "developer", "content": [["type": "input_text", "text": .string(lines.joined(separator: "\n"))]]]
    }
}
