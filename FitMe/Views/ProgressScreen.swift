import Charts
import SwiftData
import SwiftUI

/// Progress in two views. Training: goal, weekly volume, a body map and sets per muscle, records.
/// Body: weight and body fat, estimated 1-rep max trends, training load and the weekly review.
/// All computed on the phone.
struct ProgressScreen: View {
    @Environment(\.modelContext) private var context
    @Environment(HealthService.self) private var health
    @Environment(ChatGPTAccount.self) private var account
    @Environment(AppChrome.self) private var chrome
    @Query(filter: #Predicate<Session> { !$0.isHidden }, sort: \Session.date) private var sessions: [Session]
    @Query private var exercises: [Exercise]
    @Query private var schedules: [Schedule]
    @Query(sort: \BodyMeasurement.date) private var measurements: [BodyMeasurement]
    @AppStorage("progress.hideStreak") private var hideStreak = false
    @State private var section: Section = .training
    @State private var averaged = false
    @State private var logging = false
    @State private var openGoal: GoalChoice?

    enum Section: String, CaseIterable { case training = "Training", body = "Body and trends" }

    private var journal: Journal { Journal(context: context) }
    private var samples: [Metrics.SetSample] { sessions.flatMap(\.samples) }
    private var cal: Calendar { JournalCalendar.calendar }
    private var thisWeek: Date { JournalCalendar.weekStart(for: AppClock.now) }
    private var byKey: [String: Exercise] { Dictionary(exercises.map { ($0.key, $0) }) { a, _ in a } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    Text("Progress").font(Theme.Typography.largeTitle)
                    Picker("Show", selection: $section) {
                        ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    switch section {
                    case .training:
                        if !hideStreak { streakCard }
                        goalCard
                        volumeCard
                        muscleCard
                        recordsCard
                        Toggle("Hide streaks", isOn: $hideStreak)
                            .padding(.horizontal, Theme.Spacing.xs)
                    case .body:
                        bodyCard
                        trendsCard
                        loadCard
                        reviewLink
                    }
                }
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.vertical, Theme.Spacing.xl)
            }
            .background(Theme.Palette.background)
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $logging) { BodyLogSheet() }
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
                Text("A week counts with \(target) sessions. Any logged workout counts, and planned rest never breaks it.").eyebrow()
            }
        }
        .card()
    }

    /// Every active goal (up to five), the main one first, each with its progress. Tap one to open it.
    private var goalCard: some View {
        let goals = journal.activeGoals()
        let target = schedules.first?.weeklySessionTarget ?? 0
        let streak = Metrics.streak(sessionsDonePerWeek: journal.sessionsDonePerWeek(weeks: 26, now: AppClock.now), weeklyTarget: target)
        return VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack {
                Text(goals.count > 1 ? "Goals" : "Goal").overline()
                Spacer()
                if goals.count < Journal.maxGoals {
                    Button { openGoal = GoalChoice(goal: nil) } label: { Label("Add", systemImage: "plus") }
                        .font(Theme.Typography.caption.weight(.semibold))
                        .foregroundStyle(Theme.Palette.ink)
                }
            }
            if goals.isEmpty {
                Text("No goal yet. Set one with the coach or yourself.").eyebrow()
            }
            ForEach(Array(goals.enumerated()), id: \.element.id) { i, goal in
                Button { openGoal = GoalChoice(goal: goal) } label: {
                    let p = GoalProgress.of(goal, streak: streak, context: context)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                            Text(GoalProgress.title(goal)).font(Theme.Typography.bodyStrong).lineLimit(2)
                                .multilineTextAlignment(.leading)
                            if i == 0, goals.count > 1 { Pill(text: "Main") }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.Palette.mute)
                        }
                        ProgressBar(fraction: p.fraction)
                        HStack {
                            Text(p.caption).font(Theme.Typography.dataSmall)
                            Spacer()
                            Text("review \(goal.reviewDate.formatted(.dateTime.day().month()))")
                                .font(Theme.Typography.caption)
                        }
                        .foregroundStyle(Theme.Palette.mute)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.Palette.ink)
                if i < goals.count - 1 { Divider() }
            }
        }
        .card()
        .sheet(item: $openGoal) { choice in GoalSheet(goal: choice.goal, streak: streak) }
    }

    private var volumeCard: some View {
        let rows: [WeekPoint] = (0..<8).reversed().map { back in
            let start = cal.date(byAdding: .weekOfYear, value: -back, to: thisWeek)!
            let end = cal.date(byAdding: .weekOfYear, value: 1, to: start)!
            return WeekPoint(week: start, kg: Metrics.volume(samples.filter { $0.date >= start && $0.date < end }).kg)
        }
        return VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack(alignment: .firstTextBaseline) {
                Text("Weekly volume").overline()
                Spacer()
                Text("\(Int(rows.last?.kg ?? 0).formatted()) kg this week").font(Theme.Typography.dataSmall)
            }
            Chart(rows) { row in
                BarMark(x: .value("Week", row.week, unit: .weekOfYear), y: .value("kg", row.kg))
                    .foregroundStyle(row.week == thisWeek ? Theme.Palette.signal : Theme.Palette.ink)
                    .cornerRadius(3)
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .weekOfYear, count: 2)) { _ in
                    AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                }
            }
            .chartYAxis { AxisMarks(position: .leading) { _ in AxisGridLine(); AxisValueLabel() } }
            .frame(height: 150)
        }
        .card()
    }

    /// Working sets per muscle, this week or the 4-week weekly average.
    private var muscleSets: [MuscleGroup: Double] {
        let weeks = averaged ? 4 : 1
        let start = cal.date(byAdding: .weekOfYear, value: -(weeks - 1), to: thisWeek)!
        let counts = Metrics.setsByMuscle(samples.filter { $0.date >= start }) { key in
            byKey[key].flatMap { $0.kind == .strength ? $0.muscleGroup : nil }
        }
        return counts.mapValues { Double($0) / Double(weeks) }
    }

    private var muscleCard: some View {
        let sets = muscleSets
        let band = Metrics.muscleSetBand
        let shown = MuscleGroup.allCases.filter { $0 != .fullBody }
        return VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack {
                Text("Muscles").overline()
                Spacer()
                Picker("Range", selection: $averaged) {
                    Text("This week").tag(false)
                    Text("4-week avg").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 200)
            }
            BodyMap(sets: sets)
                .frame(height: 220)
            VStack(spacing: 6) {
                ForEach(shown) { m in
                    let v = sets[m] ?? 0
                    HStack(spacing: Theme.Spacing.s) {
                        Text(m.label).font(Theme.Typography.caption).frame(width: 84, alignment: .leading)
                        GeometryReader { geo in
                            let scale = geo.size.width / 24
                            ZStack(alignment: .leading) {
                                Capsule().fill(Theme.Palette.sunken)
                                Rectangle().fill(Theme.Palette.success.opacity(0.18))
                                    .frame(width: Double(band.upperBound - band.lowerBound) * scale)
                                    .offset(x: Double(band.lowerBound) * scale)
                                Capsule().fill(v >= Double(band.lowerBound) ? Theme.Palette.ink : Theme.Palette.signal)
                                    .frame(width: max(v > 0 ? 4 : 0, min(v, 24) * scale))
                            }
                        }
                        .frame(height: 8)
                        Text(v == v.rounded() ? "\(Int(v))" : String(format: "%.1f", v))
                            .font(Theme.Typography.dataSmall).frame(width: 34, alignment: .trailing)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(m.label): \(Int(v.rounded())) sets")
                }
            }
            Text("The green band is \(band.lowerBound) to \(band.upperBound) working sets a week, where most people grow.")
                .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
        }
        .card()
    }

    // MARK: Body and trends

    private struct WeekPoint: Identifiable {
        var week: Date
        var kg: Double
        var id: Date { week }
    }

    private struct WeightPoint: Identifiable {
        var date: Date
        var kg: Double
        var id: Date { date }
    }

    private var bodyCard: some View {
        let points = measurements.compactMap { m in m.weightKg.map { WeightPoint(date: m.date, kg: $0) } }
        let latestFat = measurements.last { $0.bodyFatPercent != nil }?.bodyFatPercent ?? health.recovery.bodyFatPercent
        let latestKg = points.last?.kg ?? health.recovery.bodyMassKg
        return VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack {
                Text("Body").overline()
                Spacer()
                Button { logging = true } label: { Label("Log", systemImage: "plus") }
                    .font(Theme.Typography.bodyStrong)
                    .foregroundStyle(Theme.Palette.signalText)
            }
            HStack(spacing: Theme.Spacing.xl) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(latestKg.map(Load.kg) ?? "–").font(Theme.Typography.dataLarge)
                    Text("weight").eyebrow()
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(latestFat.map { "\(Load.number($0))%" } ?? "–").font(Theme.Typography.dataLarge)
                    Text("body fat").eyebrow()
                }
            }
            if points.count >= 2 {
                let lo = (points.map(\.kg).min() ?? 0) - 1
                let hi = (points.map(\.kg).max() ?? 0) + 1
                Chart(points) { p in
                    LineMark(x: .value("Day", p.date), y: .value("kg", p.kg))
                        .foregroundStyle(Theme.Palette.ink)
                        .interpolationMethod(.monotone)
                    PointMark(x: .value("Day", p.date), y: .value("kg", p.kg))
                        .foregroundStyle(Theme.Palette.signal)
                        .symbolSize(24)
                }
                .chartYScale(domain: lo...hi)
                .frame(height: 140)
            } else {
                Text(points.isEmpty && health.recovery.bodyMassKg != nil
                     ? "From Apple Health. Log here too to see your trend."
                     : "Log your weight now and then to see the trend.")
                    .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
            }
        }
        .card()
    }

    /// Estimated 1-rep max by week for the three lifts trained most.
    private var trendsCard: some View {
        let counted = samples.filter { $0.counts && $0.loadKg > 0 && byKey[$0.exerciseKey]?.kind == .strength }
        let top = Dictionary(grouping: counted, by: \.exerciseKey).sorted { $0.value.count > $1.value.count }.prefix(3).map(\.key)
        return VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text("Estimated 1-rep max").overline()
            if top.isEmpty { Text("Log a few loaded sets to see your strength trend.").eyebrow() }
            ForEach(top, id: \.self) { key in
                let trend = Metrics.e1RMTrend(counted, exerciseKey: key, calendar: cal).suffix(12)
                    .map { WeekPoint(week: $0.week, kg: $0.kg) }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(byKey[key]?.name ?? key).font(Theme.Typography.bodyStrong)
                        Spacer()
                        if let last = trend.last { Text(Load.kg(last.kg.rounded())).font(Theme.Typography.dataSmall) }
                    }
                    if trend.count >= 2 {
                        Chart(trend) { p in
                            LineMark(x: .value("Week", p.week), y: .value("kg", p.kg))
                                .foregroundStyle(Theme.Palette.signal)
                                .interpolationMethod(.monotone)
                        }
                        .chartXAxis(.hidden)
                        .chartYScale(domain: .automatic(includesZero: false))
                        .frame(height: 60)
                    }
                }
            }
        }
        .card()
    }

    private var loadCard: some View {
        let load = Metrics.weeklyLoad(sessions.compactMap(\.loadSample), now: AppClock.now, calendar: cal)
        let ratio = load.ratio
        let words: String = switch ratio {
        case nil: "Rate your effort after workouts to see this."
        case let r? where r < 0.8: "Lighter than your usual weeks."
        case let r? where r <= 1.3: "Steady: about your usual load."
        case let r? where r <= 1.5: "Heavier than usual. Watch recovery."
        default: "A big jump on your usual load. Ease off if you feel run down."
        }
        return VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("Training load").overline()
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                Text(ratio.map { String(format: "%.2f", $0) } ?? "–").font(Theme.Typography.dataLarge)
                Text("this week vs your 4-week average").eyebrow()
            }
            Text(words).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
        }
        .card()
    }

    private var reviewLink: some View {
        Button {
            chrome.tab = .coach
            if account.isSignedIn {
                chrome.coachRequest = CoachRequest(text: "Review my week and plan next week.", mode: .review)
            }
        } label: {
            HStack(spacing: Theme.Spacing.m) {
                CoachAvatar(size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Weekly review").font(Theme.Typography.bodyStrong)
                    Text(account.isSignedIn ? "How the week went, and next week's plan" : "Connect the coach for a weekly review")
                        .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                }
                Spacer()
                Image(systemName: "arrow.right").foregroundStyle(Theme.Palette.signalText)
            }
            .card()
        }
        .buttonStyle(.plain)
    }

    private var recordsCard: some View {
        let bests = Array(Metrics.bests(samples).values.sorted { $0.date > $1.date }.prefix(6))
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
                        if r.loadKg > 0 && !r.isBodyweight { Text("e1RM \(Load.kg(r.value))").font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute) }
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

