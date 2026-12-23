import SwiftData
import SwiftUI

/// − value + control with large tap targets, usable mid-set.
struct StepperBox: View {
    let title: String
    let value: String
    var unit: String? = nil
    var canDecrement = true
    let decrement: () -> Void
    let increment: () -> Void

    var body: some View {
        VStack(spacing: Theme.Spacing.xs) {
            Text(title).eyebrow()
            HStack(spacing: 0) {
                Button(action: decrement) { Image(systemName: "minus") }
                    .frame(width: Theme.minTap, height: Theme.minTap)
                    .disabled(!canDecrement)
                    .accessibilityLabel("Less \(title.lowercased())")
                // One text, so "+12.5 kg" shrinks as a whole on a small iPhone instead of being cut off.
                (Text(value).font(Theme.Typography.numeric)
                    + Text(unit.map { " \($0)" } ?? "").font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute))
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(maxWidth: .infinity)
                Button(action: increment) { Image(systemName: "plus") }
                    .frame(width: Theme.minTap, height: Theme.minTap)
                    .accessibilityLabel("More \(title.lowercased())")
            }
            .font(.title3.weight(.semibold))
            .foregroundStyle(Theme.Palette.ink)
        }
        .padding(Theme.Spacing.s)
        .background(Theme.Palette.background, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
    }
}

struct LoadRepsInputs: View {
    @Binding var load: Double
    @Binding var reps: Int
    let step: Double
    let exercise: Exercise?

    /// Stretches and warm-up moves are never loaded.
    private var isLoadable: Bool { exercise?.kind ?? .strength == .strength }
    private var isBodyweight: Bool { exercise?.isBodyweight ?? false }

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            if isBodyweight && isLoadable {
                // Pull-ups, dips: body weight, plus what hangs from the belt.
                StepperBox(title: "Added weight", value: load > 0 ? "+\(Load.number(load))" : "BW", unit: load > 0 ? "kg" : nil,
                           canDecrement: load > 0,
                           decrement: { load = max(0, load - step) }, increment: { load += step })
            } else if isBodyweight {
                VStack(spacing: Theme.Spacing.xs) {
                    Text("Weight").eyebrow()
                    Text("BW").font(Theme.Typography.numeric).frame(minHeight: Theme.minTap)
                }
                .frame(maxWidth: .infinity)
                .padding(Theme.Spacing.s)
                .background(Theme.Palette.background, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
            } else {
                StepperBox(title: "Weight", value: Load.number(load), unit: "kg", canDecrement: load > 0,
                           decrement: { load = max(0, load - step) }, increment: { load += step })
            }
            StepperBox(title: "Reps", value: "\(reps)", canDecrement: reps > 0,
                       decrement: { reps = max(0, reps - 1) }, increment: { reps += 1 })
        }
    }
}

/// Time for a stretch hold or cardio, and distance for cardio.
struct TimeInputs: View {
    @Binding var seconds: Int
    @Binding var distanceKm: Double
    var showsDistance = false

    /// 5 s steps for holds, 30 s up to 5 minutes, then whole minutes.
    private var step: Int { seconds < 60 ? 5 : seconds < 300 ? 30 : 60 }

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            StepperBox(title: "Time", value: Load.duration(seconds), canDecrement: seconds > 5,
                       decrement: { seconds = max(5, seconds - (seconds <= 60 ? 5 : seconds <= 300 ? 30 : 60)) },
                       increment: { seconds += step })
            if showsDistance {
                StepperBox(title: "Distance", value: Load.number(distanceKm), unit: "km", canDecrement: distanceKm > 0,
                           decrement: { distanceKm = max(0, ((distanceKm - 0.1) * 10).rounded() / 10) },
                           increment: { distanceKm = ((distanceKm + 0.1) * 10).rounded() / 10 })
            }
        }
    }
}

/// Optional reps in reserve, 0–4. Working sets only.
struct RIRPicker: View {
    @Binding var value: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text("Reps left in the tank (optional)").eyebrow()
            HStack(spacing: Theme.Spacing.xs) {
                chip(nil, "–")
                ForEach(0...4, id: \.self) { chip($0, "\($0)") }
            }
        }
    }

    private func chip(_ v: Int?, _ label: String) -> some View {
        let selected = value == v
        return Button { value = v } label: {
            Text(label)
                .font(Theme.Typography.bodyStrong)
                .frame(maxWidth: .infinity, minHeight: 36)
                .foregroundStyle(selected ? Theme.Palette.onAccent : Theme.Palette.ink)
                .background(selected ? Theme.Palette.accent : Theme.Palette.background,
                            in: RoundedRectangle(cornerRadius: Theme.Radius.control))
        }
        .accessibilityLabel(v.map { "\($0) reps in reserve" } ?? "Not recorded")
    }
}

