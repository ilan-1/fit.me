import SwiftData
import SwiftUI

/// Saved routines: made by you, saved from a workout, or from the coach. Start one now, schedule it,
/// edit it, or build a new one.
struct RoutinesList: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Routine.createdAt, order: .reverse) private var routines: [Routine]
    @Query private var exercises: [Exercise]

    @State private var editing: Presented<Routine>?
    @State private var creating = false
    @State private var scheduling: Presented<Routine>?
    @State private var workout: Presented<Session>?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Spacing.m) {
                Button { creating = true } label: { Label("New routine", systemImage: "plus") }
                    .buttonStyle(GhostButtonStyle())
                if routines.isEmpty {
                    VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                        Text("No routines yet").font(Theme.Typography.heading)
                        Text("Build one here, or open a finished workout and tap Save as routine. Scheduling a routine puts it on a day in your plan.")
                            .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .card()
                }
                ForEach(routines, id: \.id) { r in row(r) }
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, Theme.Spacing.s)
        }
        .sheet(isPresented: $creating) {
            NavigationStack { WorkoutBuilderView(mode: .routine) }
        }
        .sheet(item: $editing) { item in
            NavigationStack { WorkoutBuilderView(mode: .routine, routine: item.value) }
        }
        .sheet(item: $scheduling) { item in
            ScheduleRoutineSheet(routine: item.value)
        }
        .runsWorkout($workout)
    }

    private func start(_ r: Routine) {
        guard let session = try? Journal(context: context).schedule(r, on: AppClock.now) else { return }
        try? context.save()
        workout = Presented(session)
    }

    private func row(_ r: Routine) -> some View {
        let items = r.items
        let byKey = Dictionary(exercises.map { ($0.key, $0) }) { a, _ in a }
        let muscles = items.compactMap { byKey[$0.exerciseKey] }.filter { $0.kind == .strength }
            .map(\.muscleGroup.label)
            .reduce(into: [String]()) { list, m in if !list.contains(m) { list.append(m) } }
        return VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(alignment: .firstTextBaseline) {
                Text(r.name).font(Theme.Typography.bodyStrong)
                if r.madeByRaw == "coach" { Pill(text: "Coach") }
                Spacer()
                Menu {
                    Button("Edit", systemImage: "pencil") { editing = Presented(r) }
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        Journal(context: context).deleteRoutine(r)
                        try? context.save()
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(width: Theme.minTap, height: 28)
                }
                .foregroundStyle(Theme.Palette.mute)
                .accessibilityLabel("More for \(r.name)")
            }
            Text("\(items.count) exercise\(items.count == 1 ? "" : "s") · \(r.setCount) set\(r.setCount == 1 ? "" : "s") · \(r.plannedMinutes) min")
                .font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute)
            if !muscles.isEmpty {
                Text(muscles.prefix(4).joined(separator: ", ")).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
            }
            HStack {
                if r.timesUsed > 0 {
                    Text("Used \(r.timesUsed)×").font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                }
                Spacer()
                Button("Schedule") { scheduling = Presented(r) }
                    .font(Theme.Typography.bodyStrong)
                    .foregroundStyle(Theme.Palette.ink)
                    .frame(minHeight: Theme.minTap)
                    .padding(.trailing, Theme.Spacing.m)
                Button("Start now") { start(r) }
                    .font(Theme.Typography.bodyStrong)
                    .foregroundStyle(Theme.Palette.signalText)
                    .frame(minHeight: Theme.minTap)
                    .disabled(r.setCount == 0)
            }
        }
        .card()
    }
}

/// Pick a day and put the routine on it.
struct ScheduleRoutineSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let routine: Routine
    @State private var date = JournalCalendar.calendar.startOfDay(for: AppClock.now)
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            Text("Schedule \(routine.name)").font(Theme.Typography.heading)
            DatePicker("Day", selection: $date, in: JournalCalendar.calendar.startOfDay(for: AppClock.now)...,
                       displayedComponents: .date)
                .datePickerStyle(.graphical)
                .tint(Theme.Palette.signal)
            if let error { Text(error).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.danger) }
            Button("Add to \(date.formatted(.dateTime.weekday(.abbreviated).day().month()))") {
                do {
                    try Journal(context: context).schedule(routine, on: date)
                    try? context.save()
                    dismiss()
                } catch {
                    self.error = "This routine has no sets to plan."
                }
            }
            .buttonStyle(PrimaryButtonStyle.signal)
        }
        .padding(Theme.Spacing.xl)
        .presentationDetents([.large])
    }
}