/// Front and back of a body, each muscle shaded by its working sets (darker = more, up to 20).
struct BodyMap: View {
    let sets: [MuscleGroup: Double]

    var body: some View {
        HStack(spacing: Theme.Spacing.xl) {
            figure(BodyFigure.frontBase, BodyFigure.frontMuscles, label: "Front")
            figure(BodyFigure.backBase, BodyFigure.backMuscles, label: "Back")
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Body map of sets per muscle")
    }

    private func figure(_ base: [String], _ parts: [BodyFigure.Part], label: String) -> some View {
        VStack(spacing: 4) {
            Canvas { ctx, size in
                // The figure spans about x 19-81 and y 5-194 of its 100 x 200 box.
                let k = min(size.width / 64, size.height / 192)
                let origin = CGPoint(x: (size.width - 100 * k) / 2, y: (size.height - 192 * k) / 2 - 4 * k)
                for d in base {
                    ctx.fill(BodyFigure.path(d, k: k, origin: origin), with: .color(Theme.Palette.sunken))
                }
                for part in parts {
                    ctx.fill(BodyFigure.path(part.d, k: k, origin: origin), with: .color(color(part.muscle)))
                }
            }
            Text(label).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
        }
    }

    private func color(_ muscle: MuscleGroup?) -> Color {
        guard let muscle, let v = sets[muscle], v > 0 else { return Theme.Palette.line }
        return Theme.Palette.signal.opacity(0.25 + 0.75 * min(v / 20, 1))
    }
}

/// Log today's weight and, if known, body fat.
struct BodyLogSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var profiles: [Profile]
    @Query(sort: \BodyMeasurement.date) private var measurements: [BodyMeasurement]
    @State private var kg: Double = 70
    @State private var fat: Double = 20
    @State private var withFat = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            Text("Log body").font(Theme.Typography.heading)
            WeightStepper(kg: $kg)
            Toggle("Add body fat", isOn: $withFat).tint(Theme.Palette.signal)
            if withFat {
                Stepper(value: $fat, in: 3...60, step: 0.5) {
                    Text("\(Load.number(fat))% body fat").font(Theme.Typography.dataStrong)
                }
            }
            Button("Save") {
                Journal(context: context).logBody(weightKg: kg, bodyFatPercent: withFat ? fat : nil)
                try? context.save()
                dismiss()
            }
            .buttonStyle(PrimaryButtonStyle.signal)
        }
        .padding(Theme.Spacing.xl)
        .presentationDetents([.medium])
        .onAppear {
            kg = measurements.last(where: { $0.weightKg != nil })?.weightKg ?? profiles.first?.bodyMassKg ?? 70
            if let f = measurements.last(where: { $0.bodyFatPercent != nil })?.bodyFatPercent { fat = f; withFat = true }
        }
    }
}
