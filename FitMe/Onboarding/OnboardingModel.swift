import Foundation
import SwiftData

/// Onboarding as it stands: the answers so far, and when it was finished. Saved after every
/// answer so a user who quits halfway resumes where they stopped. Once finished, only the date
/// stays: the answers live in the profile, the schedule and the body measurements.
@Model
final class OnboardingRecord {
    var startedAt: Date
    var completedAt: Date?
    /// `OnboardingAnswers`, as JSON.
    var answersData: Data?

    init(startedAt: Date = .now) {
        self.startedAt = startedAt
    }

    var answers: OnboardingAnswers {
        get { answersData.flatMap { try? JSONDecoder().decode(OnboardingAnswers.self, from: $0) } ?? OnboardingAnswers() }
        set { answersData = try? JSONEncoder().encode(newValue) }
    }
}

enum Gender: String, CaseIterable, Codable {
    case male, female, other

    var label: String {
        switch self {
        case .male: "Male"
        case .female: "Female"
        case .other: "Other or rather not say"
        }
    }
}

enum TrainingExperience: String, CaseIterable, Codable {
    case new = "new"
    case underSixMonths = "under_6_months"
    case sixTo24Months = "6_to_24_months"
    case overTwoYears = "over_2_years"

    var label: String {
        switch self {
        case .new: "New to the gym"
        case .underSixMonths: "Less than 6 months"
        case .sixTo24Months: "6 months to 2 years"
        case .overTwoYears: "More than 2 years"
        }
    }

    var detail: String {
        switch self {
        case .new: "I'll learn the lifts as I go"
        case .underSixMonths: "I know a few lifts"
        case .sixTo24Months: "I train fairly regularly"
        case .overTwoYears: "I know my numbers"
        }
    }
}

enum MainGoal: String, CaseIterable, Codable {
    case buildMuscle = "build_muscle"
    case getStronger = "get_stronger"
    case loseFat = "lose_fat"
    case stayFit = "stay_fit"

    var label: String {
        switch self {
        case .buildMuscle: "Build muscle"
        case .getStronger: "Get stronger"
        case .loseFat: "Lose fat"
        case .stayFit: "Stay fit and consistent"
        }
    }

    var detail: String {
        switch self {
        case .buildMuscle: "More size, better shape"
        case .getStronger: "Lift heavier on the big lifts"
        case .loseFat: "Lean out and keep the muscle"
        case .stayFit: "A habit that sticks"
        }
    }
}

/// The short onboarding: seven questions, one per screen. Height is asked in feet and inches
/// and stored in centimetres; weight is in kg.
struct OnboardingAnswers: Codable, Equatable {
    var name = ""
    var gender: Gender?
    var heightFeet = 5
    var heightInches = 8
    var weightKg: Double = 70
    var experience: TrainingExperience?
    var daysPerWeek = 3
    var goal: MainGoal?
    /// The question the user is on, so a restart resumes there.
    var step = 0

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var heightCm: Double { ((Double(heightFeet) * 12 + Double(heightInches)) * 2.54 * 10).rounded() / 10 }

    static func feetAndInches(cm: Double) -> (feet: Int, inches: Int) {
        let total = Int((cm / 2.54).rounded())
        return (total / 12, total % 12)
    }

    /// The answers to show when changing them later: what the app knows now, which can be newer than
    /// what was typed at setup (a logged weight, an import, a schedule from the coach).
    static func current(profile: Profile, schedule: Schedule?, weightKg: Double?) -> OnboardingAnswers {
        var a = OnboardingAnswers()
        if !profile.name.isEmpty { a.name = profile.name }
        if let gender = Gender(rawValue: profile.gender) { a.gender = gender }
        if let cm = profile.heightCm { (a.heightFeet, a.heightInches) = feetAndInches(cm: cm) }
        if let weightKg { a.weightKg = weightKg }
        if let experience = TrainingExperience.allCases.first(where: { $0.label == profile.experienceLevel }) { a.experience = experience }
        if let schedule { a.daysPerWeek = schedule.gymDaysPerWeek }
        return a
    }

    /// Whether every answer is the same, whichever question the user is on.
    func sameAnswers(as other: OnboardingAnswers) -> Bool {
        var a = self, b = other
        a.name = trimmedName
        b.name = other.trimmedName
        a.step = 0
        b.step = 0
        return a == b
    }

    /// The About you text the coach starts from. It leaves out the name, which is never sent.
    var aboutYou: String {
        var parts: [String] = []
        if let gender, gender != .other { parts.append(gender.label) }
        parts.append("\(heightFeet) ft \(heightInches) in (\(Int(heightCm.rounded())) cm), \(Load.kg(weightKg))")
        var text = parts.joined(separator: ". ") + "."
        if let experience { text += " Gym experience: \(experience.label.lowercased())." }
        if let goal { text += " Main goal: \(goal.label.lowercased())." }
        text += " Wants \(daysPerWeek) gym days a week."
        return text
    }

    /// Whether About you is still the text above, from any earlier answers, and not the user's or the
    /// coach's own words.
    static func wroteAboutYou(_ text: String) -> Bool {
        let pattern = #"^((male|female)\. )?\d+ ft \d+ in \(\d+ cm\), [\d.,]+ kg\.( Gym experience: [^.]+\.)?( Main goal: [^.]+\.)? Wants \d gym days a week\.$"#
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Gym days spread through the week (ISO weekdays, 1 = Monday) until the user or the coach picks others.
    static func defaultDays(_ count: Int) -> [Int] {
        switch count {
        case ...1: [1]
        case 2: [1, 4]
        case 3: [1, 3, 5]
        case 4: [1, 2, 4, 5]
        case 5: [1, 2, 3, 5, 6]
        default: [1, 2, 3, 4, 5, 6]
        }
    }
}

/// One onboarding screen.
enum OnboardingQuestion: Int, CaseIterable {
    case name, gender, height, weight, experience, days

    var title: String {
        switch self {
        case .name: "What should we call you?"
        case .gender: "What's your gender?"
        case .height: "How tall are you?"
        case .weight: "What do you weigh?"
        case .experience: "How long have you trained in a gym?"
        case .days: "How many gym days a week?"
        }
    }

    var detail: String? {
        switch self {
        case .name: nil
        case .gender: "Helps the coach pick starting weights."
        case .height, .weight: "You can change it later in Settings."
        case .experience: nil
        case .days: "The coach spreads them through your week."
        }
    }

    func isAnswered(_ a: OnboardingAnswers) -> Bool {
        switch self {
        case .name: !a.trimmedName.isEmpty
        case .gender: a.gender != nil
        case .height, .weight, .days: true
        case .experience: a.experience != nil
        }
    }
}

/// The equipment words, readable off the main actor (the catalog itself is main-actor bound).
enum ExerciseCatalogVocabulary {
    static let equipment: Set<String> = [
        "barbell", "rack", "bench", "dumbbells", "cable", "machines", "pull_up_bar", "kettlebells", "bands", "bodyweight",
    ]
}
