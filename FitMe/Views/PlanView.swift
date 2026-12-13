import SwiftData
import SwiftUI

/// This week day by day, and earlier weeks. Any past day opens for editing.
struct PlanView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Session.date) private var sessions: [Session]
    @Query(sort: \TrainingWeek.startDate) private var weeks: [TrainingWeek]
    @State private var tool: WorkoutTool?

    private var cal: Calendar { JournalCalendar.calendar }
    private var weekStart: Date { JournalCalendar.weekStart(for: .now) }

    var body: some View {
        NavigationStack {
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
                    if let focus = weeks.first(where: { cal.isDate($0.startDate, inSameDayAs: weekStart) })?.focus {
                        Text(focus).foregroundStyle(Theme.Palette.mute)
                    }
                    RoadmapStrip()
                    weekCard(weekStart, highlightToday: true)

                    ForEach(earlierWeeks, id: \.self) { start in
                        Text(weekRange(start)).overline()
                            .padding(.top, Theme.Spacing.s)
                        weekCard(start, highlightToday: false)
                    }
                }
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.vertical, Theme.Spacing.xl)
            }
            .background(Theme.Palette.background)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Session.self) { RecapView(session: $0) }
        }
        .workoutTools($tool)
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
                    dayRow(day, title: "Rest", subtitle: nil, sessions: [], highlight: highlightToday && cal.isDateInToday(day))
                } else {
                    ForEach(daySessions, id: \.id) { s in
                        NavigationLink(value: s) {
                            dayRow(day, title: s.title, subtitle: subtitle(s), sessions: [s],
                                   highlight: highlightToday && cal.isDateInToday(day))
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
