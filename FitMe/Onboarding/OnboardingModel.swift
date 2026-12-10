import Foundation
import SwiftData

/// The onboarding conversation as it stands, saved after every turn so a user who
/// quits halfway resumes where they stopped. The transcript stays on the phone;
/// only the About you profile it produces goes with later coach requests.
@Model
final class OnboardingRecord {
    var startedAt: Date
    var completedAt: Date?
    var stageRaw: String
    var transcriptData: Data
    var factsData: Data
    /// The last plan proposal shown, if any.
    var proposalData: Data?

    init(startedAt: Date = .now) {
        self.startedAt = startedAt
        self.stageRaw = OnboardingStage.health.rawValue
        self.transcriptData = Data("[]".utf8)
        self.factsData = Data("{}".utf8)
    }

    var stage: OnboardingStage {
        get { OnboardingStage(rawValue: stageRaw) ?? .health }
        set { stageRaw = newValue.rawValue }
    }

    var transcript: [OnboardingMessage] {
        get { (try? JSONDecoder().decode([OnboardingMessage].self, from: transcriptData)) ?? [] }
        set { transcriptData = (try? JSONEncoder().encode(newValue)) ?? Data("[]".utf8) }
    }

    var facts: OnboardingFacts {
        get { (try? JSONDecoder().decode(OnboardingFacts.self, from: factsData)) ?? OnboardingFacts() }
        set { factsData = (try? JSONEncoder().encode(newValue)) ?? Data("{}".utf8) }
    }

    var proposal: PlanProposal? {
        get { proposalData.flatMap { try? JSONDecoder().decode(PlanProposal.self, from: $0) } }
        set { proposalData = newValue.flatMap { try? JSONEncoder().encode($0) } }
    }
}

enum OnboardingStage: String, Codable {
    /// Asking for Apple Health access, before the conversation.
    case health
    case chat
    /// Showing a validated plan to accept or change.
    case proposal
    case done
}

struct OnboardingMessage: Codable, Equatable, Identifiable {
    enum Role: String, Codable {
        case coach
        case user
        /// Fixed app wording (safety lines, the Apple Health step). Shown like the coach, never written by the model.
        case app
    }

    var id = UUID()
    var role: Role
    var text: String
}

/// The six conversation topics after the Apple Health step (onboarding spec,
/// "Conversation topics"). The app owns this checklist; the model owns the talk.
enum OnboardingTopic: String, CaseIterable, Codable {
    case goal
    case training
    case week
    case gymTime
    case gym
    case health

    var title: String {
        switch self {
        case .goal: "You and your goal"
        case .training: "Training so far"
        case .week: "Your week now"
        case .gymTime: "Gym time"
        case .gym: "Your gym"
        case .health: "Health"
        }
    }
}

/// What the coach has learned so far. The model sends the whole object back each
/// turn; the app merges it and decides which topics are answered. A field the user
/// said they don't know is the string "unknown", never left empty.
struct OnboardingFacts: Codable, Equatable {
    struct BestLift: Codable, Equatable {
        var exercise: String
        var loadKg: Double?
        var reps: Int?
        var when: String?
        enum CodingKeys: String, CodingKey {
            case exercise, reps, when
            case loadKg = "load_kg"
        }
    }

    struct Sport: Codable, Equatable {
        var name: String
        /// "main" or "side".
        var role: String?
        /// ISO weekdays, 1 = Monday.
        var days: [Int]?
        var season: String?
        var nextEvent: String?
        enum CodingKeys: String, CodingKey {
            case name, role, days, season
            case nextEvent = "next_event"
        }
    }

    // You and your goal
    var goalInWords: String?
    var successMeasure: String?
    var timeframe: String?
    var secondaryGoal: String?
    // Training so far
    /// "new", "under_6_months", "6_to_24_months", "over_2_years" or "unknown".
    var experience: String?
    var trainingNow: String?
    var timeSinceRegular: String?
    var bestLifts: [BestLift]?
    var startingLoadsNote: String?
    // Your week now
    var weeklyRoutine: String?
    var otherSports: [Sport]?
    // Gym time
    var gymDaysPerWeek: Int?
    var preferredDays: [Int]?
    var sessionLengthMin: Int?
    var fitAroundSport: String?
    var shortSessionPreference: String?
    /// Cardio in the gym, in the user's words ("10 min on the bike after", "none, I run").
    var cardioPreference: String?
    // Your gym
    var gymPlace: String?
    var equipment: [String]?
    var dumbbellStepKg: Double?
    var plateStepKg: Double?
    var twoPlacesNote: String?
    // Health
    var healthAnswered: Bool?
    var medicalFlag: Bool?
    var medicalNote: String?
    var painfulMovements: String?
    var avoidExercises: [String]?
    var likes: String?
    var dislikes: String?

