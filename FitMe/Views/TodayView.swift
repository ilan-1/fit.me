import SwiftData
import SwiftUI

struct TodayView: View {
    @Environment(\.modelContext) private var context
    @Environment(HealthService.self) private var health
    @Query(sort: \Session.date) private var sessions: [Session]
    @Query private var schedules: [Schedule]
    @Query(filter: #Predicate<CoachReminder> { $0.isDone == false }, sort: \CoachReminder.day) private var reminders: [CoachReminder]

    @State private var workout: Presented<Session>?
    @State private var recap: Presented<Session>?
    @State private var tool: WorkoutTool?
    @Environment(AppChrome.self) private var chrome

    private var cal: Calendar { JournalCalendar.calendar }
    private var todays: [Session] {
        sessions.filter { cal.isDate($0.date, inSameDayAs: AppClock.now) && !$0.isHidden }
    }
    /// The session to train: an unfinished one first, else the last one done.
    private var gymToday: Session? {
        todays.first { $0.kind == .gym && !$0.status.isFinished } ?? todays.last { $0.kind == .gym }
    }
    /// Other gym sessions today, such as a workout logged by hand.
    private var otherGymToday: [Session] { todays.filter { $0.kind == .gym && $0.id != gymToday?.id } }
    private var activitiesToday: [Session] { todays.filter { $0.kind == .activity } }

    private var thisWeek: [Session] {
        let start = JournalCalendar.weekStart(for: AppClock.now)
        let end = cal.date(byAdding: .day, value: 7, to: start)!
        return sessions.filter { $0.date >= start && $0.date < end && !$0.isHidden }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(AppClock.now, format: .dateTime.weekday(.wide).day().month(.wide)).eyebrow()
                            Text("Today").font(Theme.Typography.largeTitle)
                        }
                        Spacer()
                        WorkoutToolsMenu(tool: $tool)
                        Button { chrome.showSettings = true } label: { Image(systemName: "gearshape").font(.title3) }
                            .frame(width: Theme.minTap, height: Theme.minTap)
                            .accessibilityLabel("Settings")
                    }
                    .padding(.bottom, Theme.Spacing.xs)

                    ForEach(reminders.filter { $0.day <= cal.startOfDay(for: AppClock.now) }, id: \.id) { reminder in
                        HStack(alignment: .firstTextBaseline) {
                            Label(reminder.text, systemImage: "bell")
                            Spacer()
                            Button("Done") {
                                reminder.isDone = true
                                try? context.save()
                            }
                            .font(Theme.Typography.bodyStrong)
                        }
                        .card()
                    }

