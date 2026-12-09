import Foundation
import SwiftData

@MainActor
extension Journal {
    /// Brings Apple Health workouts into the journal.
    /// One activity, one record: a workout that overlaps a Fit.me gym session, or a
    /// workout another app already wrote, is merged by time overlap and keeps every source.
    /// Returns how many new activity sessions were created.
    @discardableResult
    func importWorkouts(_ workouts: [ImportedWorkout]) -> Int {
        var created = 0
        let sessions = allSessions()
        let known = Set(sessions.flatMap(\.healthKitWorkoutIDs))
        var pool = sessions

        for w in workouts where !known.contains(w.healthKitID) {
            if let match = pool.first(where: { Self.overlaps($0, w) }) {
                merge(w, into: match)
                continue
            }
            let session = Session(
                date: w.start, kind: .activity, title: w.activityName,
                activityType: w.activityName, status: .done, source: .appleHealth,
                plannedDurationMin: w.durationMin
            )
            session.startedAt = w.start
            session.endedAt = w.end
            session.durationMin = w.durationMin
            apply(w, to: session)
            context.insert(session)
            pool.append(session)
            created += 1
            context.insert(ChangeRecord(
                at: now(), actor: .healthImport, action: .importActivity, targetIDs: [session.id],
                sessionID: session.id, after: ["title": w.activityName, "durationMin": String(w.durationMin)],
                scope: .none, reason: "From Apple Health"
            ))
        }
        return created
    }

    private func merge(_ w: ImportedWorkout, into session: Session) {
        apply(w, to: session)
        context.insert(ChangeRecord(
            at: now(), actor: .healthImport, action: .importActivity, targetIDs: [session.id],
            sessionID: session.id, after: ["merged": w.activityName],
            scope: .none, reason: "Merged with Apple Health workout"
        ))
    }

    private func apply(_ w: ImportedWorkout, to session: Session) {
        session.healthKitWorkoutIDs.append(w.healthKitID)
        session.avgHeartRate = session.avgHeartRate ?? w.avgHeartRate
        session.maxHeartRate = max(session.maxHeartRate ?? 0, w.maxHeartRate ?? 0).nonZero
        session.activeEnergyKcal = session.activeEnergyKcal ?? w.activeEnergyKcal
    }

    /// Same session when the two overlap for at least half of the shorter one.
    static func overlaps(_ session: Session, _ w: ImportedWorkout) -> Bool {
        guard session.kind != .rest, let start = session.startedAt, let end = session.endedAt, end > start else {
            return false
        }
        let a = DateInterval(start: start, end: end)
        let b = DateInterval(start: w.start, end: max(w.end, w.start))
        guard let inter = a.intersection(with: b) else { return false }
        return inter.duration >= 0.5 * min(a.duration, b.duration)
    }
}

private extension Double {
    var nonZero: Double? { self == 0 ? nil : self }
}
