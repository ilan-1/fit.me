import SwiftData
import SwiftUI

/// Home: hello, the month calendar with the streak, today's workout, the goal, a note from the
/// coach and last night's recovery. Built to fit one iPhone screen without scrolling; it scrolls
/// only when the text is very large.
struct HomeView: View {
    @Environment(\.modelContext) private var context
    @Environment(HealthService.self) private var health
    @Environment(ChatGPTAccount.self) private var account
    @Environment(AppChrome.self) private var chrome
    @Query(sort: \Session.date) private var sessions: [Session]
    @Query private var schedules: [Schedule]
    @Query private var profiles: [Profile]
    @Query(filter: #Predicate<Goal> { $0.statusRaw == "active" }) private var goals: [Goal]
    @Query(filter: #Predicate<CoachReminder> { $0.isDone == false }, sort: \CoachReminder.day) private var reminders: [CoachReminder]

    @State private var month = JournalCalendar.calendar.startOfDay(for: AppClock.now)
    @State private var workout: Presented<Session>?
    @State private var recap: Presented<Session>?
    @State private var tool: WorkoutTool?

    private var cal: Calendar { JournalCalendar.calendar }
    private var today: Date { cal.startOfDay(for: AppClock.now) }
    /// Gym sessions only: Apple Health workouts stay out of Home for now.
    private var gym: [Session] { sessions.filter { $0.kind == .gym && !$0.isHidden } }
    private var todays: [Session] { gym.filter { cal.isDate($0.date, inSameDayAs: today) } }
    /// The session to train: an unfinished one first, else the last one done.
    private var gymToday: Session? { todays.first { !$0.status.isFinished } ?? todays.last }
    private var nextPlanned: Session? { gym.first { $0.date > today && $0.status == .planned } }
    private var dueReminders: [CoachReminder] { reminders.filter { $0.day <= today } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    header
                    MonthCalendar(month: $month, sessions: gym, streak: streak, weekDone: weekDone, weekTarget: weekTarget) { day in
                        chrome.planDate = day
                        chrome.tab = .plan
                    }
                    ForEach(dueReminders, id: \.id) { reminder in
                        HStack(alignment: .firstTextBaseline) {
                            Label(reminder.text, systemImage: "bell").font(Theme.Typography.caption).lineLimit(2)
                            Spacer()
                            Button("Done") {
                                reminder.isDone = true
                                try? context.save()
                            }
                            .font(Theme.Typography.caption.weight(.semibold))
                        }
                        .padding(.horizontal, Theme.Spacing.m)
                        .padding(.vertical, Theme.Spacing.s)
                        .background(Theme.Palette.signalSoft, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                    }
                    todayCard
                    if let goal = goals.first { GoalRow(goal: goal, streak: streak) }
                    HomeCoachNoteView(session: gymToday, next: nextPlanned, hasPlan: hasUpcomingPlan)
                    RecoveryRow()
                }
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.top, Theme.Spacing.s)
                .padding(.bottom, Theme.Spacing.l)
            }
            .scrollBounceBehavior(.basedOnSize)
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

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center) {
            let name = profiles.first.map { $0.isSample ? "" : $0.name } ?? ""
            Text(name.isEmpty ? "Hi" : "Hi, \(name)")
                .font(Theme.Typography.largeTitle)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer()
            WorkoutToolsMenu(tool: $tool)
            Button { chrome.showSettings = true } label: { Image(systemName: "gearshape").font(.title3) }
                .frame(width: Theme.minTap, height: Theme.minTap)
                .accessibilityLabel("Settings")
        }
        .foregroundStyle(Theme.Palette.ink)
    }

    // MARK: Streak

    private var weekTarget: Int { schedules.first?.weeklySessionTarget ?? 0 }
    private var perWeek: [Int] { Journal(context: context).sessionsDonePerWeek(weeks: 26, now: AppClock.now) }
    private var streak: Int { Metrics.streak(sessionsDonePerWeek: perWeek, weeklyTarget: weekTarget) }
    private var weekDone: Int { perWeek.last ?? 0 }
    private var hasUpcomingPlan: Bool { gym.contains { $0.date >= today && $0.status == .planned } }

    // MARK: Today

    @ViewBuilder
    private var todayCard: some View {
        if let s = gymToday {
            TodayWorkoutCard(session: s) {
                if s.status.isFinished { recap = Presented(s) } else { workout = Presented(s) }
            }
        } else if hasUpcomingPlan {
            restCard
        } else {
            PlanNudgeCard(signedIn: account.isSignedIn, onCoach: planWithCoach, onBuild: { tool = .plan })
        }
    }

    private var restCard: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Rest day").font(Theme.Typography.heading)
                if let next = nextPlanned {
                    Text("Next: \(next.date.formatted(.dateTime.weekday(.abbreviated).day())) · \(next.title)")
                        .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute).lineLimit(1)
                }
            }
            Spacer()
            Image(systemName: "moon.zzz").font(.title2).foregroundStyle(Theme.Palette.mute)
        }
        .card()
    }

    private func planWithCoach() {
        chrome.tab = .coach
        if account.isSignedIn {
            chrome.coachRequest = CoachRequest(text: "Plan my week.", mode: .chat)
        }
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

// MARK: - Calendar

/// The month: a black tick on finished workouts, a translucent grey circle on planned ones, an
/// orange ring on today. Arrows change the month; a tap on a day opens it in Plan.
struct MonthCalendar: View {
    @Binding var month: Date
    let sessions: [Session]
    let streak: Int
    let weekDone: Int
    let weekTarget: Int
    let onDay: (Date) -> Void

    private var cal: Calendar { JournalCalendar.calendar }
    private var today: Date { cal.startOfDay(for: AppClock.now) }
    private var monthStart: Date { cal.dateInterval(of: .month, for: month)?.start ?? month }
    private var isThisMonth: Bool { cal.isDate(monthStart, equalTo: today, toGranularity: .month) }

    /// Whole weeks, Monday first; days outside the month are nil.
    private var weeks: [[Date?]] {
        guard let range = cal.range(of: .day, in: .month, for: monthStart) else { return [] }
        let lead = (cal.component(.weekday, from: monthStart) + 5) % 7
        var cells: [Date?] = Array(repeating: nil, count: lead)
        cells += range.compactMap { cal.date(byAdding: .day, value: $0 - 1, to: monthStart) }
        while cells.count % 7 != 0 { cells.append(nil) }
        return stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<$0 + 7]) }
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text(isThisMonth ? today.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year())
                     : monthStart.formatted(.dateTime.month(.wide).year()))
                    .font(Theme.Typography.bodyStrong)
                Spacer()
                arrow("chevron.left", by: -1)
                arrow("chevron.right", by: 1)
            }
            HStack(spacing: 0) {
                ForEach(Array(["M", "T", "W", "T", "F", "S", "S"].enumerated()), id: \.offset) { _, d in
                    Text(d).font(Theme.Typography.overline).foregroundStyle(Theme.Palette.mute).frame(maxWidth: .infinity)
                }
            }
            VStack(spacing: 0) {
                ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                    HStack(spacing: 0) {
                        ForEach(Array(week.enumerated()), id: \.offset) { _, day in
                            if let day { cell(day) } else { Color.clear.frame(maxWidth: .infinity, minHeight: 30) }
                        }
                    }
                }
            }
            .gesture(DragGesture(minimumDistance: 30).onEnded { v in
                if v.translation.width < -40 { shift(1) } else if v.translation.width > 40 { shift(-1) }
            })
            HStack(spacing: 6) {
                Image(systemName: "flame.fill").foregroundStyle(streak > 0 ? Theme.Palette.signal : Theme.Palette.mute)
                Text(streak == 1 ? "1-week streak" : "\(streak)-week streak").font(Theme.Typography.caption.weight(.semibold))
                Spacer()
                if weekTarget > 0 {
                    Text("\(weekDone) of \(weekTarget) this week").font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute)
                }
            }
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.s)
        .background(Theme.Palette.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.Palette.line))
    }

    private func arrow(_ symbol: String, by step: Int) -> some View {
        Button { shift(step) } label: {
            Image(systemName: symbol).font(.body.weight(.semibold)).frame(width: 36, height: 28)
        }
        .foregroundStyle(Theme.Palette.ink)
        .accessibilityLabel(step < 0 ? "Previous month" : "Next month")
    }

    private func shift(_ step: Int) {
        if let m = cal.date(byAdding: .month, value: step, to: monthStart) {
            withAnimation(.easeOut(duration: 0.2)) { month = m }
        }
    }

    private func cell(_ day: Date) -> some View {
        let here = sessions.filter { cal.isDate($0.date, inSameDayAs: day) }
        let done = here.contains { $0.status.isFinished }
        let planned = !done && here.contains { !$0.status.isFinished }
        let isToday = cal.isDate(day, inSameDayAs: today)
        return Button { onDay(day) } label: {
            ZStack {
                if done {
                    Circle().fill(Theme.Palette.ink)
                    Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.Palette.background)
                } else {
                    if planned { Circle().fill(Theme.Palette.mute.opacity(0.18)) }
                    Text("\(cal.component(.day, from: day))")
                        .font(Theme.Typography.dataSmall)
                        .foregroundStyle(day < today && !planned ? Theme.Palette.mute : Theme.Palette.ink)
                }
                if isToday { Circle().strokeBorder(Theme.Palette.signal, lineWidth: 2) }
            }
            .frame(width: 28, height: 28)
            .frame(maxWidth: .infinity, minHeight: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(day.formatted(date: .complete, time: .omitted))\(done ? ", workout done" : planned ? ", workout planned" : "")")
    }
}