                    if let session = gymToday {
                        hero(session)
                        exercises(session)
                    } else {
                        restCard
                    }
                    ForEach(otherGymToday, id: \.id) { s in
                        Button { recap = Presented(s) } label: { LoggedRow(session: s).card() }
                            .buttonStyle(.plain)
                    }
                    ForEach(activitiesToday, id: \.id) { ActivityRow(session: $0).card() }
                    weekCard
                    RecoveryCard()
                }
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.vertical, Theme.Spacing.xl)
            }
            .background(Theme.Palette.background)
            .toolbar(.hidden, for: .navigationBar)
        }
        .fullScreenCover(item: $workout) { item in
            WorkoutView(session: item.value) { finished in
                workout = nil
                if finished { recap = Presented(item.value) }
            }
        }
        .sheet(item: $recap) { item in
            NavigationStack { RecapView(session: item.value, showsDone: true) }
        }
        .workoutTools($tool)
        .task { await syncHealth() }
    }

    // MARK: Sections

    private func hero(_ session: Session) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Pill(text: SessionText.kindLine(session), tint: Theme.Palette.onHero.opacity(0.16), foreground: Theme.Palette.onHero)
            Text(session.title).font(Theme.Typography.title)
            if !session.summary.isEmpty {
                Text(session.summary).font(Theme.Typography.body).opacity(0.9)
            }
            Button {
                if session.status.isFinished { recap = Presented(session) } else { workout = Presented(session) }
            } label: {
                Text(session.status.isFinished ? "Workout done · see recap"
                     : session.status == .inProgress ? "Resume workout" : "Start workout")
            }
            .buttonStyle(PrimaryButtonStyle.signal)
            .padding(.top, Theme.Spacing.s)
        }
        .foregroundStyle(Theme.Palette.onHero)
        .heroCard()
    }

    private func exercises(_ session: Session) -> some View {
        SessionOutline(session: session, suggestions: suggestions(for: session),
                       coachChanges: SessionOutline.coachChanges(session, context: context)).card()
    }

    /// The progression engine's next targets for today's lifts, before the workout is done.
    private func suggestions(for session: Session) -> [UUID: Progression.Suggestion] {
        guard !session.status.isFinished else { return [:] }
        let advisor = ProgressionAdvisor(context: context, recovery: health.recovery)
        var out: [UUID: Progression.Suggestion] = [:]
        for entry in session.entries(in: .main) {
            if let s = advisor.suggestion(for: entry) { out[entry.id] = s }
        }
        return out
    }

    private var restCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("No gym today").font(Theme.Typography.heading)
            Text("Recover well. Anything you do in another app reaches Fit.me through Apple Health.")
                .foregroundStyle(Theme.Palette.mute)
            HStack(spacing: Theme.Spacing.s) {
                Button("Log a workout") { tool = .log }
                Button("Plan one") { tool = .plan }
            }
            .buttonStyle(GhostButtonStyle())
            .padding(.top, Theme.Spacing.xs)
        }
        .card()
    }

    private var weekCard: some View {
        let target = schedules.first?.weeklySessionTarget ?? 0
        let done = thisWeek.filter(\.countsTowardWeek).count
        return VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack {
                Text("This week").overline()
                Spacer()
                Text("\(done)/\(target) sessions").font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.ink)
            }
            WeekStrip(sessions: thisWeek)
        }
        .card()
    }

    // MARK: Health

    private func syncHealth() async {
        await health.refresh()
        guard health.state == .asked else { return }
        let since = cal.date(byAdding: .day, value: -28, to: AppClock.now)!
        if let workouts = try? await health.workouts(since: since) {
            Journal(context: context).importWorkouts(workouts)
            try? context.save()
        }
    }
}

/// Seven days with a dot per day: filled when done, outlined when planned.
struct WeekStrip: View {
    let sessions: [Session]

    var body: some View {
        let days = JournalCalendar.days(ofWeekStarting: JournalCalendar.weekStart(for: AppClock.now))
        let cal = JournalCalendar.calendar
        HStack(spacing: 0) {
            ForEach(days, id: \.self) { day in
                let s = sessions.filter { cal.isDate($0.date, inSameDayAs: day) }
                VStack(spacing: 6) {
                    Text(day, format: .dateTime.weekday(.narrow)).eyebrow()
                    DayDot(sessions: s)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .background(cal.isDate(day, inSameDayAs: AppClock.now) ? Theme.Palette.accentSoft : .clear,
                            in: RoundedRectangle(cornerRadius: Theme.Radius.control))
            }
        }
    }
}

struct DayDot: View {
    let sessions: [Session]

    var body: some View {
        let gym = sessions.first { $0.kind == .gym }
        let activity = sessions.first { $0.kind == .activity }
        let color = gym != nil ? Theme.Palette.accent : activity != nil ? Theme.Palette.hot : Theme.Palette.line
        let filled = sessions.contains(where: \.countsTowardWeek)
        Circle()
            .strokeBorder(color, lineWidth: 2)
            .background(Circle().fill(filled ? color : .clear))
            .frame(width: 14, height: 14)
            .accessibilityLabel(gym?.title ?? activity?.title ?? "Rest")
    }
}

/// A gym session finished today that isn't the main card, such as a hand-logged workout.
struct LoggedRow: View {
    let session: Session

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.Palette.ink)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.title).font(Theme.Typography.bodyStrong)
                Text("\(session.doneSetCount) sets\(session.source == .manual ? " · logged by hand" : "")").eyebrow()
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(Theme.Palette.mute)
        }
        .contentShape(Rectangle())
    }
}

struct ActivityRow: View {
    let session: Session

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            Image(systemName: "figure.mixed.cardio")
                .foregroundStyle(Theme.Palette.hot)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.title).font(Theme.Typography.bodyStrong)
                Text(details).eyebrow()
            }
            Spacer()
        }
    }

    private var details: String {
        var parts = ["\(session.durationMin ?? session.plannedDurationMin) min"]
        if let hr = session.avgHeartRate { parts.append("avg \(Int(hr)) bpm") }
        if let kcal = session.activeEnergyKcal { parts.append("\(Int(kcal)) kcal") }
        if session.source == .appleHealth { parts.append("Apple Health") }
        return parts.joined(separator: " · ")
    }
}

