import SwiftData
import SwiftUI

/// The coach's card for planned workouts, short enough to read at a glance. A week shows its days,
/// titles and only the lifts going up in weight; a single workout lists its exercises. Reasons,
/// every exercise and per-day choices are behind Details.
struct PlanCard: View {
    @Environment(\.modelContext) private var context
    let proposal: CoachProposal
    let chat: CoachAgent
    @State private var showingDetails = false

    var body: some View {
        let changes = proposal.changes
        let names = ExerciseNames.all(in: context)
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack(alignment: .firstTextBaseline) {
                Text(heading(changes)).font(Theme.Typography.heading)
                Spacer()
                Button("Details") { showingDetails = true }
                    .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.signalText)
            }
            if changes.contains(where: { $0.weekSession?.phase == WeekPhase.deload.rawValue }) { Pill(text: "Lighter week") }
            if changes.count == 1, let spec = changes[0].weekSession {
                single(spec, names: names)
            } else {
                ForEach(changes) { c in
                    if let spec = c.weekSession { day(spec, change: c, names: names) }
                }
            }
            footer(changes)
        }
        .padding(Theme.Spacing.l)
        .background(Theme.Palette.background, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.Palette.line))
        .sheet(isPresented: $showingDetails) { PlanDetailsSheet(proposal: proposal, chat: chat) }
    }

    private func heading(_ changes: [ProposedChange]) -> String {
        guard changes.count == 1 else { return WeekSessionSpec.weekHeading(changes.compactMap(\.weekSession), now: AppClock.now) }
        return changes[0].weekSession?.session.title ?? "Workout"
    }

    /// "Tue  Upper A / 75 min with 20 min cardio / ▲ Bench press 50 → 52.5 kg"
    private func day(_ spec: WeekSessionSpec, change: ProposedChange, names: [String: String]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.m) {
            Text(spec.day?.formatted(.dateTime.weekday(.abbreviated)) ?? "")
                .font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute)
                .frame(width: 34, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(spec.session.title).font(Theme.Typography.bodyStrong)
                Text(spec.lengthLine).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                instead(spec)
                ForEach(spec.increases, id: \.key) { up in
                    Text("▲ \(names[up.key] ?? up.key) \(Load.number(up.from)) → \(Load.kg(up.to))")
                        .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.signalText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .opacity(change.dismissed || change.undone ? 0.4 : 1)
        .accessibilityElement(children: .combine)
    }

    /// "Replaces Upper A", when a workout with another name goes.
    @ViewBuilder
    private func instead(_ spec: WeekSessionSpec) -> some View {
        let titles = (spec.replaces ?? []).compactMap { Journal(context: context).fetchSession($0)?.title }.filter { $0 != spec.session.title }
        if !titles.isEmpty {
            Text("Replaces \(titles.joined(separator: " and "))").font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
        }
    }

    private func single(_ spec: WeekSessionSpec, names: [String: String]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text([spec.dayName, spec.lengthLine].joined(separator: " · "))
                .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
            instead(spec)
            ForEach(Array(spec.session.lifts.enumerated()), id: \.offset) { _, e in
                LiftLine(item: e, names: names)
            }
            ForEach(spec.session.items(in: .cardio)) { LiftLine(item: $0, names: names) }
        }
    }

    @ViewBuilder
    private func footer(_ changes: [ProposedChange]) -> some View {
        let applied = changes.filter(\.isApplied)
        if changes.contains(where: \.isPending) {
            HStack(spacing: Theme.Spacing.s) {
                Button("Apply") { chat.applyProposal(proposal, change: nil) }.buttonStyle(PrimaryButtonStyle.signal)
                Button("Not now") { chat.dismissProposal(proposal) }.buttonStyle(GhostButtonStyle())
            }
        } else if !applied.isEmpty {
            HStack {
                Label("Added to your plan", systemImage: "checkmark").foregroundStyle(Theme.Palette.success)
                Spacer()
                Button("Undo") { for c in applied { chat.undoChange(proposal, change: c.id) } }
            }
            .font(Theme.Typography.caption)
        } else {
            Text(changes.contains(where: \.undone) ? "Undone" : "Not added")
                .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
        }
    }
}