// MARK: - Today's workout

struct TodayWorkoutCard: View {
    let session: Session
    let onOpen: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(stateLine).font(Theme.Typography.overline).tracking(1).textCase(.uppercase)
                    .foregroundStyle(Theme.Palette.onHero.opacity(0.7))
                Spacer()
                if session.status == .inProgress {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        Text(WorkoutView.clock(session.activeSeconds(at: ctx.date))).font(Theme.Typography.dataSmall)
                    }
                }
            }
            Text(session.title).font(Theme.Typography.heading).lineLimit(1).minimumScaleFactor(0.8)
            Text(detail).font(Theme.Typography.caption).opacity(0.8).lineLimit(1)
            Button(action: onOpen) {
                Label(buttonTitle, systemImage: buttonIcon)
            }
            .buttonStyle(session.status.isFinished ? PrimaryButtonStyle(tint: Theme.Palette.onHero.opacity(0.14), foreground: Theme.Palette.onHero)
                         : PrimaryButtonStyle.signal)
            .padding(.top, Theme.Spacing.xs)
        }
        .foregroundStyle(Theme.Palette.onHero)
        .padding(Theme.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Palette.hero, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
    }

    private var stateLine: String {
        switch session.status {
        case .inProgress: session.isPaused ? "Paused" : "In progress"
        case .done, .endedEarly: "Done today"
        default: "Today's workout"
        }
    }

    private var detail: String {
        if session.status.isFinished {
            var parts = ["\(session.doneSetCount) sets"]
            if let m = session.durationMin { parts.append("\(m) min") }
            return parts.joined(separator: " · ")
        }
        let lifts = session.strengthEntries.count
        return "\(SessionText.kindLine(session)) · \(lifts) exercise\(lifts == 1 ? "" : "s")"
    }

    private var buttonTitle: String {
        switch session.status {
        case .inProgress: session.isPaused ? "Resume" : "Continue"
        case .done, .endedEarly: "Done · see recap"
        default: "Start workout"
        }
    }

    private var buttonIcon: String {
        switch session.status {
        case .inProgress: "play.fill"
        case .done, .endedEarly: "checkmark"
        default: "play.fill"
        }
    }
}

