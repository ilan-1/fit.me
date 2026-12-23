import SwiftData
import SwiftUI

/// The top of a workout that isn't done yet: when it is, and buttons to start it or move it.
struct PlannedWorkoutCard: View {
    let session: Session
    let onStart: () -> Void
    let onMove: () -> Void

    private var cal: Calendar { JournalCalendar.calendar }
    private var isToday: Bool { cal.isDate(session.date, inSameDayAs: AppClock.now) }
    private var isPast: Bool { session.date < cal.startOfDay(for: AppClock.now) }
    private var underWay: Bool { session.status == .inProgress }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text(stateLine).font(Theme.Typography.overline).tracking(1).textCase(.uppercase)
                .foregroundStyle(Theme.Palette.onHero.opacity(0.7))
            Text(session.title).font(Theme.Typography.title)
            Text(detail).font(Theme.Typography.caption).opacity(0.8)
            HStack(spacing: Theme.Spacing.s) {
                Button(action: onStart) {
                    Label(underWay ? "Continue" : isToday ? "Start workout" : "Start today", systemImage: "play.fill")
                }
                .buttonStyle(PrimaryButtonStyle.signal)
                if !underWay {
                    Button(action: onMove) { Label("Move", systemImage: "calendar") }
                        .buttonStyle(PrimaryButtonStyle(tint: Theme.Palette.onHero.opacity(0.14), foreground: Theme.Palette.onHero))
                }
            }
            .padding(.top, Theme.Spacing.xs)
        }
        .foregroundStyle(Theme.Palette.onHero)
        .heroCard()
    }

    private var stateLine: String {
        if underWay { return session.isPaused ? "Paused" : "In progress" }
        if session.status == .missed { return "Missed" }
        return isToday ? "Today's workout" : isPast ? "Not done" : "Planned"
    }

    private var detail: String {
        let lifts = session.strengthEntries.count
        return "\(SessionText.kindLine(session)) · \(lifts) exercise\(lifts == 1 ? "" : "s")"
    }
}

/// Pick another day, from today on, for a planned or missed workout.
struct MoveSessionSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let session: Session
    @State private var date: Date

    init(session: Session) {
        self.session = session
        _date = State(initialValue: max(session.date, JournalCalendar.calendar.startOfDay(for: AppClock.now)))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: Theme.Spacing.l) {
                DatePicker("Day", selection: $date, in: JournalCalendar.calendar.startOfDay(for: AppClock.now)...,
                           displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .tint(Theme.Palette.signal)
                    .environment(\.calendar, pickerCalendar)
                Button("Move to \(date.formatted(.dateTime.weekday(.abbreviated).day().month()))") {
                    Journal(context: context).moveSession(session, to: date, actor: .user, reason: "")
                    try? context.save()
                    dismiss()
                }
                .buttonStyle(PrimaryButtonStyle.signal)
                .disabled(unchanged)
                .opacity(unchanged ? 0.4 : 1)
                Spacer(minLength: 0)
            }
            .padding(Theme.Spacing.l)
            .navigationTitle("Move \(session.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.large])
    }

    /// Monday first like the rest of the app. The ISO 8601 calendar itself would head the month "2026 December".
    private var pickerCalendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.locale = .current
        c.timeZone = .current
        c.firstWeekday = JournalCalendar.calendar.firstWeekday
        return c
    }

    private var unchanged: Bool {
        session.status == .planned && JournalCalendar.calendar.isDate(date, inSameDayAs: session.date)
    }
}
