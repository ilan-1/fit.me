import Foundation
import SwiftData

/// Catalog entry used for swaps and coaching context.
@Model
final class Exercise {
    @Attribute(.unique) var id: UUID
    /// Stable key for seeding and matching ("db_shoulder_press").
    @Attribute(.unique) var key: String
    var name: String
    /// "squat", "hinge", "vertical_push", "horizontal_pull"…
    var movementPattern: String
    var equipment: [String]
    /// One-arm or one-leg: load is the single dumbbell, reps are per side.
    var isPerSide: Bool
    var isBodyweight: Bool
    var cue: String
    /// Keys of valid alternatives, filtered by equipment when offered.
    var alternativeKeys: [String]

    init(
        id: UUID = UUID(),
        key: String,
        name: String,
        movementPattern: String,
        equipment: [String],
        isPerSide: Bool = false,
        isBodyweight: Bool = false,
        cue: String = "",
        alternativeKeys: [String] = []
    ) {
        self.id = id
        self.key = key
        self.name = name
        self.movementPattern = movementPattern
        self.equipment = equipment
        self.isPerSide = isPerSide
        self.isBodyweight = isBodyweight
        self.cue = cue
        self.alternativeKeys = alternativeKeys
    }
}

/// The overall goal agreed in onboarding. Reached goals stay in history.
@Model
final class Goal {
    @Attribute(.unique) var id: UUID
    var statement: String
    var exerciseKey: String?
    var targetLoadKg: Double?
    var targetReps: Int?
    var startDate: Date
    var reviewDate: Date
    var statusRaw: String

    init(
        id: UUID = UUID(),
        statement: String,
        exerciseKey: String? = nil,
        targetLoadKg: Double? = nil,
        targetReps: Int? = nil,
        startDate: Date,
        reviewDate: Date,
        status: GoalStatus = .active
    ) {
        self.id = id
        self.statement = statement
        self.exerciseKey = exerciseKey
        self.targetLoadKg = targetLoadKg
        self.targetReps = targetReps
        self.startDate = startDate
        self.reviewDate = reviewDate
        self.statusRaw = status.rawValue
    }

    var status: GoalStatus {
        get { GoalStatus(rawValue: statusRaw) ?? .active }
        set { statusRaw = newValue.rawValue }
    }
}

struct SportHabit: Codable, Hashable {
    var name: String
    /// ISO weekdays, 1 = Monday.
    var usualDays: [Int]
    /// Main sport the gym fits around, or a side activity.
    var isMain: Bool
}

/// Weekly schedule agreed in onboarding.
@Model
final class Schedule {
    var gymDaysPerWeek: Int
    /// ISO weekdays, 1 = Monday.
    var preferredDays: [Int]
    var sessionLengthMin: Int
    var otherSports: [SportHabit]

    init(gymDaysPerWeek: Int, preferredDays: [Int], sessionLengthMin: Int, otherSports: [SportHabit] = []) {
        self.gymDaysPerWeek = gymDaysPerWeek
        self.preferredDays = preferredDays
        self.sessionLengthMin = sessionLengthMin
        self.otherSports = otherSports
    }

    /// Sessions per week that make a week count for the streak: gym days plus usual sport days.
    var weeklySessionTarget: Int {
        gymDaysPerWeek + otherSports.reduce(0) { $0 + $1.usualDays.count }
    }
}

struct LoadStep: Codable, Hashable {
    var equipment: String
    var stepKg: Double
}

/// Available equipment and load steps, set during onboarding.
@Model
final class EquipmentProfile {
    var name: String
    var equipment: [String]
    var loadSteps: [LoadStep]

    init(name: String, equipment: [String], loadSteps: [LoadStep]) {
        self.name = name
        self.equipment = equipment
        self.loadSteps = loadSteps
    }

    func step(for equipment: [String]) -> Double {
        loadSteps.first { equipment.contains($0.equipment) }?.stepKg ?? 2.5
    }
}

/// A pain restriction. Blocks load suggestions until the user clears it.
@Model
final class Restriction {
    @Attribute(.unique) var id: UUID
    var exerciseKey: String
    var reason: String
    var startDate: Date
    var clearedDate: Date?

    init(id: UUID = UUID(), exerciseKey: String, reason: String = "pain", startDate: Date = .now) {
        self.id = id
        self.exerciseKey = exerciseKey
        self.reason = reason
        self.startDate = startDate
    }

    var isActive: Bool { clearedDate == nil }
}

/// The "About you" profile the coach writes in onboarding; the user can edit it.
@Model
final class Profile {
    var aboutYou: String
    var experienceLevel: String
    var createdAt: Date

    init(aboutYou: String, experienceLevel: String, createdAt: Date = .now) {
        self.aboutYou = aboutYou
        self.experienceLevel = experienceLevel
        self.createdAt = createdAt
    }
}
