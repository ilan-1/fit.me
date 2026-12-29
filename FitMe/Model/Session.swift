import Foundation
import SwiftData

/// One planned or logged day of activity: a coached gym session, another sport,
/// or a rest day. One list feeds the week view, streaks and load management.
@Model
final class Session {
    @Attribute(.unique) var id: UUID
    /// Start of the local day the session belongs to.
    var date: Date
    var kindRaw: String
    /// Any sport, for activities only ("Running", "Football").
    var activityType: String?
    var title: String
    /// Why this session, in the coach's words ("Monday was legs, so today…").
    var summary: String
    var statusRaw: String
    var sourceRaw: String
    var startedAt: Date?
    var endedAt: Date?
    var plannedDurationMin: Int
    /// Actual minutes once finished, or imported duration.
    var durationMin: Int?
    /// Session rating 1–10, asked after any session.
    var effort: Int?
    // Health summary, filled from Apple Health when available.
    var avgHeartRate: Double?
    var maxHeartRate: Double?
    var activeEnergyKcal: Double?
    /// HealthKit workout UUIDs merged into this session, so re-imports never duplicate.
    var healthKitWorkoutIDs: [String]
    /// Imported activities can be hidden but are never deleted.
    var isHidden: Bool
    /// Set while a started workout is paused.
    var pausedAt: Date?
    /// Seconds spent paused before `pausedAt`, left out of the workout's duration.
    var pausedSeconds: Int = 0

    @Relationship(deleteRule: .cascade, inverse: \ExerciseEntry.session)
    var entries: [ExerciseEntry]

    var week: TrainingWeek?

    init(
        id: UUID = UUID(),
        date: Date,
        kind: SessionKind,
        title: String,
        summary: String = "",
        activityType: String? = nil,
        status: SessionStatus = .planned,
        source: SessionSource = .plan,
        plannedDurationMin: Int = 45
    ) {
        self.id = id
        self.date = Calendar.current.startOfDay(for: date)
        self.kindRaw = kind.rawValue
        self.activityType = activityType
        self.title = title
        self.summary = summary
        self.statusRaw = status.rawValue
        self.sourceRaw = source.rawValue
        self.plannedDurationMin = plannedDurationMin
        self.healthKitWorkoutIDs = []
        self.isHidden = false
        self.entries = []
    }

    var kind: SessionKind {
        get { SessionKind(rawValue: kindRaw) ?? .gym }
        set { kindRaw = newValue.rawValue }
    }

    var status: SessionStatus {
        get { SessionStatus(rawValue: statusRaw) ?? .planned }
        set { statusRaw = newValue.rawValue }
    }

    var source: SessionSource {
        get { SessionSource(rawValue: sourceRaw) ?? .plan }
        set { sourceRaw = newValue.rawValue }
    }

    /// Planned, and its day has passed.
    func isMissed(on now: Date = AppClock.now) -> Bool {
        kind == .gym && status == .planned && date < JournalCalendar.calendar.startOfDay(for: now)
    }

    var isPaused: Bool { status == .inProgress && pausedAt != nil }

    /// Time trained so far, without pauses.
    func activeSeconds(at date: Date) -> TimeInterval {
        guard let startedAt else { return 0 }
        let end = endedAt ?? date
        let pausing = pausedAt.map { max(0, end.timeIntervalSince($0)) } ?? 0
        return max(0, end.timeIntervalSince(startedAt) - Double(pausedSeconds) - pausing)
    }

    /// Pre-workout, strength, cardio, then post-workout; by order within each.
    var orderedEntries: [ExerciseEntry] {
        entries.sorted { ($0.block.rank, $0.order) < ($1.block.rank, $1.order) }
    }

    func entries(in block: SessionBlock) -> [ExerciseEntry] { orderedEntries.filter { $0.block == block } }

    /// The blocks this session has, in order.
    var blocks: [SessionBlock] { SessionBlock.allCases.filter { b in entries.contains { $0.block == b } } }

    var strengthEntries: [ExerciseEntry] { orderedEntries.filter(\.isStrength) }

    /// Planned cardio minutes, for the Today and Plan summaries.
    var cardioMinutes: Int {
        entries(in: .cardio).flatMap(\.sets).reduce(0) { $0 + $1.targetSeconds } / 60
    }

    var allSets: [WorkoutSet] { orderedEntries.flatMap(\.orderedSets) }
}

/// A week of the plan. Each week states how it moves toward the active goal.
@Model
final class TrainingWeek {
    @Attribute(.unique) var id: UUID
    /// Monday of the week.
    var startDate: Date
    /// How this week progresses toward the goal.
    var focus: String
    /// Block phase set when the coach plans the week: "accumulate", "deload" or "test" (step 7).
    var phaseRaw: String?
    /// When the coach last planned this week.
    var plannedAt: Date?

    @Relationship(deleteRule: .cascade, inverse: \Session.week)
    var sessions: [Session]

    init(id: UUID = UUID(), startDate: Date, focus: String) {
        self.id = id
        self.startDate = startDate
        self.focus = focus
        self.sessions = []
    }

    var phase: WeekPhase { phaseRaw.flatMap(WeekPhase.init(rawValue:)) ?? .accumulate }
}

/// Where a week sits in a training block.
enum WeekPhase: String, Codable, CaseIterable {
    /// A normal training week: progress loads or reps.
    case accumulate
    /// An easier week: about half the sets, same or a little less load.
    case deload
    /// Testing a top set on a key lift.
    case test

    var label: String {
        switch self {
        case .accumulate: "Build"
        case .deload: "Deload"
        case .test: "Test"
        }
    }
}
