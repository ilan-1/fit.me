import Foundation
import HealthKit
import Observation

/// Today's recovery signals compared with the user's own 28-day baseline.
struct RecoverySnapshot: Equatable {
    var sleepHours: Double?
    var restingHR: Double?
    var restingHRBaseline: Double?
    var hrv: Double?
    var hrvBaseline: Double?
    var stepsToday: Double?
    var activeEnergyToday: Double?
    var bodyMassKg: Double?
    var bodyFatPercent: Double?
    var vo2Max: Double?

    var flags: [Metrics.RecoveryFlag] {
        Metrics.recoveryFlags(sleepHours: sleepHours, restingHR: restingHR, restingHRBaseline: restingHRBaseline,
                              hrv: hrv, hrvBaseline: hrvBaseline)
    }

    var isEmpty: Bool { sleepHours == nil && restingHR == nil && hrv == nil && stepsToday == nil }
}

/// A workout from Apple Health, flattened for import into the journal.
/// One day of recovery data from Apple Health.
struct DayRecovery: Equatable {
    var date: Date
    var sleepHours: Double?
    var restingHR: Double?
    var hrv: Double?
    var steps: Double?
}

/// What the coach's tools read from Apple Health; a fixture stands in for it in tests.
@MainActor
protocol CoachHealthSource {
    var recovery: RecoverySnapshot { get }
    func dailyRecovery(days: Int, now: Date) async -> [DayRecovery]
}

struct ImportedWorkout: Equatable {
    var healthKitID: String
    var activityName: String
    var start: Date
    var end: Date
    var durationMin: Int
    var activeEnergyKcal: Double?
    var avgHeartRate: Double?
    var maxHeartRate: Double?
}

/// Reads Apple Health on the phone. Apple Health is the only health source:
/// Fitbit and other wearables reach Fit.me by syncing into it. Read only, and only
/// the types the coach uses. Any type the user refuses is treated as unknown.
@MainActor
@Observable
final class HealthService: CoachHealthSource {
    enum State: Equatable {
        case unavailable
        case notAsked
        case asked
        case failed(String)
    }

    private(set) var state: State
    private(set) var recovery = RecoverySnapshot()
    private let store = HKHealthStore()

    /// Kept in UserDefaults because HealthKit never reveals whether read access was granted.
    private static let askedKey = "health.askedForAccess"

    init() {
        if !HKHealthStore.isHealthDataAvailable() {
            state = .unavailable
        } else {
            state = UserDefaults.standard.bool(forKey: Self.askedKey) ? .asked : .notAsked
        }
    }

    static var readTypes: Set<HKObjectType> {
        [
            HKObjectType.workoutType(),
            HKCategoryType(.sleepAnalysis),
            HKQuantityType(.restingHeartRate),
            HKQuantityType(.heartRateVariabilitySDNN),
            HKQuantityType(.heartRate),
            HKQuantityType(.stepCount),
            HKQuantityType(.activeEnergyBurned),
            HKQuantityType(.bodyMass),
            HKQuantityType(.bodyFatPercentage),
            HKQuantityType(.vo2Max),
        ]
    }