    enum CodingKeys: String, CodingKey {
        case goalInWords = "goal_in_words"
        case successMeasure = "success_measure"
        case timeframe
        case secondaryGoal = "secondary_goal"
        case experience
        case trainingNow = "training_now"
        case timeSinceRegular = "time_since_regular"
        case bestLifts = "best_lifts"
        case startingLoadsNote = "starting_loads_note"
        case weeklyRoutine = "weekly_routine"
        case otherSports = "other_sports"
        case gymDaysPerWeek = "gym_days_per_week"
        case preferredDays = "preferred_days"
        case sessionLengthMin = "session_length_min"
        case fitAroundSport = "fit_around_sport"
        case shortSessionPreference = "short_session_preference"
        case cardioPreference = "cardio_preference"
        case gymPlace = "gym_place"
        case equipment
        case dumbbellStepKg = "dumbbell_step_kg"
        case plateStepKg = "plate_step_kg"
        case twoPlacesNote = "two_places_note"
        case healthAnswered = "health_answered"
        case medicalFlag = "medical_flag"
        case medicalNote = "medical_note"
        case painfulMovements = "painful_movements"
        case avoidExercises = "avoid_exercises"
        case likes, dislikes
    }

    /// Whether a topic has an answer, or an explicit "don't know".
    func isAnswered(_ topic: OnboardingTopic) -> Bool {
        switch topic {
        case .goal: return Self.has(goalInWords)
        case .training: return Self.has(experience)
        case .week: return Self.has(weeklyRoutine)
        case .gymTime: return gymDaysPerWeek != nil && sessionLengthMin != nil
        case .gym: return !(equipment ?? []).isEmpty
        case .health: return healthAnswered == true
        }
    }

    var openTopics: [OnboardingTopic] { OnboardingTopic.allCases.filter { !isAnswered($0) } }
    var isComplete: Bool { openTopics.isEmpty }

    /// Takes the model's latest view of the facts. A value the model leaves out keeps
    /// what was known; lists are replaced, so the user can correct them.
    func merged(with new: OnboardingFacts) -> OnboardingFacts {
        func pick<T>(_ a: T?, _ b: T?) -> T? { b ?? a }
        func text(_ a: String?, _ b: String?) -> String? { Self.has(b) ? b : a }
        var m = self
        m.goalInWords = text(goalInWords, new.goalInWords)
        m.successMeasure = text(successMeasure, new.successMeasure)
        m.timeframe = text(timeframe, new.timeframe)
        m.secondaryGoal = text(secondaryGoal, new.secondaryGoal)
        m.experience = text(experience, new.experience)
        m.trainingNow = text(trainingNow, new.trainingNow)
        m.timeSinceRegular = text(timeSinceRegular, new.timeSinceRegular)
        m.bestLifts = pick(bestLifts, new.bestLifts)
        m.startingLoadsNote = text(startingLoadsNote, new.startingLoadsNote)
        m.weeklyRoutine = text(weeklyRoutine, new.weeklyRoutine)
        m.otherSports = pick(otherSports, new.otherSports)
        m.gymDaysPerWeek = pick(gymDaysPerWeek, new.gymDaysPerWeek).map { min(max($0, 1), 6) }
        m.preferredDays = pick(preferredDays, new.preferredDays)?.filter { (1...7).contains($0) }
        m.sessionLengthMin = pick(sessionLengthMin, new.sessionLengthMin).map { min(max($0, 15), 150) }
        m.fitAroundSport = text(fitAroundSport, new.fitAroundSport)
        m.shortSessionPreference = text(shortSessionPreference, new.shortSessionPreference)
        m.cardioPreference = text(cardioPreference, new.cardioPreference)
        m.gymPlace = text(gymPlace, new.gymPlace)
        m.equipment = pick(equipment, new.equipment)?.filter { ExerciseCatalogVocabulary.equipment.contains($0) }
        m.dumbbellStepKg = pick(dumbbellStepKg, new.dumbbellStepKg)
        m.plateStepKg = pick(plateStepKg, new.plateStepKg)
        m.twoPlacesNote = text(twoPlacesNote, new.twoPlacesNote)
        m.healthAnswered = pick(healthAnswered, new.healthAnswered)
        m.medicalFlag = pick(medicalFlag, new.medicalFlag)
        m.medicalNote = text(medicalNote, new.medicalNote)
        m.painfulMovements = text(painfulMovements, new.painfulMovements)
        m.avoidExercises = pick(avoidExercises, new.avoidExercises)
        m.likes = text(likes, new.likes)
        m.dislikes = text(dislikes, new.dislikes)
        return m
    }

    static func has(_ s: String?) -> Bool {
        guard let s else { return false }
        return !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// The equipment words, readable off the main actor (the catalog itself is main-actor bound).
enum ExerciseCatalogVocabulary {
    static let equipment: Set<String> = [
        "barbell", "rack", "bench", "dumbbells", "cable", "machines", "pull_up_bar", "kettlebells", "bands", "bodyweight",
    ]
}
