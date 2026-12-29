import Foundation
import SwiftData

/// Workouts the coach plans: each is written into its training week, which takes the block phase and
/// focus when the whole week was planned. A workout it replaces is hidden, not deleted, so Undo brings
/// it back.
@MainActor
extension Journal {
    func trainingWeek(startingOn start: Date) -> TrainingWeek? {
        let day = JournalCalendar.weekStart(for: start)
        let next = JournalCalendar.calendar.date(byAdding: .day, value: 1, to: day)!
        let d = FetchDescriptor<TrainingWeek>(predicate: #Predicate { $0.startDate >= day && $0.startDate < next })
        return (try? context.fetch(d))?.first
    }

    func applyWeekSession(_ c: ProposedChange, proposalID: UUID) -> ChangeRecord? {
        guard let spec = c.weekSession, let date = JournalCalendar.parseDay(spec.session.date) else { return nil }
        let cal = JournalCalendar.calendar
        let day = cal.startOfDay(for: date)
        guard day >= cal.startOfDay(for: now()) else { return nil }
        let replaced = spec.replaces?.compactMap(fetchSession).filter { !$0.isHidden }
            ?? sessions(from: day, to: cal.date(byAdding: .day, value: 1, to: day)!).filter { $0.kind == .gym && !$0.isHidden }
        // Never replace a workout that has started or finished.
        guard replaced.allSatisfy({ $0.status == .planned }) else { return nil }
        for s in replaced { s.isHidden = true }

        let plan = spec.session
        let session = insert(Session(date: date, kind: .gym, title: plan.title, summary: plan.summary,
                                     plannedDurationMin: plan.durationMin), items: plan.items)
        var week = trainingWeek(startingOn: spec.weekStart)
        if !spec.focus.isEmpty {
            let planned = week ?? TrainingWeek(startDate: JournalCalendar.weekStart(for: spec.weekStart), focus: spec.focus)
            if week == nil { context.insert(planned) }
            planned.focus = spec.focus
            planned.phaseRaw = spec.phase
            planned.plannedAt = now()
            week = planned
        }
        session.week = week
        let after = ["title": plan.title, "date": plan.date, "phase": spec.phase]
        return insertRecord(.coachPlanSession, actor: .coach, targets: [session.id], session: session,
                            before: ["hidden": replaced.map(\.id.uuidString).joined(separator: ",")],
                            after: after, scope: .none, why: c.reason, proposalID: proposalID)
    }

    /// Takes a planned session out again (only while nothing in it was logged) and shows the
    /// sessions it replaced.
    func undoWeekSession(_ change: ChangeRecord) -> Bool {
        guard let id = change.targetIDs.first, let session = fetchSession(id), session.status == .planned,
              session.orderedEntries.flatMap(\.orderedSets).allSatisfy({ $0.status == .toDo }) else { return false }
        context.delete(session)
        for raw in (change.before["hidden"] ?? "").split(separator: ",") {
            if let old = UUID(uuidString: String(raw)).flatMap(fetchSession) { old.isHidden = false }
        }
        return true
    }
}
