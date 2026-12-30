import Foundation

/// Missed workouts and what a re-plan works around. Nothing is stored for it: a missed workout is a
/// planned one whose day has passed.
@MainActor
extension Journal {
    /// The gym workouts of the week `now` is in, whatever became of them.
    func gymThisWeek() -> [Session] {
        let start = JournalCalendar.weekStart(for: now())
        return sessions(from: start, to: JournalCalendar.calendar.date(byAdding: .day, value: 7, to: start)!)
            .filter { $0.kind == .gym && !$0.isHidden }
    }

    /// This week's missed workouts, unless the week was planned again after they were missed.
    func missedToReplan() -> [Session] {
        let planned = trainingWeek(startingOn: now())?.plannedAt ?? .distantPast
        return gymThisWeek().filter {
            $0.isMissed(on: now()) && planned < JournalCalendar.calendar.startOfDay(for: $0.date).addingTimeInterval(86_400)
        }
    }

    /// The user added this workout, or moved it to its day: a re-plan leaves it alone.
    func isUsersOwn(_ s: Session) -> Bool {
        s.source == .manual || changes(for: s).contains { $0.journalAction == .moveSession && $0.actor == .user }
    }
}

extension Session {
    /// The muscles its lifts train (only those done, once it's finished). Core and full-body moves don't count.
    var liftedMuscles: Set<MuscleGroup> {
        let lifts = strengthEntries.filter { e in
            e.block == .main && !e.isTimed && (!status.isFinished || e.workingSets.contains { $0.status == .done })
        }
        return Set(lifts.compactMap { ($0.performedExercise ?? $0.plannedExercise)?.muscleGroup }).subtracting(MuscleGroup.everyDay)
    }
}

extension MuscleGroup {
    /// Fine to train two days in a row.
    static let everyDay: Set<MuscleGroup> = [.core, .fullBody]
}
