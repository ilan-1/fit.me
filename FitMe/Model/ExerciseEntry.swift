import Foundation
import SwiftData

/// One exercise inside a gym session. It keeps the planned exercise and the one
/// actually done, so a swap never rewrites history.
@Model
final class ExerciseEntry {
    @Attribute(.unique) var id: UUID
    var order: Int
    var plannedExercise: Exercise?
    var performedExercise: Exercise?
    var swapScopeRaw: String
    var restSeconds: Int

    var session: Session?

    @Relationship(deleteRule: .cascade, inverse: \WorkoutSet.entry)
    var sets: [WorkoutSet]

    init(id: UUID = UUID(), order: Int, exercise: Exercise, restSeconds: Int = 90) {
        self.id = id
        self.order = order
        self.plannedExercise = exercise
        self.performedExercise = exercise
        self.swapScopeRaw = SwapScope.none.rawValue
        self.restSeconds = restSeconds
        self.sets = []
    }

    var swapScope: SwapScope {
        get { SwapScope(rawValue: swapScopeRaw) ?? .none }
        set { swapScopeRaw = newValue.rawValue }
    }

    /// Warm-ups first, then working sets, each in index order.
    var orderedSets: [WorkoutSet] {
        sets.sorted { lhs, rhs in
            if lhs.setType != rhs.setType { return lhs.setType == .warmUp }
            return lhs.index < rhs.index
        }
    }

    var workingSets: [WorkoutSet] { orderedSets.filter { $0.setType == .working } }

    /// The next set still to do.
    var nextSet: WorkoutSet? { orderedSets.first { $0.status == .toDo } }

    var isComplete: Bool { nextSet == nil }

    var exerciseName: String { performedExercise?.name ?? plannedExercise?.name ?? "Exercise" }

    var isSwapped: Bool {
        guard let planned = plannedExercise, let performed = performedExercise else { return false }
        return planned.id != performed.id
    }
}
