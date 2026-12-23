import Foundation
import SwiftData

/// The core record. Planned, target and actual values sit side by side, so the
/// recap can say "planned 10 kg × 10, did 10 kg × 7".
///
/// Load is the total weight moved: two 10 kg dumbbells are logged as 20 kg.
/// Bodyweight exercises store the added weight only: 0 kg without any.
@Model
final class WorkoutSet {
    @Attribute(.unique) var id: UUID
    /// Order within its type: W1, W2, then 1, 2, 3.
    var index: Int
    var setTypeRaw: String

    /// Written by the plan, never changed after the session starts.
    var plannedLoadKg: Double
    var plannedReps: Int
    /// Starts equal to planned; the coach or user can revise it.
    var targetLoadKg: Double
    var targetReps: Int
    /// Empty until logged.
    var actualLoadKg: Double?
    var actualReps: Int?
    /// Working sets only, 0–4.
    var repsInReserve: Int?
    /// Timed sets (a stretch hold, a cardio block or interval): seconds instead of reps.
    /// 0 means the set is counted in reps.
    var plannedSeconds: Int = 0
    var targetSeconds: Int = 0
    var actualSeconds: Int?
    /// Cardio only, optional.
    var actualDistanceKm: Double?

    var statusRaw: String
    var skipReasonRaw: String?
    var loggedViaRaw: String?
    var loggedAt: Date?

    var entry: ExerciseEntry?

    init(
        id: UUID = UUID(),
        index: Int,
        type: SetType,
        plannedLoadKg: Double,
        plannedReps: Int,
        plannedSeconds: Int = 0
    ) {
        self.id = id
        self.index = index
        self.setTypeRaw = type.rawValue
        self.plannedLoadKg = plannedLoadKg
        self.plannedReps = plannedReps
        self.targetLoadKg = plannedLoadKg
        self.targetReps = plannedReps
        self.plannedSeconds = max(0, plannedSeconds)
        self.targetSeconds = max(0, plannedSeconds)
        self.statusRaw = SetStatus.toDo.rawValue
    }

    var setType: SetType {
        get { SetType(rawValue: setTypeRaw) ?? .working }
        set { setTypeRaw = newValue.rawValue }
    }

    var status: SetStatus {
        get { SetStatus(rawValue: statusRaw) ?? .toDo }
        set { statusRaw = newValue.rawValue }
    }

    var skipReason: SkipReason? {
        get { skipReasonRaw.flatMap(SkipReason.init(rawValue:)) }
        set { skipReasonRaw = newValue?.rawValue }
    }

    var loggedVia: LoggedVia? {
        get { loggedViaRaw.flatMap(LoggedVia.init(rawValue:)) }
        set { loggedViaRaw = newValue?.rawValue }
    }

    /// "W1", "W2", "1", "2"…
    var label: String { setType == .warmUp ? "W\(index)" : "\(index)" }

    var isTimed: Bool { plannedSeconds > 0 || targetSeconds > 0 }

    /// Target as shown: "16 kg × 10", "12 reps", "30 s", "20 min".
    var targetText: String {
        isTimed ? Load.duration(targetSeconds) : Load.set(targetLoadKg, targetReps)
    }

    var plannedText: String {
        isTimed ? Load.duration(plannedSeconds) : Load.set(plannedLoadKg, plannedReps)
    }

    /// What was done, once logged.
    var actualText: String {
        if isTimed {
            var s = Load.duration(actualSeconds ?? targetSeconds)
            if let km = actualDistanceKm, km > 0 { s += " · \(Load.km(km))" }
            return s
        }
        return Load.set(actualLoadKg ?? 0, actualReps ?? 0)
    }

    /// Below target when actual reps or load is lower than target.
    var isBelowTarget: Bool {
        if isTimed {
            guard status == .done, let secs = actualSeconds else { return false }
            return secs < targetSeconds
        }
        guard status == .done, let load = actualLoadKg, let reps = actualReps else { return false }
        return reps < targetReps || load < targetLoadKg
    }

    /// The load to start the inputs at: the target, or for a body weight exercise planned without added
    /// weight, what the last working set added, so it isn't dialled in again for every set.
    var startingLoadKg: Double {
        guard targetLoadKg == 0, setType == .working, !isTimed, let entry, entry.isStrength,
              entry.performedExercise?.isBodyweight == true else { return targetLoadKg }
        return entry.workingSets.last { $0.status == .done }?.actualLoadKg ?? 0
    }

    var targetsRevised: Bool {
        targetLoadKg != plannedLoadKg || targetReps != plannedReps || targetSeconds != plannedSeconds
    }
}
