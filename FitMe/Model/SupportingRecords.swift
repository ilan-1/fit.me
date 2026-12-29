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
    /// Main muscle group (`MuscleGroup`). Empty on rows saved before the library; read `muscleGroup`.
    var muscleRaw: String = ""
    /// Made by the user in the library. The coach never plans these.
    var isCustom: Bool = false
    /// `ExerciseKind`. Rows saved before cardio and stretches are strength.
    var kindRaw: String = ExerciseKind.strength.rawValue

    init(
        id: UUID = UUID(),
        key: String,
        name: String,
        movementPattern: String,
        equipment: [String],
        isPerSide: Bool = false,
        isBodyweight: Bool = false,
        cue: String = "",
        alternativeKeys: [String] = [],
        muscle: MuscleGroup? = nil,
        isCustom: Bool = false,
        kind: ExerciseKind = .strength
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
        self.muscleRaw = muscle?.rawValue ?? ""
        self.isCustom = isCustom
        self.kindRaw = kind.rawValue
    }

    var kind: ExerciseKind {
        get { ExerciseKind(rawValue: kindRaw) ?? .strength }
        set { kindRaw = newValue.rawValue }
    }

    var muscleGroup: MuscleGroup {
        get { MuscleGroup(rawValue: muscleRaw) ?? MuscleGroup.from(pattern: movementPattern) }
        set { muscleRaw = newValue.rawValue }
    }
}

/// A goal the user works toward; up to five are active at once. Reached and replaced goals stay in history.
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
    /// "lift", "body" or "consistency" (onboarding spec, "From answers to the goal").
    var kindRaw: String = GoalKind.lift.rawValue
    /// Body measure goals: "body_mass" or "body_fat", and the change wanted (negative to lose).
    var bodyMetric: String?
    var targetChange: Double?
    /// Consistency goals: weeks in a row that meet the schedule.
    var targetWeeks: Int?
    /// One line on why this target, shown on the goal card.
    var reason: String = ""
    /// The goal as the user said it.
    var userWords: String = ""
    /// Shapes exercise choice; only the primary target drives progression.
    var secondary: String = ""
    /// Order among the active goals (up to five): the lowest is the main goal, the one the roadmap
    /// checkpoints and weekly planning follow.
    var rank: Int = 0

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

    var kind: GoalKind {
        get { GoalKind(rawValue: kindRaw) ?? .lift }
        set { kindRaw = newValue.rawValue }
    }
}

enum GoalKind: String, Codable {
    case lift
    case body
    case consistency
}

struct SportHabit: Codable, Hashable {
    var name: String
    /// ISO weekdays, 1 = Monday.
    var usualDays: [Int]
    /// Main sport the gym fits around, or a side activity.
    var isMain: Bool
}

/// The weekly target that held for the weeks before one.
struct EarlierTarget: Codable, Hashable {
    var before: Date
    var sessions: Int
}

/// Weekly schedule agreed in onboarding.
@Model
final class Schedule {
    /// The gym days as ISO weekdays, 1 = Monday.
    var preferredDays: [Int]
    var sessionLengthMin: Int
    var otherSports: [SportHabit]
    /// Targets from before the schedule changed, oldest first, so a change never rewrites past weeks' streak.
    var earlierTargets: [EarlierTarget] = []

    init(preferredDays: [Int], sessionLengthMin: Int, otherSports: [SportHabit] = []) {
        self.preferredDays = preferredDays
        self.sessionLengthMin = sessionLengthMin
        self.otherSports = otherSports
    }

    var gymDaysPerWeek: Int { preferredDays.count }

    static let weekdays = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    /// "Mon, Wed, Fri" for ISO weekdays.
    static func names(_ days: [Int]) -> String {
        days.sorted().compactMap { weekdays.indices.contains($0 - 1) ? weekdays[$0 - 1] : nil }.joined(separator: ", ")
    }
    var dayNames: String { Self.names(preferredDays) }

    /// Sessions per week that make a week count for the streak: gym days plus usual sport days.
    var weeklySessionTarget: Int {
        gymDaysPerWeek + otherSports.reduce(0) { $0 + $1.usualDays.count }
    }

    /// The target that held in the week starting on `week`.
    func target(inWeek week: Date) -> Int {
        earlierTargets.first { week < $0.before }?.sessions ?? weeklySessionTarget
    }

    /// Changes the gym days or sports, keeping the old target for the weeks before this one.
    func changeTarget(in now: Date, _ change: () -> Void) {
        let old = weeklySessionTarget
        change()
        let week = JournalCalendar.weekStart(for: now)
        guard weeklySessionTarget != old else { return }
        if let last = earlierTargets.last, last.before == week {
            // Changed again this week, or put back.
            if last.sessions == weeklySessionTarget { earlierTargets.removeLast() }
        } else {
            earlierTargets.append(EarlierTarget(before: week, sessions: old))
        }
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
    /// A doctor asked the user to take care. Never blocks; first weeks stay easy.
    var medicalFlag: Bool = false
    /// Only the user's own words about it.
    var medicalNote: String = ""
    /// Likes and dislikes, in the user's words.
    var preferences: String = ""
    /// Past best lifts with roughly when ("Bench 80 kg × 5, about a year ago").
    var pastBests: String = ""
    /// First name from onboarding, for "Hi Ilan" on Home. Stays on the phone: the coach never gets it.
    var name: String = ""
    /// "male", "female", "other" or "" when not said.
    var gender: String = ""
    var heightCm: Double?
    /// Only in journals from before body weight moved to `BodyMeasurement`; `tidyStoredData` empties it.
    var bodyMassKg: Double?

    /// The sample user's profile starts with this, so the app can tell it from a real one.
    static let samplePrefix = "Sample profile."
    var isSample: Bool { aboutYou.hasPrefix(Self.samplePrefix) }

    /// Free text about the user as the coach gets it: without their name, which is never sent.
    func withoutName(_ text: String) -> String { Self.withoutName(text, name: name) }

    /// Drops a leading "Ilan, " (how onboarding used to open About you) and calls the user
    /// "the user" anywhere else. Whole words with the same capitals only.
    static func withoutName(_ text: String, name: String) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return text }
        let word = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: name) + "(?![\\p{L}\\p{N}])"
        return text
            .replacingOccurrences(of: "^" + word + "[,.] *", with: "", options: .regularExpression)
            .replacingOccurrences(of: word, with: "the user", options: .regularExpression)
    }

    init(aboutYou: String, experienceLevel: String, createdAt: Date = .now) {
        self.aboutYou = aboutYou
        self.experienceLevel = experienceLevel
        self.createdAt = createdAt
    }
}
