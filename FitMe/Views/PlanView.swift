import SwiftData
import SwiftUI

/// This week day by day, and earlier weeks. Any past day opens for editing.
struct PlanView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Session.date) private var sessions: [Session]
    @Query(sort: \TrainingWeek.startDate) private var weeks: [TrainingWeek]
    @State private var tool: WorkoutTool?
    @State private var path: [Session] = []
    @Environment(AppChrome.self) private var chrome

    private var cal: Calendar { JournalCalendar.calendar }
    private var weekStart: Date { JournalCalendar.weekStart(for: AppClock.now) }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(weekRange(weekStart)).eyebrow()
                            Text("This week").font(Theme.Typography.largeTitle)
                        }
                        Spacer()
                        Button { tool = .library } label: { Image(systemName: "books.vertical").font(.title3) }
                            .frame(width: Theme.minTap, height: Theme.minTap)
                            .accessibilityLabel("Exercise library")
                        WorkoutToolsMenu(tool: $tool)
                    }
                    weekHeader(weekStart)
                    RoadmapStrip()
                    weekCard(weekStart, highlightToday: true)
                    if showsReviewButton { reviewButton }
                    if hasSessions(in: nextWeekStart) {
                        Text("Next week · " + weekRange(nextWeekStart)).overline()
                            .padding(.top, Theme.Spacing.s)
                        weekHeader(nextWeekStart)
                        weekCard(nextWeekStart, highlightToday: false)
                    }

                    ForEach(earlierWeeks, id: \.self) { start in
                        Text(weekRange(start)).overline()
                            .padding(.top, Theme.Spacing.s)
                            .id(start)
                        weekCard(start, highlightToday: false)
                    }
                }
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.vertical, Theme.Spacing.xl)
            }
            .onAppear { openDay(proxy) }
            .onChange(of: chrome.planDate) { openDay(proxy) }
            }
            .background(Theme.Palette.background)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Session.self) { RecapView(session: $0) }
        }
        .workoutTools($tool)
    }

    private var nextWeekStart: Date { cal.date(byAdding: .day, value: 7, to: weekStart)! }

    /// A day tapped on Home's calendar: its workout opens, or the list scrolls to its week.
    private func openDay(_ proxy: ScrollViewProxy) {
        guard let day = chrome.planDate else { return }
        chrome.planDate = nil
        if let s = sessions.first(where: { cal.isDate($0.date, inSameDayAs: day) && !$0.isHidden && $0.kind == .gym }) {
            path = [s]
        } else {
            let start = JournalCalendar.weekStart(for: day)
            if start < weekStart { withAnimation { proxy.scrollTo(start, anchor: .top) } }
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
        return starts.filter { $0 < weekStart }.sorted(by: >)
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
            if s.kind == .gym { return "Done · \(s.doneSetCount) of \(s.workingSetCount) sets" }
            return "\(s.durationMin ?? s.plannedDurationMin) min\(s.source == .appleHealth ? " · Apple Health" : "")"
        case .inProgress: return "In progress"
        case .missed: return "Missed"
        case .planned:
            var parts: [String] = []
            if !s.strengthEntries.isEmpty { parts.append("\(s.strengthEntries.count) exercises") }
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
