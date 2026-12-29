import SwiftData
import SwiftUI

/// Plan: days by week, earlier weeks above and the weeks ahead below, opening on this week;
/// and saved routines. Any day opens for detail or editing.
struct PlanView: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatGPTAccount.self) private var account
    @Query(sort: \Session.date) private var allSessions: [Session]
    @Query(sort: \TrainingWeek.startDate) private var weeks: [TrainingWeek]
    @State private var tool: WorkoutTool?
    @State private var path: [Session] = []
    @State private var section: Section = .days
    @State private var scrolledToThisWeek = false
    @Environment(AppChrome.self) private var chrome

    enum Section: String, CaseIterable { case days = "Days", routines = "Routines" }

    private var cal: Calendar { JournalCalendar.calendar }
    private var weekStart: Date { JournalCalendar.weekStart(for: AppClock.now) }
    /// Apple Health workouts stay out of Plan for now; the coach still reads them. Deleted ones are hidden.
    private var sessions: [Session] { allSessions.filter { $0.source != .appleHealth && !$0.isHidden } }

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                VStack(spacing: Theme.Spacing.m) {
                    HStack(alignment: .center) {
                        Text("Plan").font(Theme.Typography.largeTitle)
                        Spacer()
                        Button { tool = .library } label: { Image(systemName: "books.vertical").font(.title3) }
                            .frame(width: Theme.minTap, height: Theme.minTap)
                            .accessibilityLabel("Exercise library")
                        WorkoutToolsMenu(tool: $tool)
                    }
                    .foregroundStyle(Theme.Palette.ink)
                    Picker("Show", selection: $section) {
                        ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.top, Theme.Spacing.s)
                .padding(.bottom, Theme.Spacing.s)

                switch section {
                case .days: days
                case .routines: RoutinesList().onAppear { scrolledToThisWeek = false }
                }
            }
            .background(Theme.Palette.background)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Session.self) { RecapView(session: $0) }
        }
        .workoutTools($tool)
    }

    private var days: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    ForEach(earlierWeeks, id: \.self) { start in
                        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                            Text(weekRange(start)).overline()
                                .padding(.top, Theme.Spacing.s)
                            weekCard(start, highlightToday: false)
                        }
                        .id(start)
                    }
                    VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("This week").font(Theme.Typography.heading)
                            Text(weekRange(weekStart)).eyebrow()
                        }
                        weekHeader(weekStart)
                        RoadmapStrip()
                        weekCard(weekStart, highlightToday: true)
                        if showsReviewButton { reviewButton }
                    }
                    .padding(.top, Theme.Spacing.s)
                    .id(weekStart)
                    Text("Next week · " + weekRange(nextWeekStart)).overline()
                        .padding(.top, Theme.Spacing.s)
                    if hasSessions(in: nextWeekStart) {
                        weekHeader(nextWeekStart)
                        weekCard(nextWeekStart, highlightToday: false)
                    } else {
                        PlanNudgeCard(signedIn: account.isSignedIn, onCoach: planNextWeek,
                                      onBuild: { section = .routines })
                    }
                }
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.bottom, Theme.Spacing.xl)
            }
            .onAppear {
                if !scrolledToThisWeek {
                    scrolledToThisWeek = true
                    proxy.scrollTo(weekStart, anchor: .top)
                }
                openDay(proxy)
            }
            .onChange(of: chrome.planDate) { openDay(proxy) }
        }
    }

    private func planNextWeek() {
        chrome.tab = .coach
        if account.isSignedIn {
            chrome.coachRequest = CoachRequest(text: "Review my week and plan next week.", mode: .review)
        }
    }

    private var nextWeekStart: Date { cal.date(byAdding: .day, value: 7, to: weekStart)! }

    /// A day tapped on Home's calendar: its workout opens. With none, or several to choose from,
    /// the list scrolls to its week.
    private func openDay(_ proxy: ScrollViewProxy) {
        guard let day = chrome.planDate else { return }
        chrome.planDate = nil
        let gym = sessions.filter { cal.isDate($0.date, inSameDayAs: day) && $0.kind == .gym }
        if gym.count == 1 {
            path = gym
        } else {
            section = .days
            let start = JournalCalendar.weekStart(for: day)
            withAnimation { proxy.scrollTo(start, anchor: .top) }
        }
    }

    private func hasSessions(in start: Date) -> Bool {
        let end = cal.date(byAdding: .day, value: 7, to: start)!
        return sessions.contains { $0.date >= start && $0.date < end && !$0.isHidden }
    }

    /// The weekly review button: once next week has no gym plan and this week is nearly over
    /// (Thursday on) or has nothing left to do.
    private var showsReviewButton: Bool {
        let today = cal.startOfDay(for: AppClock.now)
        let end = cal.date(byAdding: .day, value: 7, to: nextWeekStart)!
        let nextPlanned = sessions.contains { $0.kind == .gym && !$0.isHidden && $0.date >= nextWeekStart && $0.date < end }
        let leftThisWeek = sessions.contains { $0.kind == .gym && !$0.isHidden && $0.status == .planned && $0.date >= today && $0.date < nextWeekStart }
        let weekday = cal.component(.weekday, from: today)
        let isoDay = weekday == 1 ? 7 : weekday - 1
        return !nextPlanned && (isoDay >= 4 || !leftThisWeek)
    }

    private var reviewButton: some View {
        Button {
            chrome.coachRequest = CoachRequest(text: "Review my week and plan next week.", mode: .review)
            chrome.tab = .coach
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Weekly review").eyebrow()
                    Text("Review this week and plan the next").font(Theme.Typography.bodyStrong).foregroundStyle(Theme.Palette.ink)
                }
                Spacer()
                Image(systemName: "arrow.right").foregroundStyle(Theme.Palette.signalText)
            }
            .padding(Theme.Spacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.Palette.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.Palette.line))
        }
        .buttonStyle(.plain)
    }

    /// The week's focus line, with a Deload or Test pill when the coach set one.
    @ViewBuilder
    private func weekHeader(_ start: Date) -> some View {
        if let week = weeks.first(where: { cal.isDate($0.startDate, inSameDayAs: start) }) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                if week.phase != .accumulate {
                    Pill(text: week.phase.label, tint: Theme.Palette.signalSoft, foreground: Theme.Palette.signalText)
                }
                if !week.focus.isEmpty { Text(week.focus).foregroundStyle(Theme.Palette.mute) }
            }
        }
    }

    private var earlierWeeks: [Date] {
        let starts = Set(sessions.map { JournalCalendar.weekStart(for: $0.date) })
        return starts.filter { $0 < weekStart }.sorted()
    }

    private func weekCard(_ start: Date, highlightToday: Bool) -> some View {
        VStack(spacing: 0) {
            ForEach(JournalCalendar.days(ofWeekStarting: start), id: \.self) { day in
                let daySessions = sessions.filter { cal.isDate($0.date, inSameDayAs: day) && !$0.isHidden }
                if daySessions.isEmpty {
                    dayRow(day, title: "Rest", subtitle: nil, sessions: [], highlight: highlightToday && cal.isDate(day, inSameDayAs: AppClock.now))
                } else {
                    ForEach(daySessions, id: \.id) { s in
                        NavigationLink(value: s) {
                            dayRow(day, title: s.title, subtitle: subtitle(s), sessions: [s],
                                   highlight: highlightToday && cal.isDate(day, inSameDayAs: AppClock.now))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .card()
    }

    private func dayRow(_ day: Date, title: String, subtitle: String?, sessions: [Session], highlight: Bool) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            VStack(spacing: 0) {
                Text(day, format: .dateTime.weekday(.abbreviated)).eyebrow()
                Text(day, format: .dateTime.day()).font(Theme.Typography.dataStrong)
            }
            .frame(width: 40)
            DayDot(sessions: sessions)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(sessions.isEmpty ? Theme.Typography.body : Theme.Typography.bodyStrong)
                    .foregroundStyle(sessions.isEmpty ? Theme.Palette.mute : Theme.Palette.ink)
                if let subtitle { Text(subtitle).eyebrow() }
            }
            Spacer()
            if !sessions.isEmpty { Image(systemName: "chevron.right").foregroundStyle(Theme.Palette.mute) }
        }
        .padding(.vertical, sessions.isEmpty ? Theme.Spacing.xs : Theme.Spacing.s)
        .padding(.horizontal, Theme.Spacing.xs)
        .background(highlight ? Theme.Palette.accentSoft : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
        .contentShape(Rectangle())
    }

    private func subtitle(_ s: Session) -> String {
        switch s.status {
        case .done, .endedEarly:
            if s.kind == .gym {
                return s.workingSetCount == 0 ? "Done · sets not recorded" : "Done · \(s.doneSetCount) of \(s.workingSetCount) sets"
            }
            return "\(s.durationMin ?? s.plannedDurationMin) min\(s.source == .appleHealth ? " · Apple Health" : "")"
        case .inProgress: return "In progress"
        case .planned:
            if s.isMissed() { return "Missed" }
            var parts: [String] = []
            if !s.strengthEntries.isEmpty { parts.append("\(s.strengthEntries.count) exercise\(s.strengthEntries.count == 1 ? "" : "s")") }
            if s.cardioMinutes > 0 { parts.append("\(s.cardioMinutes) min cardio") }
            if !s.entries(in: .preWorkout).isEmpty || !s.entries(in: .postWorkout).isEmpty { parts.append("stretches") }
            parts.append("\(s.plannedDurationMin) min")
            let changed = Journal(context: context).coachChanges(for: s).count
            if changed > 0 { parts.append("▲ \(changed) coach change\(changed == 1 ? "" : "s") · tap for why") }
            return parts.joined(separator: " · ")
        }
    }

    private func weekRange(_ start: Date) -> String {
        let end = cal.date(byAdding: .day, value: 6, to: start)!
        return "\(start.formatted(.dateTime.day().month())) to \(end.formatted(.dateTime.day().month()))"
    }
}