/// Nothing planned from today on: plan with the coach, connect it, or build a workout by hand.
struct PlanNudgeCard: View {
    let signedIn: Bool
    let onCoach: () -> Void
    let onBuild: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(spacing: Theme.Spacing.s) {
                CoachAvatar(size: 24)
                Text("No workouts planned").font(Theme.Typography.heading)
            }
            Text(signedIn ? "Your coach can plan the week around your goal and schedule."
                 : "Connect the coach with your ChatGPT plan, and it plans the week around your goal.")
                .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Theme.Spacing.s) {
                Button(signedIn ? "Plan with coach" : "Connect coach", action: onCoach)
                    .buttonStyle(PrimaryButtonStyle.signal)
                Button("Build it myself", action: onBuild)
                    .buttonStyle(GhostButtonStyle())
            }
            .padding(.top, Theme.Spacing.xs)
        }
        .card()
    }
}

// MARK: - Goal

struct GoalRow: View {
    @Environment(\.modelContext) private var context
    @Environment(HealthService.self) private var health
    let goal: Goal
    let streak: Int

    var body: some View {
        let p = progress
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Goal").overline()
                Text(title).font(Theme.Typography.bodyStrong).lineLimit(1).minimumScaleFactor(0.75)
                Spacer(minLength: Theme.Spacing.s)
                Text(p.caption).font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute).lineLimit(1).fixedSize()
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.Palette.sunken)
                    Capsule().fill(Theme.Palette.signal).frame(width: max(6, geo.size.width * p.fraction))
                }
            }
            .frame(height: 6)
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.s)
        .background(Theme.Palette.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.Palette.line))
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        goal.userWords.isEmpty ? goal.statement : goal.userWords
    }

    private var progress: (fraction: Double, caption: String) {
        switch goal.kind {
        case .lift:
            if let key = goal.exerciseKey, let load = goal.targetLoadKg, let reps = goal.targetReps, reps > 0 {
                let samples = Journal(context: context).samples(before: AppClock.now.addingTimeInterval(1))
                let best = Metrics.goalProgress(samples, exerciseKey: key, targetLoadKg: load, targetReps: reps)
                return (Double(best) / Double(reps), "\(best)/\(reps) at \(Load.kg(load))")
            }
        case .consistency:
            if let weeks = goal.targetWeeks, weeks > 0 {
                return (Double(min(streak, weeks)) / Double(weeks), "\(min(streak, weeks))/\(weeks) weeks")
            }
        case .body:
            break
        }
        // Time through the goal when there is nothing to count yet.
        let cal = JournalCalendar.calendar
        let total = max(1, cal.dateComponents([.weekOfYear], from: goal.startDate, to: goal.reviewDate).weekOfYear ?? 12)
        let done = min(total, max(0, cal.dateComponents([.weekOfYear], from: goal.startDate, to: AppClock.now).weekOfYear ?? 0) + 1)
        return (Double(done) / Double(total), "week \(done) of \(total)")
    }
}

