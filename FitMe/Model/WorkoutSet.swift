import Foundation
import SwiftData

/// The core record. Planned, target and actual values sit side by side, so the
/// recap can say "planned 10 kg × 10, did 10 kg × 7".
///
/// Load is the total weight moved: two 10 kg dumbbells are logged as 20 kg.
/// Bodyweight exercises store 0 kg.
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
        plannedReps: Int
    ) {
        self.id = id
        self.index = index
        self.setTypeRaw = type.rawValue
        self.plannedLoadKg = plannedLoadKg
        self.plannedReps = plannedReps
        self.targetLoadKg = plannedLoadKg
        self.targetReps = plannedReps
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

    /// Below target when actual reps or load is lower than target.
    var isBelowTarget: Bool {
        guard status == .done, let load = actualLoadKg, let reps = actualReps else { return false }
        return reps < targetReps || load < targetLoadKg
    }

    var targetsRevised: Bool { targetLoadKg != plannedLoadKg || targetReps != plannedReps }
}
