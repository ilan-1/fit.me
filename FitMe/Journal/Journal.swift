import Foundation
import SwiftData

/// The only way the app changes the journal. Every method applies a change and
/// appends a `ChangeRecord` with who, what, why and scope. Records are never deleted.
@MainActor
struct Journal {
    let context: ModelContext
    var now: () -> Date = { AppClock.now }

    // MARK: Sessions

    func start(_ session: Session) {
        guard session.status == .planned else { return }
        pauseOthers(than: session)
        let before = ["status": session.statusRaw]
        session.status = .inProgress
        session.startedAt = now()
        record(.startSession, actor: .user, targets: [session.id], session: session,
               before: before, after: ["status": session.statusRaw], scope: .today)
    }

    /// Pauses a started workout; the time paused is left out of its duration.
    func pause(_ session: Session) {
        guard session.status == .inProgress, session.pausedAt == nil else { return }
        session.pausedAt = now()
        record(.pauseSession, actor: .user, targets: [session.id], session: session, scope: .today)
    }

    func resume(_ session: Session) {
        guard let paused = session.pausedAt else { return }
        pauseOthers(than: session)
        session.pausedSeconds += max(0, Int(now().timeIntervalSince(paused)))
        session.pausedAt = nil
        record(.resumeSession, actor: .user, targets: [session.id], session: session, scope: .today)
    }