// MARK: - Recovery

/// Sleep, resting heart rate, HRV and steps in one row, or a button to connect Apple Health.
struct RecoveryRow: View {
    @Environment(HealthService.self) private var health

    var body: some View {
        Group {
            switch health.state {
            case .notAsked:
                Button { Task { await health.requestAccess() } } label: {
                    HStack(spacing: Theme.Spacing.m) {
                        Image(systemName: "heart.fill").foregroundStyle(Theme.Palette.signal)
                        Text("Connect Apple Health for sleep and recovery").font(Theme.Typography.caption.weight(.semibold))
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(Theme.Palette.mute)
                    }
                }
                .buttonStyle(.plain)
            case .unavailable, .failed:
                Text("Apple Health isn't available, so sleep and heart data are missing.").eyebrow()
            case .asked:
                let r = health.recovery
                HStack(spacing: 0) {
                    metric("Sleep", r.sleepHours.map { String(format: "%.1f h", $0) }, flagged: r.flags.contains(.shortSleep))
                    metric("Resting HR", r.restingHR.map { "\(Int($0.rounded()))" }, flagged: r.flags.contains(.highRestingHeartRate))
                    metric("HRV", r.hrv.map { "\(Int($0.rounded())) ms" }, flagged: r.flags.contains(.lowHRV))
                    metric("Steps", r.stepsToday.map { $0.formatted(.number.precision(.fractionLength(0))) }, flagged: false)
                }
            }
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Palette.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.Palette.line))
    }

    private func metric(_ title: String, _ value: String?, flagged: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute).lineLimit(1).minimumScaleFactor(0.8)
            // Missing signals are unknown, never normal.
            Text(value ?? "–").font(Theme.Typography.data)
                .foregroundStyle(flagged ? Theme.Palette.signalText : Theme.Palette.ink)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Coach avatar

/// The coach's mark: the fit.me wordmark, small, on an ink tile.
struct CoachAvatar: View {
    var size: CGFloat = 28

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(Theme.Palette.ink)
            .frame(width: size, height: size)
            .overlay {
                FitMeWordmark(size: size * 0.32, ink: Theme.Palette.background)
                    .lineLimit(1)
                    .fixedSize()
            }
            .accessibilityLabel("Coach")
    }
}