    func requestAccess() async {
        guard state != .unavailable else { return }
        do {
            try await store.requestAuthorization(toShare: [], read: Self.readTypes)
            UserDefaults.standard.set(true, forKey: Self.askedKey)
            state = .asked
            await refresh()
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func refresh(now: Date = .now) async {
        guard state == .asked else { return }
        var snap = RecoverySnapshot()
        snap.sleepHours = try? await sleepHours(endingAround: now)
        let rhr = try? await dailyAverages(.restingHeartRate, unit: .count().unitDivided(by: .minute()), days: 29, now: now)
        snap.restingHR = rhr?.today
        snap.restingHRBaseline = rhr?.baseline
        let hrv = try? await dailyAverages(.heartRateVariabilitySDNN, unit: .secondUnit(with: .milli), days: 29, now: now)
        snap.hrv = hrv?.today
        snap.hrvBaseline = hrv?.baseline
        snap.stepsToday = try? await sumToday(.stepCount, unit: .count(), now: now)
        snap.activeEnergyToday = try? await sumToday(.activeEnergyBurned, unit: .kilocalorie(), now: now)
        snap.bodyMassKg = try? await latest(.bodyMass, unit: .gramUnit(with: .kilo))
        snap.bodyFatPercent = (try? await latest(.bodyFatPercentage, unit: .percent())).map { $0 * 100 }
        snap.vo2Max = try? await latest(.vo2Max, unit: HKUnit(from: "ml/kg*min"))
        recovery = snap
    }

    // MARK: Daily history

    /// One row per day, oldest first, for the coach's recovery tool.
    func dailyRecovery(days: Int, now: Date = .now) async -> [DayRecovery] {
        guard state == .asked else { return [] }
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let bpm = HKUnit.count().unitDivided(by: .minute())
        let rhr = (try? await dailySeries(.restingHeartRate, unit: bpm, days: days, now: now, sum: false)) ?? [:]
        let hrv = (try? await dailySeries(.heartRateVariabilitySDNN, unit: .secondUnit(with: .milli), days: days, now: now, sum: false)) ?? [:]
        let steps = (try? await dailySeries(.stepCount, unit: .count(), days: days, now: now, sum: true)) ?? [:]
        var out: [DayRecovery] = []
        for back in (0..<days).reversed() {
            guard let day = cal.date(byAdding: .day, value: -back, to: today) else { continue }
            let end = back == 0 ? now : cal.date(byAdding: .hour, value: 12, to: day)!
            let sleep = try? await sleepHours(endingAround: end)
            out.append(DayRecovery(date: day, sleepHours: sleep, restingHR: rhr[day], hrv: hrv[day], steps: steps[day]))
        }
        return out
    }

    /// Daily averages (or sums) by local day.
    private func dailySeries(_ id: HKQuantityTypeIdentifier, unit: HKUnit, days: Int, now: Date, sum: Bool) async throws -> [Date: Double] {
        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: -(days - 1), to: cal.startOfDay(for: now))!
        let predicate = HKQuery.predicateForSamples(withStart: start, end: now)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(id), predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate)]
        )
        var byDay: [Date: [Double]] = [:]
        for s in try await descriptor.result(for: store) {
            byDay[cal.startOfDay(for: s.startDate), default: []].append(s.quantity.doubleValue(for: unit))
        }
        return byDay.mapValues { sum ? $0.reduce(0, +) : $0.reduce(0, +) / Double($0.count) }
    }

    // MARK: Workouts

    func workouts(since start: Date, now: Date = .now) async throws -> [ImportedWorkout] {
        guard state == .asked else { return [] }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: now)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.workout(predicate)],
            sortDescriptors: [SortDescriptor(\.startDate)]
        )
        let workouts = try await descriptor.result(for: store)
        let bpm = HKUnit.count().unitDivided(by: .minute())
        return workouts.map { w in
            let hr = w.statistics(for: HKQuantityType(.heartRate))
            let energy = w.statistics(for: HKQuantityType(.activeEnergyBurned))
            return ImportedWorkout(
                healthKitID: w.uuid.uuidString,
                activityName: w.workoutActivityType.displayName,
                start: w.startDate,
                end: w.endDate,
                durationMin: max(1, Int(w.duration / 60)),
                activeEnergyKcal: energy?.sumQuantity()?.doubleValue(for: .kilocalorie()),
                avgHeartRate: hr?.averageQuantity()?.doubleValue(for: bpm),
                maxHeartRate: hr?.maximumQuantity()?.doubleValue(for: bpm)
            )
        }
    }

    // MARK: Queries

    /// Hours asleep in the night before `now` (6 PM yesterday to now), overlapping sources merged.
    private func sleepHours(endingAround now: Date) async throws -> Double? {
        let start = Calendar.current.startOfDay(for: now).addingTimeInterval(-6 * 3600)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: now)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis), predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate)]
        )
        let asleep = Set(HKCategoryValueSleepAnalysis.allAsleepValues.map(\.rawValue))
        let intervals = try await descriptor.result(for: store)
            .filter { asleep.contains($0.value) }
            .map { DateInterval(start: $0.startDate, end: $0.endDate) }
        guard !intervals.isEmpty else { return nil }
        return Self.mergedDuration(intervals) / 3600
    }

    /// Union length of possibly overlapping intervals, so two sources never double-count.
    nonisolated static func mergedDuration(_ intervals: [DateInterval]) -> TimeInterval {
        let sorted = intervals.sorted { $0.start < $1.start }
        var total: TimeInterval = 0
        var current: DateInterval?
        for i in sorted {
            if let c = current, i.start <= c.end {
                current = DateInterval(start: c.start, end: max(c.end, i.end))
            } else {
                if let c = current { total += c.duration }
                current = i
            }
        }
        if let c = current { total += c.duration }
        return total
    }

    /// Today's value and the average of daily values over the previous `days - 1` days.
    private func dailyAverages(_ id: HKQuantityTypeIdentifier, unit: HKUnit, days: Int, now: Date) async throws
        -> (today: Double?, baseline: Double?) {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let start = cal.date(byAdding: .day, value: -(days - 1), to: today)!
        let predicate = HKQuery.predicateForSamples(withStart: start, end: now)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(id), predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate)]
        )
        let samples = try await descriptor.result(for: store)
        var byDay: [Date: [Double]] = [:]
        for s in samples {
            byDay[cal.startOfDay(for: s.startDate), default: []].append(s.quantity.doubleValue(for: unit))
        }
        let avg: ([Double]) -> Double = { $0.reduce(0, +) / Double($0.count) }
        let todayValue = byDay[today].map(avg)
        let past = byDay.filter { $0.key < today }.values.map(avg)
        // A baseline needs about a week of data to mean anything.
        let baseline = past.count >= 7 ? avg(past) : nil
        return (todayValue, baseline)
    }

    private func sumToday(_ id: HKQuantityTypeIdentifier, unit: HKUnit, now: Date) async throws -> Double? {
        let predicate = HKQuery.predicateForSamples(withStart: Calendar.current.startOfDay(for: now), end: now)
        let descriptor = HKStatisticsQueryDescriptor(
            predicate: .quantitySample(type: HKQuantityType(id), predicate: predicate),
            options: .cumulativeSum
        )
        return try await descriptor.result(for: store)?.sumQuantity()?.doubleValue(for: unit)
    }

    private func latest(_ id: HKQuantityTypeIdentifier, unit: HKUnit) async throws -> Double? {
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(id), predicate: nil)],
            sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)],
            limit: 1
        )
        return try await descriptor.result(for: store).first?.quantity.doubleValue(for: unit)
    }
}

extension HKWorkoutActivityType {
    /// Plain names for the activities people most often log.
    var displayName: String {
        switch self {
        case .running: "Running"
        case .walking: "Walking"
        case .hiking: "Hiking"
        case .cycling: "Cycling"
        case .swimming: "Swimming"
        case .soccer: "Football"
        case .basketball: "Basketball"
        case .tennis: "Tennis"
        case .badminton: "Badminton"
        case .cricket: "Cricket"
        case .climbing: "Climbing"
        case .yoga: "Yoga"
        case .pilates: "Pilates"
        case .rowing: "Rowing"
        case .elliptical: "Elliptical"
        case .highIntensityIntervalTraining: "HIIT"
        case .traditionalStrengthTraining: "Strength training"
        case .functionalStrengthTraining: "Functional strength"
        case .coreTraining: "Core training"
        case .martialArts: "Martial arts"
        case .boxing: "Boxing"
        case .dance: "Dance"
        case .mixedCardio: "Cardio"
        default: "Workout"
        }
    }
}
