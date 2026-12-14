import Foundation
import SwiftData

/// Append-only history. Every change to the journal writes one of these and
/// they are never deleted. Undo writes a new record that reverses an earlier one.
@Model
final class ChangeRecord {
    @Attribute(.unique) var id: UUID
    var at: Date
    var actorRaw: String
    var action: String
    /// Set, entry, session or plan ids touched by this change.
    var targetIDs: [UUID]
    /// Session the change belongs to, for the recap's "Changes and why".
    var sessionID: UUID?
    /// Only the fields that changed.
    var before: [String: String]
    var after: [String: String]
    var scopeRaw: String
    /// "felt too hard", "short on time", or the user's own words.
    var reason: String
    var coachRequestID: UUID?
    /// Set when this record is an undo.
    var reverts: UUID?
    /// Coach changes (step 4): a reason code (Progression codes plus time, equipment,
    /// preference, goal, variety), the evidence refs it rests on, the rule applied and the
    /// proposal it came from. Empty on everything else.
    var reasonCode: String?
    var evidence: [String] = []
    var principle: String?
    var proposalID: UUID?

    init(
        id: UUID = UUID(),
        at: Date = .now,
        actor: ChangeActor,
        action: JournalAction,
        targetIDs: [UUID],
        sessionID: UUID?,
        before: [String: String] = [:],
        after: [String: String] = [:],
        scope: ChangeScope,
        reason: String = "",
        coachRequestID: UUID? = nil,
        reverts: UUID? = nil
    ) {
        self.id = id
        self.at = at
        self.actorRaw = actor.rawValue
        self.action = action.rawValue
        self.targetIDs = targetIDs
        self.sessionID = sessionID
        self.before = before
        self.after = after
        self.scopeRaw = scope.rawValue
        self.reason = reason
        self.coachRequestID = coachRequestID
        self.reverts = reverts
    }

    var why: CoachReason? {
        guard let code = reasonCode else { return nil }
        return CoachReason(code: code, text: reason, evidence: evidence, principle: principle ?? "")
    }

    var actor: ChangeActor { ChangeActor(rawValue: actorRaw) ?? .user }
    var scope: ChangeScope { ChangeScope(rawValue: scopeRaw) ?? .none }
    var journalAction: JournalAction? { JournalAction(rawValue: action) }
}

/// Every model in the journal, for the ModelContainer.
enum JournalSchema {
    static let models: [any PersistentModel.Type] = [
        TrainingWeek.self,
        Session.self,
        ExerciseEntry.self,
        WorkoutSet.self,
        Exercise.self,
        Goal.self,
        Schedule.self,
        EquipmentProfile.self,
        Restriction.self,
        Profile.self,
        ChangeRecord.self,
        CoachReminder.self,
        OnboardingRecord.self,
        CoachThread.self,
        CoachItem.self,
        CoachProposal.self,
        GoalCheckpoint.self,
        CoachMemoryFact.self,
        Routine.self,
        BodyMeasurement.self,
    ]
}