/// Short descriptions of a session shared by Today and Plan.
enum SessionText {
    /// "Strength · 45 min", "Strength + cardio · 45 min", "Cardio · 30 min".
    static func kindLine(_ s: Session) -> String {
        let lifts = !s.strengthEntries.isEmpty
        let cardio = !s.entries(in: .cardio).isEmpty
        let kind = lifts && cardio ? "Strength + cardio" : cardio ? "Cardio" : "Strength"
        return "\(kind) · \(s.plannedDurationMin) min"
    }

    /// "2 × 16 kg × 10" with warm-ups noted, "2 × 30 s", "20 min".
    static func entryLine(_ e: ExerciseEntry) -> String {
        guard let first = e.workingSets.first else { return "" }
        let count = e.workingSets.count
        var line = count > 1 || e.isStrength ? "\(count) × \(first.targetText)" : first.targetText
        let warmUps = e.orderedSets.filter { $0.setType == .warmUp }.count
        if warmUps > 0 { line = "\(warmUps)W + " + line }
        return line
    }
}

/// The session block by block: pre-workout, strength, cardio, post-workout.
struct SessionOutline: View {
    let session: Session
    /// Suggested next targets by entry id (Today shows them; other screens pass none).
    var suggestions: [UUID: Progression.Suggestion] = [:]
    /// The latest standing coach change per entry, with its Why.
    var coachChanges: [UUID: ChangeRecord] = [:]

    @MainActor
    static func coachChanges(_ session: Session, context: ModelContext) -> [UUID: ChangeRecord] {
        var out: [UUID: ChangeRecord] = [:]
        for c in Journal(context: context).coachChanges(for: session) {
            let ids = Set(c.targetIDs)
            for e in session.orderedEntries where ids.contains(e.id) || e.orderedSets.contains(where: { ids.contains($0.id) }) {
                out[e.id] = c
            }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            ForEach(session.blocks) { block in
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    if session.blocks.count > 1 {
                        Label(block.label, systemImage: WorkoutView.icon(block)).overline()
                    }
                    ForEach(session.entries(in: block), id: \.id) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(entry.exerciseName)
                                    .font(block == .main ? Theme.Typography.bodyStrong : Theme.Typography.body)
                                Spacer()
                                Text(SessionText.entryLine(entry)).font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute)
                            }
                            if let c = coachChanges[entry.id] {
                                CoachChangeLine(change: c)
                            }
                            if let s = suggestions[entry.id] {
                                SuggestedLine(suggestion: s, matchesPlan: SuggestedLine.matches(s, entry),
                                              plan: SuggestedLine.matches(s, entry) ? nil : SessionText.entryLine(entry))
                            }
                        }
                    }
                }
            }
        }
    }
}

/// The progression engine's suggestion under a lift: the target, an arrow, and why.
struct SuggestedLine: View {
    let suggestion: Progression.Suggestion
    var matchesPlan = false
    /// The planned target, shown when it differs, so the arrow (which compares with last time)
    /// isn't read as a change from the plan.
    var plan: String?

    static func matches(_ s: Progression.Suggestion, _ e: ExerciseEntry) -> Bool {
        let w = e.workingSets
        guard let top = w.map(\.targetLoadKg).max(), let reps = w.map(\.targetReps).max() else { return false }
        return abs(top - s.loadKg) < 0.01 && reps == s.reps && w.count == s.sets
    }

    private var arrow: String {
        switch suggestion.direction {
        case .up: "▲"
        case .down: "▼"
        case .same: "="
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Text(arrow).foregroundStyle(suggestion.direction == .up ? Theme.Palette.signalText : Theme.Palette.mute)
                Text("Suggested \(suggestion.target)")
                if matchesPlan { Text("· matches plan").foregroundStyle(Theme.Palette.mute) }
            }
            .font(Theme.Typography.dataSmall)
            if let plan, !matchesPlan {
                Text("Plan \(plan)").font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute)
            }
            Text(suggestion.text)
                .font(Theme.Typography.caption)
                .foregroundStyle(Theme.Palette.mute)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Suggested \(suggestion.target). \(suggestion.text)")
    }
}
