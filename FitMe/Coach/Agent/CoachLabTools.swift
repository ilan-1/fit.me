import Foundation
import SwiftData

/// Two harmless read tools for the Coach lab, so the streaming and function-call loop can be
/// tried on the phone before the real coach tools exist (step 2).
@MainActor
enum CoachLabTools {
    static let flagKey = "coach.lab.enabled"

    static let instructions = """
    You are Fit.me's coach, running in a developer test screen. Answer in at most three short sentences.
    Use the tools when the question needs the time or the user's training count; never guess those.
    """

    static func tools(context: ModelContext, now: @escaping () -> Date = { AppClock.now }) -> [AgentTool] {
        [
            AgentTool(
                spec: ToolSpec(
                    name: "get_local_time",
                    description: "The user's local date, weekday, time and time zone.",
                    parameters: ["type": "object", "properties": [:], "additionalProperties": false]
                ),
                run: { _ in localTime(now()) }
            ),
            AgentTool(
                spec: ToolSpec(
                    name: "count_sessions",
                    description: "How many workouts the user finished in the last N days (default 7), and how many are planned in the next 7 days.",
                    parameters: ["type": "object",
                                 "properties": ["days": ["type": "integer", "minimum": 1, "maximum": 90]],
                                 "additionalProperties": false]
                ),
                run: { call in
                    let days = min(90, max(1, call.args["days"]?.intValue ?? 7))
                    return countSessions(context: context, days: days, now: now())
                }
            ),
        ]
    }

    static func localTime(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        let w = DateFormatter()
        w.locale = Locale(identifier: "en_US_POSIX")
        w.dateFormat = "EEEE"
        return JSONValue.object([
            "local_time": .string(f.string(from: date)),
            "weekday": .string(w.string(from: date)),
            "time_zone": .string(TimeZone.current.identifier),
        ]).jsonText
    }

    static func countSessions(context: ModelContext, days: Int, now: Date) -> String {
        let journal = Journal(context: context, now: { now })
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let from = cal.date(byAdding: .day, value: -days, to: today) ?? today
        let tomorrow = cal.date(byAdding: .day, value: 1, to: today) ?? today
        let ahead = cal.date(byAdding: .day, value: 8, to: today) ?? today
        let finished = journal.sessions(from: from, to: tomorrow).filter { $0.status.isFinished && !$0.isHidden }
        let planned = journal.sessions(from: today, to: ahead).filter { $0.status == .planned }
        return JSONValue.object([
            "days": .number(Double(days)),
            "finished": .number(Double(finished.count)),
            "finished_titles": .array(finished.suffix(10).map { .string($0.title) }),
            "planned_next_7_days": .number(Double(planned.count)),
        ]).jsonText
    }
}
