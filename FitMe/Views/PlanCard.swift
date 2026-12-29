import SwiftData
import SwiftUI

/// The coach's card for planned workouts, short enough to read at a glance. A week shows its days,
/// titles and only the lifts going up in weight; a single workout lists its exercises. Reasons,
/// every exercise and per-day choices are behind Details.
struct PlanCard: View {
    @Environment(\.modelContext) private var context
    let proposal: CoachProposal
    let chat: any CoachTabModel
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
        guard changes.count == 1 else { return "\(changes.count) workouts" }
        return changes[0].weekSession?.session.title ?? "Workout"
    }

    /// "Tue  Upper A / 75 min · 20 min cardio / ▲ Bench press 50 → 52.5 kg"
    private func day(_ spec: WeekSessionSpec, change: ProposedChange, names: [String: String]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.m) {
            Text(spec.day?.formatted(.dateTime.weekday(.abbreviated)) ?? "")
                .font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute)
                .frame(width: 34, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(spec.session.title).font(Theme.Typography.bodyStrong)
                Text(spec.lengthLine).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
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

    private func single(_ spec: WeekSessionSpec, names: [String: String]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text([spec.dayName, spec.lengthLine].joined(separator: " · "))
                .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
            ForEach(Array(spec.session.exercises.enumerated()), id: \.offset) { _, e in
                Text(names[e.key] ?? e.key).font(Theme.Typography.body)
            }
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
    let chat: any CoachTabModel

    var body: some View {
        let names = ExerciseNames.all(in: context)
        NavigationStack {
            List(proposal.changes) { c in
                if let spec = c.weekSession {
                    Section("\(spec.dayName) · \(spec.session.title)") {
                        Text(c.reason.text).font(Theme.Typography.body)
                        part("Warm-up", spec.session.preWorkout.map(\.key), names)
                        WeekSessionLifts(spec: spec)
                        part("Cardio", spec.session.cardio.map(\.key), names)
                        part("Stretches", spec.session.postWorkout.map(\.key), names)
                        if c.isPending {
                            Button("Add only this one") { chat.applyProposal(proposal, change: c.id) }
                        } else if c.isApplied {
                            Button("Undo this one") { chat.undoChange(proposal, change: c.id) }
                        }
                    }
                }
            }
            .navigationTitle("Plan details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    @ViewBuilder
    private func part(_ title: String, _ keys: [String], _ names: [String: String]) -> some View {
        if !keys.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).eyebrow()
                Text(keys.map { names[$0] ?? $0 }.joined(separator: ", ")).font(Theme.Typography.caption)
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

extension WeekSessionSpec {
    var day: Date? { CoachValidator.parseDay(session.date) }

    /// "Today", or "Thu 31 Dec".
    var dayName: String {
        guard let day else { return session.date }
        return JournalCalendar.calendar.isDate(day, inSameDayAs: AppClock.now)
            ? "Today" : day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }

    /// "75 min · 20 min cardio"
    var lengthLine: String {
        let cardio = PlanValidator.cardioMinutes(session)
        return "\(session.durationMin) min" + (cardio > 0 ? " · \(cardio) min cardio" : "")
    }

    /// The lifts whose top working weight goes up from last time, in workout order.
    var increases: [(key: String, from: Double, to: Double)] {
        session.exercises.compactMap { e in
            guard let last = lastLoads[e.key], let top = e.working.map(\.loadKg).max(), top > last + 0.001 else { return nil }
            return (e.key, last, top)
        }
    }
}