    /// One workout runs at a time: starting or resuming one pauses any other under way.
    private func pauseOthers(than session: Session) {
        let underWay = SessionStatus.inProgress.rawValue
        let d = FetchDescriptor<Session>(predicate: #Predicate { $0.statusRaw == underWay && $0.isHidden == false })
        for other in (try? context.fetch(d)) ?? [] where other.id != session.id { pause(other) }
    }

    /// Puts a workout that was opened but not done back in the plan: its sets are open again,
    /// the clock is cleared, and it counts for nothing.
    func discard(_ session: Session) {
        guard session.status == .inProgress else { return }
        let before = ["status": session.statusRaw]
        for set in session.allSets {
            set.status = .toDo
            set.actualLoadKg = nil
            set.actualReps = nil
            set.actualSeconds = nil
            set.actualDistanceKm = nil
            set.repsInReserve = nil
            set.skipReason = nil
            set.loggedVia = nil
            set.loggedAt = nil
        }
        session.status = .planned
        session.startedAt = nil
        session.pausedAt = nil
        session.pausedSeconds = 0
        record(.discardSession, actor: .user, targets: [session.id], session: session,
               before: before, after: ["status": session.statusRaw], scope: .today)
    }

    /// Takes a planned or logged workout out of the plan, history, records and totals. It is hidden,
    /// not erased, like a session the coach replaces.
    func deleteSession(_ session: Session) {
        guard !session.isHidden else { return }
        session.isHidden = true
        record(.deleteSession, actor: .user, targets: [session.id], session: session,
               before: ["title": session.title, "status": session.statusRaw, "sets": String(session.doneSetCount)],
               scope: .none)
    }

    /// Ends a session. Sets still to do are skipped with `reason`; if any working set
    /// was left the session is marked ended early.
    func finish(_ session: Session, effort: Int?, skipRemainingAs reason: SkipReason = .notDone, note: String = "") {
        let remaining = session.allSets.filter { $0.status == .toDo }
        for set in remaining {
            set.status = .skipped
            set.skipReason = reason
        }
        // Skipped stretches, warm-up sets or cardio never make a workout "ended early".
        let endedEarly = remaining.contains { $0.setType == .working && $0.entry?.isStrength == true }
        let before = ["status": session.statusRaw]
        session.status = endedEarly ? .endedEarly : .done
        if let paused = session.pausedAt {
            session.pausedSeconds += max(0, Int(now().timeIntervalSince(paused)))
            session.pausedAt = nil
        }
        session.endedAt = now()
        if session.startedAt != nil {
            session.durationMin = max(1, Int(session.activeSeconds(at: now()) / 60))
        }
        session.effort = effort
        var after = ["status": session.statusRaw]
        if let effort { after["effort"] = String(effort) }
        record(.endSession, actor: .user, targets: [session.id] + remaining.map(\.id), session: session,
               before: before, after: after, scope: .today,
               reason: note.isEmpty ? (endedEarly ? reason.label : "") : note)
    }

    // MARK: Sets

    /// Log a set from the set card (or a fact the user just told the coach). Saves at once.
    /// For a timed set (stretch hold, cardio) `seconds` is the time done; left out, the target counts as done.
    func log(_ set: WorkoutSet, loadKg: Double, reps: Int, repsInReserve: Int? = nil, seconds: Int? = nil,
             distanceKm: Double? = nil, via: LoggedVia = .setCard, coachRequestID: UUID? = nil) {
        let before = Snapshot.of(set)
        set.actualLoadKg = loadKg
        set.actualReps = reps
        applyTime(set, seconds: seconds, distanceKm: distanceKm)
        set.repsInReserve = set.setType == .working && !set.isTimed ? repsInReserve.map { min(max($0, 0), 4) } : nil
        set.status = .done
        set.skipReason = nil
        set.loggedVia = via
        set.loggedAt = now()
        startIfNeeded(set.entry?.session)
        let d = Snapshot.diff(before, Snapshot.of(set))
        record(.logSet, actor: via == .coach ? .coach : .user, targets: [set.id], session: set.entry?.session,
               before: d.before, after: d.after, scope: .thisSet, coachRequestID: coachRequestID)
    }

    /// Change a logged set later, on any past day.
    func edit(_ set: WorkoutSet, loadKg: Double, reps: Int, repsInReserve: Int?, seconds: Int? = nil,
              distanceKm: Double? = nil, reason: String = "") {
        let before = Snapshot.of(set)
        set.actualLoadKg = loadKg
        set.actualReps = reps
        applyTime(set, seconds: seconds ?? set.actualSeconds, distanceKm: distanceKm ?? set.actualDistanceKm)
        set.repsInReserve = set.setType == .working && !set.isTimed ? repsInReserve : nil
        set.status = .done
        set.skipReason = nil
        set.loggedVia = .laterEdit
        if set.loggedAt == nil { set.loggedAt = now() }
        let d = Snapshot.diff(before, Snapshot.of(set))
        guard !d.after.isEmpty else { return }
        record(.editSet, actor: .user, targets: [set.id], session: set.entry?.session,
               before: d.before, after: d.after, scope: .thisSet, reason: reason)
    }

    /// The one-tap check-in after a logged working set: how many reps were left (0-4).
    func checkIn(_ set: WorkoutSet, repsInReserve rir: Int) {
        guard set.status == .done, set.setType == .working, !set.isTimed else { return }
        let before = Snapshot.of(set)
        set.repsInReserve = min(max(rir, 0), 4)
        let d = Snapshot.diff(before, Snapshot.of(set))
        guard !d.after.isEmpty else { return }
        record(.editSet, actor: .user, targets: [set.id], session: set.entry?.session,
               before: d.before, after: d.after, scope: .thisSet, reason: "Check-in")
    }

    /// A set the user told the coach about after it was already logged: corrected, undoable.
    @discardableResult
    func coachCorrect(_ set: WorkoutSet, loadKg: Double, reps: Int, repsInReserve: Int?, seconds: Int? = nil,
                      coachRequestID: UUID? = nil, why: CoachReason? = nil, proposalID: UUID? = nil) -> ChangeRecord? {
        let before = Snapshot.of(set)
        set.actualLoadKg = loadKg
        set.actualReps = reps
        applyTime(set, seconds: seconds ?? set.actualSeconds, distanceKm: set.actualDistanceKm)
        if set.setType == .working && !set.isTimed, let repsInReserve { set.repsInReserve = min(max(repsInReserve, 0), 4) }
        set.status = .done
        set.skipReason = nil
        if set.loggedAt == nil { set.loggedAt = now() }
        let d = Snapshot.diff(before, Snapshot.of(set))
        guard !d.after.isEmpty else { return nil }
        return insertRecord(.editSet, actor: .coach, targets: [set.id], session: set.entry?.session,
                            before: d.before, after: d.after, scope: .thisSet, reason: "Told the coach",
                            coachRequestID: coachRequestID, why: why, proposalID: proposalID)
    }

    private func applyTime(_ set: WorkoutSet, seconds: Int?, distanceKm: Double?) {
        guard set.isTimed else { return }
        set.actualSeconds = max(0, seconds ?? set.targetSeconds)
        set.actualDistanceKm = distanceKm.flatMap { $0 > 0 ? $0 : nil }
    }

    func skip(_ set: WorkoutSet, reason: SkipReason) {
        let before = Snapshot.of(set)
        set.status = .skipped
        set.skipReason = reason
        set.actualLoadKg = nil
        set.actualReps = nil
        set.actualSeconds = nil
        set.actualDistanceKm = nil
        set.repsInReserve = nil
        let d = Snapshot.diff(before, Snapshot.of(set))
        record(.skipSet, actor: .user, targets: [set.id], session: set.entry?.session,
               before: d.before, after: d.after, scope: .thisSet, reason: reason.label)
    }

    /// Add a set (for example one missed in logging). It copies the last set of the same type.
    @discardableResult
    func addSet(to entry: ExerciseEntry, type: SetType = .working) -> WorkoutSet {
        let same = entry.orderedSets.filter { $0.setType == type }
        let template = same.last
        let set = WorkoutSet(
            index: (same.map(\.index).max() ?? 0) + 1,
            type: type,
            plannedLoadKg: template?.targetLoadKg ?? 0,
            plannedReps: template?.targetReps ?? (entry.isTimed ? 0 : 10),
            plannedSeconds: template?.targetSeconds ?? 0
        )
        // Planned values are frozen once a session starts, so a set added mid-session
        // has nothing planned beyond what it copies as its target.
        context.insert(set)
        set.entry = entry
        record(.addSet, actor: .user, targets: [set.id, entry.id], session: entry.session,
               after: Snapshot.of(set), scope: .thisSet)
        return set
    }

    /// Deleting a logged set removes it from the journal; the change record keeps what it held.
    func delete(_ set: WorkoutSet, reason: String = "") {
        let before = Snapshot.of(set)
        let session = set.entry?.session
        let id = set.id
        context.delete(set)
        record(.deleteSet, actor: .user, targets: [id], session: session,
               before: before, scope: .thisSet, reason: reason)
    }

    /// Revise today's targets on sets still to do. Planned values never change.
    @discardableResult
    func reviseTargets(_ sets: [WorkoutSet], loadKg: Double, reps: Int, actor: ChangeActor = .user, reason: String,
                       coachRequestID: UUID? = nil) -> ChangeRecord? {
        let open = sets.filter { $0.status == .toDo }
        guard !open.isEmpty else { return nil }
        var before: [String: String] = [:]
        var after: [String: String] = [:]
        for set in open {
            before["\(set.id).targetLoadKg"] = Snapshot.num(set.targetLoadKg)
            before["\(set.id).targetReps"] = String(set.targetReps)
            set.targetLoadKg = loadKg
            set.targetReps = reps
            after["\(set.id).targetLoadKg"] = Snapshot.num(loadKg)
            after["\(set.id).targetReps"] = String(reps)
        }
        return insertRecord(.reviseTargets, actor: actor, targets: open.map(\.id), session: open.first?.entry?.session,
                            before: before, after: after, scope: .today, reason: reason, coachRequestID: coachRequestID)
    }

    // MARK: Undo

    /// Reverse a set-level change by writing a new record. Returns false if it can't be undone.
    @discardableResult
    func undo(_ change: ChangeRecord) -> Bool {
        guard let action = change.journalAction,
              [.logSet, .editSet, .skipSet, .reviseTargets].contains(action) else { return false }
        let ids = change.targetIDs
        let descriptor = FetchDescriptor<WorkoutSet>(predicate: #Predicate { ids.contains($0.id) })
        guard let sets = try? context.fetch(descriptor), !sets.isEmpty else { return false }
        let multi = action == .reviseTargets
        for set in sets {
            let prefix = multi ? "\(set.id)." : ""
            let fields = change.before.filter { $0.key.hasPrefix(prefix) }
                .reduce(into: [String: String]()) { $0[String($1.key.dropFirst(prefix.count))] = $1.value }
            // Fields that were empty before the change are absent from `before`.
            let cleared = change.after.keys
                .filter { $0.hasPrefix(prefix) }
                .map { String($0.dropFirst(prefix.count)) }
                .filter { fields[$0] == nil }
            Snapshot.apply(fields, clearing: cleared, to: set)
        }
        record(.undo, actor: .user, targets: change.targetIDs, session: sets.first?.entry?.session,
               before: change.after, after: change.before, scope: change.scope,
               reason: "Undo", reverts: change.id)
        return true
    }

    // MARK: Helpers

    func startIfNeeded(_ session: Session?) {
        guard let session, session.status == .planned else { return }
        start(session)
    }

    /// Appends a change record. Only `Journal` and its extensions call this.
    func record(
        _ action: JournalAction,
        actor: ChangeActor,
        targets: [UUID],
        session: Session?,
        before: [String: String] = [:],
        after: [String: String] = [:],
        scope: ChangeScope,
        reason: String = "",
        coachRequestID: UUID? = nil,
        reverts: UUID? = nil,
        why: CoachReason? = nil,
        proposalID: UUID? = nil
    ) {
        _ = insertRecord(action, actor: actor, targets: targets, session: session, before: before, after: after,
                         scope: scope, reason: reason, coachRequestID: coachRequestID, reverts: reverts,
                         why: why, proposalID: proposalID)
    }

    /// Like `record`, returning the new record (coach changes keep its id to undo it later).
    @discardableResult
    func insertRecord(
        _ action: JournalAction, actor: ChangeActor, targets: [UUID], session: Session?,
        before: [String: String] = [:], after: [String: String] = [:], scope: ChangeScope, reason: String = "",
        coachRequestID: UUID? = nil, reverts: UUID? = nil, why: CoachReason? = nil, proposalID: UUID? = nil
    ) -> ChangeRecord {
        let r = ChangeRecord(
            at: now(), actor: actor, action: action, targetIDs: targets, sessionID: session?.id,
            before: before, after: after, scope: scope, reason: why?.text ?? reason, coachRequestID: coachRequestID, reverts: reverts
        )
        if let why {
            r.reasonCode = why.code
            r.evidence = why.evidence
            r.principle = why.principle
        }
        r.proposalID = proposalID
        context.insert(r)
        return r
    }
}

/// Field-level snapshots of a set for change records.
enum Snapshot {
    static func num(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(v)
    }

    static func of(_ set: WorkoutSet) -> [String: String] {
        var d: [String: String] = [
            "status": set.statusRaw,
            "targetLoadKg": num(set.targetLoadKg),
            "targetReps": String(set.targetReps),
        ]
        if let v = set.actualLoadKg { d["actualLoadKg"] = num(v) }
        if let v = set.actualReps { d["actualReps"] = String(v) }
        if set.isTimed { d["targetSeconds"] = String(set.targetSeconds) }
        if let v = set.actualSeconds { d["actualSeconds"] = String(v) }
        if let v = set.actualDistanceKm { d["actualDistanceKm"] = num(v) }
        if let v = set.repsInReserve { d["repsInReserve"] = String(v) }
        if let v = set.skipReasonRaw { d["skipReason"] = v }
        if let v = set.loggedViaRaw { d["loggedVia"] = v }
        return d
    }

    /// Only the fields that changed.
    static func diff(_ old: [String: String], _ new: [String: String]) -> (before: [String: String], after: [String: String]) {
        var b: [String: String] = [:]
        var a: [String: String] = [:]
        for key in Set(old.keys).union(new.keys) where old[key] != new[key] {
            b[key] = old[key]
            a[key] = new[key]
        }
        return (b, a)
    }

    static func apply(_ fields: [String: String], clearing: [String], to set: WorkoutSet) {
        for key in clearing {
            switch key {
            case "actualLoadKg": set.actualLoadKg = nil
            case "actualReps": set.actualReps = nil
            case "actualSeconds": set.actualSeconds = nil
            case "actualDistanceKm": set.actualDistanceKm = nil
            case "repsInReserve": set.repsInReserve = nil
            case "skipReason": set.skipReasonRaw = nil
            case "loggedVia": set.loggedViaRaw = nil
            default: break
            }
        }
        for (key, value) in fields {
            switch key {
            case "status": set.statusRaw = value
            case "targetLoadKg": set.targetLoadKg = Double(value) ?? set.targetLoadKg
            case "targetReps": set.targetReps = Int(value) ?? set.targetReps
            case "actualLoadKg": set.actualLoadKg = Double(value)
            case "actualReps": set.actualReps = Int(value)
            case "targetSeconds": set.targetSeconds = Int(value) ?? set.targetSeconds
            case "actualSeconds": set.actualSeconds = Int(value)
            case "actualDistanceKm": set.actualDistanceKm = Double(value)
            case "repsInReserve": set.repsInReserve = Int(value)
            case "skipReason": set.skipReasonRaw = value
            case "loggedVia": set.loggedViaRaw = value
            default: break
            }
        }
    }
}
