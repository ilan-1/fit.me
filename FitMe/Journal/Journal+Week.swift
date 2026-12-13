import Foundation
import SwiftData

/// Week planning from proposals (step 7): each planned session is written into its training
/// week, which takes the block phase and focus. A session the coach replaces on the same day is
/// hidden, not deleted, so Undo brings it back.
@MainActor
extension Journal {
    func trainingWeek(startingOn start: Date) -> TrainingWeek? {
        let day = JournalCalendar.weekStart(for: start)
        let next = JournalCalendar.calendar.date(byAdding: .day, value: 1, to: day)!
        let d = FetchDescriptor<TrainingWeek>(predicate: #Predicate { $0.startDate >= day && $0.startDate < next })
        return (try? context.fetch(d))?.first
    }

    func applyWeekSession(_ c: ProposedChange, proposalID: UUID) -> ChangeRecord? {
        guard let spec = c.weekSession, let date = CoachValidator.parseDay(spec.session.date) else { return nil }
        let cal = JournalCalendar.calendar
        guard cal.startOfDay(for: date) >= cal.startOfDay(for: now()) else { return nil }
        let dayEnd = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: date))!
        let sameDay = sessions(from: cal.startOfDay(for: date), to: dayEnd).filter { $0.kind == .gym && !$0.isHidden }
        // Never replace a workout that has started or finished.
        guard !sameDay.contains(where: { $0.status != .planned }) else { return nil }
        for s in sameDay { s.isHidden = true }

        let catalog = ExerciseCatalog.ensure(in: context)
        var part = spec.session
        part.date = spec.session.date
        guard let session = insertPlannedSession(part, catalog: catalog) else { return nil }
        let week = trainingWeek(startingOn: spec.weekStart) ?? {
            let w = TrainingWeek(startDate: JournalCalendar.weekStart(for: spec.weekStart), focus: spec.focus)
            context.insert(w)
            return w
        }()
        week.focus = spec.focus
        week.phaseRaw = spec.phase
        week.plannedAt = now()
        session.week = week
        var after = ["title": part.title, "date": spec.session.date, "phase": spec.phase]
        for (key, r) in spec.exerciseReasons { after["why.\(key)"] = r.text }
        return insertRecord(.coachPlanSession, actor: .coach, targets: [session.id], session: session,
                            before: ["hidden": sameDay.map(\.id.uuidString).joined(separator: ",")],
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