/// One row in a set list: W1, W2, then 1, 2, 3.
struct SetRow: View {
    let set: WorkoutSet
    var isNext = false

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            Text(set.label)
                .font(Theme.Typography.dataSmall)
                .frame(width: 30, height: 30)
                .foregroundStyle(isNext ? Theme.Palette.onAccent : Theme.Palette.mute)
                .background(isNext ? Theme.Palette.accent : Theme.Palette.background, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                main
                Text(plannedLine).font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute)
            }
            Spacer()
            trailing
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var main: some View {
        switch set.status {
        case .done:
            Text(set.actualText).font(Theme.Typography.dataStrong)
        case .skipped:
            Text(set.targetText).font(Theme.Typography.dataStrong).strikethrough().foregroundStyle(Theme.Palette.mute)
        case .toDo:
            Text(set.targetText).font(Theme.Typography.dataStrong)
        }
    }

    private var plannedLine: String {
        if set.status == .skipped { return "Skipped · \(set.skipReason?.label ?? "")" }
        var s = "Planned \(set.plannedText)"
        if set.targetsRevised { s += " · revised to \(set.targetText)" }
        if let rir = set.repsInReserve { s += " · RIR \(rir)" }
        return s
    }

    @ViewBuilder
    private var trailing: some View {
        if set.status == .done {
            Image(systemName: set.isBelowTarget ? "arrow.down.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(set.isBelowTarget ? Theme.Palette.hot : Theme.Palette.accent)
                .accessibilityLabel(set.isBelowTarget ? "Below target" : "Done")
        } else if isNext {
            Text("Now").eyebrow()
        }
    }
}

/// One set on the workout screen, small enough for two in a row: its number, the target or what was
/// done, and a tick. The plan is in the editor, a tap away once the set is logged.
struct SetCell: View {
    let set: WorkoutSet
    var isNext = false

    var body: some View {
        HStack(spacing: 6) {
            Text(set.label)
                .font(Theme.Typography.dataSmall)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: 24, height: 24)
                .foregroundStyle(isNext ? Theme.Palette.onAccent : Theme.Palette.mute)
                .background(isNext ? Theme.Palette.accent : Theme.Palette.card, in: Circle())
            Text(set.status == .done ? set.actualText : set.targetText)
                .font(Theme.Typography.data.weight(isNext ? .bold : .medium))
                .strikethrough(set.status == .skipped)
                .foregroundStyle(set.status == .skipped ? Theme.Palette.mute : Theme.Palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 0)
            if set.status == .done {
                Image(systemName: set.isBelowTarget ? "arrow.down.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(set.isBelowTarget ? Theme.Palette.hot : Theme.Palette.accent)
            }
        }
        .padding(.horizontal, 6)
        .frame(minHeight: 31)
        .background(Theme.Palette.background, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
        .overlay {
            if isNext { RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.Palette.ink) }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private var spoken: String {
        let name = set.setType == .warmUp ? "Warm-up set \(set.index)" : "Set \(set.index)"
        switch set.status {
        case .done: return "\(name), done, \(set.actualText)\(set.isBelowTarget ? ", below target" : "")"
        case .skipped: return "\(name), skipped"
        case .toDo: return "\(name), \(set.targetText)\(isNext ? ", next" : "")"
        }
    }
}

/// Edit a logged set, on any day. Every save is a change record.
struct SetEditor: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var profiles: [EquipmentProfile]

    let set: WorkoutSet
    @State private var load: Double
    @State private var reps: Int
    @State private var rir: Int?
    @State private var seconds: Int
    @State private var distanceKm: Double
    @State private var confirmDelete = false
    @State private var deleted = false
    private let title: String

    init(set: WorkoutSet) {
        self.set = set
        title = "\(set.entry?.exerciseName ?? "Set") · set \(set.label)"
        _load = State(initialValue: set.actualLoadKg ?? set.targetLoadKg)
        _reps = State(initialValue: set.actualReps ?? set.targetReps)
        _rir = State(initialValue: set.repsInReserve)
        _seconds = State(initialValue: set.actualSeconds ?? set.targetSeconds)
        _distanceKm = State(initialValue: set.actualDistanceKm ?? 0)
    }

    private var exercise: Exercise? { self.set.entry?.performedExercise }

    var body: some View {
        NavigationStack {
            if deleted {
                Color.clear
            } else {
                form
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var form: some View {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                Text("Planned \(set.plannedText) · target \(set.targetText)")
                    .eyebrow()
                if set.isTimed {
                    TimeInputs(seconds: $seconds, distanceKm: $distanceKm, showsDistance: exercise?.kind == .cardio)
                } else {
                    LoadRepsInputs(load: $load, reps: $reps,
                                   step: profiles.first?.step(for: exercise?.equipment ?? []) ?? 2.5,
                                   exercise: exercise)
                }
                if set.setType == .working && set.entry?.isStrength == true { RIRPicker(value: $rir) }
                Button("Save") {
                    Journal(context: context).edit(set, loadKg: load, reps: reps, repsInReserve: rir,
                                                   seconds: set.isTimed ? seconds : nil,
                                                   distanceKm: set.isTimed ? distanceKm : nil)
                    save()
                }
                .buttonStyle(PrimaryButtonStyle())
                HStack {
                    Menu("Mark as skipped") {
                        ForEach(SkipReason.allCases, id: \.self) { reason in
                            Button(reason.label) {
                                Journal(context: context).skip(set, reason: reason)
                                save()
                            }
                        }
                    }
                    Spacer()
                    Button("Delete set", role: .destructive) { confirmDelete = true }
                }
                .font(Theme.Typography.body)
                Spacer()
            }
            .padding(Theme.Spacing.l)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .confirmationDialog("Delete this set?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete set", role: .destructive) {
                    deleted = true
                    Journal(context: context).delete(set, reason: "Deleted by user")
                    save()
                }
            } message: {
                Text("It stays in your change history.")
            }
    }

    private func save() {
        try? context.save()
        dismiss()
    }
}