/// Everything behind a plan card: each workout's reason, all its parts, and Add or Undo per day.
struct PlanDetailsSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let proposal: CoachProposal
    let chat: CoachAgent

    var body: some View {
        let names = ExerciseNames.all(in: context)
        NavigationStack {
            List(proposal.changes) { c in
                if let spec = c.weekSession {
                    Section("\(spec.dayName) · \(spec.session.title)") {
                        Text(c.reason.text).font(Theme.Typography.body)
                        part("Warm-up", spec.session.items(in: .preWorkout), names)
                        WeekSessionLifts(spec: spec, names: names)
                        part("Cardio", spec.session.items(in: .cardio), names)
                        part("Stretches", spec.session.items(in: .postWorkout), names)
                        if c.isPending {
                            Button(proposal.changes.count == 1 ? "Apply" : "Add only this one") { chat.applyProposal(proposal, change: c.id) }.foregroundStyle(Theme.Palette.signalText)
                        } else if c.isApplied {
                            Button(proposal.changes.count == 1 ? "Undo" : "Undo this one") { chat.undoChange(proposal, change: c.id) }.foregroundStyle(Theme.Palette.signalText)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.Palette.background)
            .navigationTitle("Plan details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    @ViewBuilder
    private func part(_ title: String, _ items: [WorkoutItem], _ names: [String: String]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).eyebrow()
                Text(items.map { i in
                    let name = names[i.exerciseKey] ?? i.exerciseKey
                    // Minutes matter for cardio; a stretch's seconds are only noise here.
                    return i.seconds >= 120 ? "\(name) \(Load.duration(i.seconds))" : name
                }.joined(separator: ", ")).font(Theme.Typography.caption)
            }
        }
    }
}

@MainActor
enum ExerciseNames {
    static func all(in context: ModelContext) -> [String: String] {
        Dictionary(((try? context.fetch(FetchDescriptor<Exercise>())) ?? []).map { ($0.key, $0.name) }) { a, _ in a }
    }
}

extension PlannedWorkout {
    /// "75 min with 20 min cardio" (the cardio is part of the length), or "60 min, no cardio".
    var lengthLine: String {
        "\(durationMin) min" + (cardioMinutes > 0 ? " with \(cardioMinutes) min cardio" : ", no cardio")
    }
}

extension WeekSessionSpec {
    var day: Date? { JournalCalendar.parseDay(session.date) }

    /// "Today", or "Thu 31 Dec".
    var dayName: String {
        guard let day else { return session.date }
        return JournalCalendar.calendar.isDate(day, inSameDayAs: AppClock.now)
            ? "Today" : day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }

    /// "Next week · 4 workouts"; without a week when the days don't share this or the next one.
    static func weekHeading(_ specs: [WeekSessionSpec], now: Date) -> String {
        let count = "\(specs.count) workouts"
        let weeks = Set(specs.compactMap(\.day).map { JournalCalendar.weekStart(for: $0) })
        guard weeks.count == 1, let week = weeks.first else { return count }
        let this = JournalCalendar.weekStart(for: now)
        if week == this { return "This week · \(count)" }
        return week == JournalCalendar.calendar.date(byAdding: .day, value: 7, to: this) ? "Next week · \(count)" : count
    }

    /// The last load of a lift whose top working weight changes; nil when it stays or is new.
    func changedFrom(_ e: WorkoutItem) -> Double? {
        guard let last = lastLoads[e.exerciseKey], let top = e.top?.loadKg, abs(top - last) > 0.001 else { return nil }
        return last
    }

    var lengthLine: String { session.lengthLine }

    /// The lifts whose top working weight goes up from last time, in workout order.
    var increases: [(key: String, from: Double, to: Double)] {
        session.lifts.compactMap { e in
            guard let last = changedFrom(e), let top = e.top?.loadKg, top > last else { return nil }
            return (e.exerciseKey, last, top)
        }
    }
}
