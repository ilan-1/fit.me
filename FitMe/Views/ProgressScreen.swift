import SwiftData
import SwiftUI

/// Streak, goal progress, weekly volume and personal records, all computed on the phone.
struct ProgressScreen: View {
    @Environment(\.modelContext) private var context
    @Environment(HealthService.self) private var health
    @Query(sort: \Session.date) private var sessions: [Session]
    @Query private var exercises: [Exercise]
    @Query private var schedules: [Schedule]
    @AppStorage("progress.hideStreak") private var hideStreak = false

    private var journal: Journal { Journal(context: context) }
    private var samples: [Metrics.SetSample] { sessions.flatMap(\.samples) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    Text("Progress").font(Theme.Typography.largeTitle)
                    if !hideStreak { streakCard }
                    goalCard
                    volumeCard
                    recordsCard
                    if let kg = health.recovery.bodyMassKg {
                        HStack {
                            Text("Body weight").font(Theme.Typography.bodyStrong)
                            Spacer()
                            Text(Load.kg(kg)).font(Theme.Typography.dataStrong)
                        }
                        .card()
                    }
                    Toggle("Hide streaks", isOn: $hideStreak)
                        .padding(.horizontal, Theme.Spacing.xs)
                }
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.vertical, Theme.Spacing.xl)
            }
            .background(Theme.Palette.background)
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    // MARK: Cards

    private var streakCard: some View {
        let target = schedules.first?.weeklySessionTarget ?? 0
        let weeks = journal.sessionsDonePerWeek(weeks: 26, now: AppClock.now)
        let streak = Metrics.streak(sessionsDonePerWeek: weeks, weeklyTarget: target)
        return HStack(spacing: Theme.Spacing.l) {
            Text("\(streak)").font(Theme.Typography.dataHero).foregroundStyle(Theme.Palette.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("week streak").font(Theme.Typography.bodyStrong)
                Text("A week counts with \(target) sessions. Any sport counts, planned rest never breaks it.").eyebrow()
            }
        }
        .card()
    }

    @ViewBuilder
    private var goalCard: some View {
        if let goal = journal.activeGoal() {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                Pill(text: "Goal · review \(goal.reviewDate.formatted(.dateTime.day().month()))")
                if goal.kind == .lift, let key = goal.exerciseKey, let name = exercises.first(where: { $0.key == key })?.name,
                   let load = goal.targetLoadKg, let reps = goal.targetReps {
                    // Name and target on their own lines, so the target never wraps mid-number.
                    Text(name).font(Theme.Typography.heading)
                    Text("Target \(Load.set(load, reps))").font(Theme.Typography.data).foregroundStyle(Theme.Palette.mute)
                } else {
                    Text(goal.statement).font(Theme.Typography.heading)
                }
                if !goal.reason.isEmpty { Text(goal.reason).eyebrow() }
                switch goal.kind {
                case .lift:
                    if let key = goal.exerciseKey, let load = goal.targetLoadKg, let reps = goal.targetReps {
                        let best = Metrics.goalProgress(samples, exerciseKey: key, targetLoadKg: load, targetReps: reps)
                        GoalMeter(done: best, total: reps,
                                  caption: load == 0 ? "reps, best set" : "reps at \(Load.kg(load)), best set")
                    }
                case .consistency:
                    if let weeks = goal.targetWeeks {
                        let target = schedules.first?.weeklySessionTarget ?? 0
                        let streak = Metrics.streak(sessionsDonePerWeek: journal.sessionsDonePerWeek(weeks: 26, now: AppClock.now),
                                                    weeklyTarget: target)
                        GoalMeter(done: min(streak, weeks), total: weeks, caption: "weeks in a row")
                    }
                case .body:
                    if goal.bodyMetric == "body_fat" {
                        Text(health.recovery.bodyFatPercent.map { "Now \(Int($0.rounded()))% body fat, from Apple Health" }
                             ?? "Log body fat in Apple Health to track this goal.").eyebrow()
                    } else {
                        Text(health.recovery.bodyMassKg.map { "Now \(Load.kg($0)), from Apple Health" }
                             ?? "Log your weight in Apple Health to track this goal.").eyebrow()
                    }
                }
            }
            .card()
        }
    }

    private var volumeCard: some View {
        let cal = JournalCalendar.calendar
        let thisWeek = JournalCalendar.weekStart(for: AppClock.now)
        let rows: [(Date, Double)] = (0..<5).reversed().map { back in
            let start = cal.date(byAdding: .weekOfYear, value: -back, to: thisWeek)!
            let end = cal.date(byAdding: .weekOfYear, value: 1, to: start)!
            let v = Metrics.volume(samples.filter { $0.date >= start && $0.date < end }).kg
            return (start, v)
        }
        let maxV = max(rows.map(\.1).max() ?? 1, 1)
        return VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text("Weekly volume").overline()
            ForEach(rows, id: \.0) { row in
                let start = row.0
                let v = row.1
                HStack(spacing: Theme.Spacing.s) {
                    Text(start, format: .dateTime.day().month()).font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute)
                        .frame(width: 56, alignment: .leading)
                    GeometryReader { geo in
                        Rectangle().fill(row.0 == thisWeek ? Theme.Palette.signal : Theme.Palette.accent)
                            .frame(width: max(2, geo.size.width * v / maxV))
                    }
                    .frame(height: 10)
                    Text("\(Int(v).formatted())").font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.ink)
                        .frame(width: 64, alignment: .trailing)
                }
            }
        }
        .card()
    }

    private var recordsCard: some View {
        let bests = Metrics.bests(samples).values.sorted { $0.date > $1.date }
        let names = Dictionary(uniqueKeysWithValues: exercises.map { ($0.key, $0.name) })
        return VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text("Personal records").overline()
            if bests.isEmpty { Text("Log a workout to see your bests.").eyebrow() }
            ForEach(bests, id: \.exerciseKey) { r in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(names[r.exerciseKey] ?? r.exerciseKey).font(Theme.Typography.body)
                        Text(r.date, format: .dateTime.day().month()).font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(Load.set(r.loadKg, r.reps)).font(Theme.Typography.dataStrong)
                        if r.loadKg > 0 { Text("e1RM \(Load.kg(r.value))").font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute) }
                    }
                }
            }
        }
        .card()
    }
}

/// Goal progress as mono numbers over a segmented bar, so zero still reads as a track to fill.
struct GoalMeter: View {
    let done: Int
    let total: Int
    let caption: String

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(done)/\(total)").font(Theme.Typography.dataLarge).foregroundStyle(Theme.Palette.ink)
                Text(caption).eyebrow()
            }
            Group {
                if total <= 24 {
                    HStack(spacing: 3) {
                        ForEach(0..<max(total, 1), id: \.self) { i in
                            Rectangle().fill(i < done ? Theme.Palette.signal : Theme.Palette.sunken)
                        }
                    }
                } else {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Theme.Palette.sunken)
                            Rectangle().fill(Theme.Palette.signal)
                                .frame(width: geo.size.width * Double(min(done, total)) / Double(total))
                        }
                    }
                }
            }
            .frame(height: 8)
            .accessibilityElement()
            .accessibilityLabel("\(done) of \(total) \(caption)")
        }
    }
}
