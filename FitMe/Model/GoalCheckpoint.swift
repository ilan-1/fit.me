import Foundation
import SwiftData

/// One point on a goal's roadmap: where the goal's metric should be at week 4, 8 or 12.
/// A revision supersedes the old row and inserts a new one, so the history of every target
/// and its reason stays.
@Model
final class GoalCheckpoint {
    @Attribute(.unique) var id: UUID
    var goalID: UUID
    /// 4, 8 or 12, counted from `roadmapStart`.
    var week: Int
    var roadmapStart: Date
    var dueDate: Date
    /// "e1rm_kg", "body_mass_kg", "body_fat_pct" or "sessions_per_week".
    var metric: String
    var target: Double
    /// The metric's value when this target was set, and when.
    var fromValue: Double
    var setAt: Date
    /// "active" or "superseded".
    var statusRaw: String
    var reasonCode: String
    var reasonText: String
    var evidence: [String] = []
    var principle: String
    var proposalID: UUID?

    init(id: UUID = UUID(), goalID: UUID, week: Int, roadmapStart: Date, dueDate: Date, metric: String, target: Double,
         fromValue: Double, setAt: Date, reason: CoachReason, proposalID: UUID?) {
        self.id = id
        self.goalID = goalID
        self.week = week
        self.roadmapStart = roadmapStart
        self.dueDate = dueDate
        self.metric = metric
        self.target = target
        self.fromValue = fromValue
        self.setAt = setAt
        self.statusRaw = "active"
        self.reasonCode = reason.code
        self.reasonText = reason.text
        self.evidence = reason.evidence
        self.principle = reason.principle
        self.proposalID = proposalID
    }

    var isActive: Bool { statusRaw == "active" }
    var why: CoachReason { CoachReason(code: reasonCode, text: reasonText, evidence: evidence, principle: principle) }
}
