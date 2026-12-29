import SwiftData
import SwiftUI

/// Build a workout by hand: pick exercises from the library, set load, reps and rest, and drag
/// to reorder. Start mode trains it right away. Plan mode adds it to the plan on a day from today on; log mode saves a workout
/// already done; routine mode saves (or edits) a routine to reuse.
struct WorkoutBuilderView: View {
    enum Mode { case start, plan, log, routine }

    let mode: Mode
    /// The routine to edit, in routine mode.
    var routine: Routine?
    /// What to start from (a routine scheduled from Plan, or "Repeat" on a finished workout).
    var startTitle = ""
    var startItems: [WorkoutItem] = []
    var startDate: Date?
    var onSaved: (Session) -> Void = { _ in }

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var exercises: [Exercise]
    @Query private var profiles: [EquipmentProfile]

    @State private var title = ""
    @State private var date = Date.now
    @State private var minutes = 45
    @State private var effort = 0
    @State private var items: [WorkoutItem] = []
    @State private var picking = false
    @State private var reordering = false
    @State private var alsoSaveRoutine = false
    @State private var loaded = false
    @State private var error: String?
    @FocusState private var focused: Bool

    private var journal: Journal { Journal(context: context) }
    private var byKey: [String: Exercise] { Dictionary(exercises.map { ($0.key, $0) }) { a, _ in a } }
    private var setCount: Int { items.reduce(0) { $0 + $1.sets.count } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text(heading).overline()
                    TextField(mode == .routine ? "Routine name" : "Workout", text: $title)
                        .font(Theme.Typography.title)
                        .focused($focused)
                }
                detailsCard
                ForEach($items) { $item in itemCard($item) }
                Button { picking = true } label: { Label("Add exercises", systemImage: "plus") }
                    .buttonStyle(GhostButtonStyle())
                if items.isEmpty {
                    Text(mode != .log
                         ? "Pick exercises from the library. Each starts with your last session's sets, or 3 × 10."
                         : "Add what you did. Each exercise starts with your last session's sets, so you only change what's different.")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.Palette.mute)
                }
                if let error { Text(error).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.danger) }
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, Theme.Spacing.l)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.Palette.background)
        .safeAreaInset(edge: .bottom) {
            Button(saveLabel, action: save)
                .buttonStyle(PrimaryButtonStyle())
                .disabled(setCount == 0)
                .opacity(setCount == 0 ? 0.4 : 1)
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.vertical, Theme.Spacing.s)
                .background(Theme.Palette.background)
        }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
        .sheet(isPresented: $reordering) { ReorderSheet(items: $items, names: byKey.mapValues(\.name)) }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            if items.count > 1 {
                ToolbarItem(placement: .primaryAction) {
                    Button { reordering = true } label: { Label("Reorder", systemImage: "arrow.up.arrow.down") }
                }
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focused = false }
            }
        }
        .sheet(isPresented: $picking) {
            NavigationStack {
                ExerciseLibraryView(mode: .pick { picked in
                    items += picked.map { journal.draftItem(for: $0, before: date) }
                })
            }
        }
    }

    private var heading: String {
        switch mode {
        case .start: "Start a workout"
        case .plan: "Plan a workout"
        case .log: "Log a workout"
        case .routine: routine == nil ? "New routine" : "Edit routine"
        }
    }

    private var saveLabel: String {
        // Counted like the coach's card and the routine list: working sets of the lifts.
        let sets = journal.placed(items).filter { $0.block == .main }.reduce(0) { $0 + $1.working.count }
        let what = sets == 1 ? "1 set" : "\(sets) sets"
        switch mode {
        case .start: return sets == 0 ? "Start workout" : "Start workout · \(what)"
        case .plan: return sets == 0 ? "Add to plan" : "Add to plan · \(what)"
        case .log: return sets == 0 ? "Save workout" : "Save workout · \(what)"
        case .routine: return sets == 0 ? "Save routine" : "Save routine · \(what)"
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let routine {
            title = routine.name
            items = journal.items(of: routine)
            minutes = routine.plannedMinutes
        } else {
            title = startTitle
            items = startItems.map { var i = $0; i.id = UUID(); return i }
        }
        if let startDate { date = max(startDate, JournalCalendar.calendar.startOfDay(for: .now)) }
    }

    private var detailsCard: some View {
        VStack(spacing: Theme.Spacing.s) {
            switch mode {
            case .plan:
                DatePicker("Day", selection: $date, in: JournalCalendar.calendar.startOfDay(for: .now)..., displayedComponents: .date)
                Divider()
            case .log:
                DatePicker("Day", selection: $date, in: ...Date.now, displayedComponents: .date)
                Divider()
            case .start, .routine:
                EmptyView()
            }
            if mode != .start {
                Stepper(value: $minutes, in: 5...240, step: 5) {
                    HStack {
                        Text(mode == .log ? "Length" : "Planned length")
                        Spacer()
                        Text("\(minutes) min").font(Theme.Typography.data)
                    }
                }
            }
            if mode == .log {
                Divider()
                HStack {
                    Text("Effort")
                    Spacer()
                    Picker("Effort", selection: $effort) {
                        Text("Not rated").tag(0)
                        ForEach(1...10, id: \.self) { Text("\($0) / 10").tag($0) }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                }
            }
            if mode == .plan || mode == .start {
                if mode == .plan { Divider() }
                Toggle("Also save as a routine", isOn: $alsoSaveRoutine)
            }
        }
        .tint(Theme.Palette.ink)
        .card()
    }

    private func itemCard(_ item: Binding<WorkoutItem>) -> some View {
        let exercise = byKey[item.wrappedValue.exerciseKey]
        let bodyweight = exercise?.isBodyweight ?? false
        let kind = exercise?.kind ?? .strength
        let timed = item.wrappedValue.sets.contains { $0.seconds > 0 }
        return VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(exercise?.name ?? "Exercise").font(Theme.Typography.bodyStrong)
                    if let exercise {
                        blockMenu(item, kind: kind,
                                  detail: (kind == .strength ? " · \(exercise.muscleGroup.label)" : "") + (exercise.isPerSide ? " · per side" : ""))
                    }
                }
                Spacer()
                if mode != .log {
                    let rest = item.wrappedValue.restSeconds ?? (kind == .strength ? 90 : 0)
                    Button {
                        item.wrappedValue.restSeconds = Self.nextRest(rest)
                    } label: {
                        Label(rest == 0 ? "No rest" : Load.duration(rest), systemImage: "timer")
                            .font(Theme.Typography.dataSmall)
                            .padding(.horizontal, Theme.Spacing.s)
                            .frame(minHeight: 30)
                            .background(Theme.Palette.sunken, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Rest \(rest) seconds. Tap to change")
                }
                Button {
                    items.removeAll { $0.id == item.wrappedValue.id }
                } label: { Image(systemName: "xmark").font(.footnote.weight(.semibold)) }
                    .frame(width: Theme.minTap, height: 32)
                    .foregroundStyle(Theme.Palette.mute)
                    .accessibilityLabel("Remove \(exercise?.name ?? "exercise")")
            }
            HStack {
                Text(kind == .strength ? "Set" : "Round").lineLimit(1).minimumScaleFactor(0.7).frame(width: 44, alignment: .leading)
                if timed {
                    Text(kind == .cardio ? "Minutes" : "Seconds").frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    if kind == .strength {
                        Text(bodyweight ? "Added kg" : "kg").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text("Reps").frame(maxWidth: .infinity, alignment: .leading)
                }
                Color.clear.frame(width: 32, height: 1)
            }
            .overline()
            ForEach(item.sets) { $set in
                HStack {
                    Text(label(set, in: item.wrappedValue)).font(Theme.Typography.dataStrong).frame(width: 44, alignment: .leading)
                    if timed {
                        if kind == .cardio {
                            numberField(value: Binding(get: { Double(set.seconds) / 60 },
                                                       set: { set.seconds = max(60, Int(($0 * 60).rounded())) }), decimal: true)
                        } else {
                            numberField(value: Binding(get: { Double(set.seconds) }, set: { set.seconds = max(5, Int($0)) }),
                                        decimal: false)
                        }
                    } else {
                        if kind == .strength { numberField(value: $set.loadKg, decimal: true) }
                        numberField(value: Binding(get: { Double(set.reps) }, set: { set.reps = max(0, Int($0)) }), decimal: false)
                    }
                    Button {
                        item.wrappedValue.sets.removeAll { $0.id == set.id }
                    } label: { Image(systemName: "minus.circle") }
                        .frame(width: 32, height: 32)
                        .foregroundStyle(Theme.Palette.mute)
                        .accessibilityLabel("Delete set \(label(set, in: item.wrappedValue))")
                }
            }
            HStack(spacing: Theme.Spacing.l) {
                Button {
                    let last = item.wrappedValue.sets.last { !$0.isWarmUp } ?? .init(loadKg: 0, reps: 10)
                    item.wrappedValue.sets.append(.init(loadKg: last.loadKg, reps: last.reps, seconds: last.seconds))
                } label: { Label(kind == .strength ? "Add set" : "Add round", systemImage: "plus") }
                if kind == .strength && !bodyweight {
                    Button {
                        let step = profiles.first?.step(for: exercise?.equipment ?? []) ?? 2.5
                        let warm = Journal.warmUpSet(for: item.wrappedValue, step: step)
                        let at = item.wrappedValue.sets.lastIndex(where: \.isWarmUp).map { $0 + 1 } ?? 0
                        item.wrappedValue.sets.insert(warm, at: at)
                    } label: { Label("Add warm-up", systemImage: "flame") }
                }
            }
            .font(Theme.Typography.bodyStrong)
            .foregroundStyle(Theme.Palette.ink)
            .frame(minHeight: Theme.minTap)
        }
        .card()
    }

    /// The part of the workout this exercise is in; tap to move it, for example a bike to the warm-up.
    private func blockMenu(_ item: Binding<WorkoutItem>, kind: ExerciseKind, detail: String) -> some View {
        let block = item.wrappedValue.block ?? kind.defaultBlock
        return Menu {
            Picker("Part of the workout", selection: Binding(get: { block }, set: { item.wrappedValue.block = $0 })) {
                ForEach(SessionBlock.allCases) { Text($0.label).tag($0) }
            }
        } label: {
            HStack(spacing: 4) {
                Text(block.label + detail)
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
            .eyebrow()
        }
        .accessibilityLabel("\(block.label)\(detail). Change the part of the workout")
    }

    /// "W1", "W2" for warm-ups, then 1, 2, 3 for the rest.
    private func label(_ set: WorkoutItem.Set, in item: WorkoutItem) -> String {
        let same = item.sets.filter { $0.isWarmUp == set.isWarmUp }
        let n = (same.firstIndex { $0.id == set.id } ?? 0) + 1
        return set.isWarmUp ? "W\(n)" : "\(n)"
    }

    private func numberField(value: Binding<Double>, decimal: Bool) -> some View {
        TextField("0", value: value, format: .number.precision(.fractionLength(0...1)))
            .keyboardType(decimal ? .decimalPad : .numberPad)
            .font(Theme.Typography.dataStrong)
            .focused($focused)
            .padding(.horizontal, Theme.Spacing.s)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .background(Theme.Palette.sunken, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
    }

    /// Rest choices the chip cycles through.
    static let restSteps = [0, 45, 60, 90, 120, 150, 180]

    static func nextRest(_ current: Int) -> Int {
        restSteps.first { $0 > current } ?? restSteps[0]
    }

    private func save() {
        focused = false
        do {
            switch mode {
            case .start, .plan:
                let session = try journal.planWorkout(title: title, on: mode == .start ? AppClock.now : date, minutes: minutes, items: items)
                if alsoSaveRoutine { try journal.saveRoutine(name: title, items: items, minutes: minutes) }
                try? context.save()
                onSaved(session)
            case .log:
                let session = try journal.logWorkout(title: title, on: date, minutes: minutes,
                                                     effort: effort == 0 ? nil : effort, items: items)
                try? context.save()
                onSaved(session)
            case .routine:
                try journal.saveRoutine(name: title, items: items, minutes: minutes, existing: routine)
                try? context.save()
            }
            dismiss()
        } catch {
            self.error = "Add at least one exercise with a set."
        }
    }
}

/// Drag the exercises into a new order.
struct ReorderSheet: View {
    @Binding var items: [WorkoutItem]
    let names: [String: String]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(items) { item in
                    HStack {
                        Text(names[item.exerciseKey] ?? item.exerciseKey)
                        Spacer()
                        Text("\(item.sets.count) sets").font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute)
                    }
                }
                .onMove { items.move(fromOffsets: $0, toOffset: $1) }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Reorder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// The hand-built workout tools: start, log, plan and the exercise library. Shared by Today and Plan.
enum WorkoutTool: String, Identifiable {
    case start, log, plan, library
    var id: String { rawValue }
}

struct WorkoutToolsMenu: View {
    @Binding var tool: WorkoutTool?

    var body: some View {
        Menu {
            Button("Start a workout", systemImage: "play") { tool = .start }
            Button("Log a workout", systemImage: "square.and.pencil") { tool = .log }
            Button("Plan a workout", systemImage: "calendar.badge.plus") { tool = .plan }
            Button("Exercise library", systemImage: "books.vertical") { tool = .library }
        } label: {
            Image(systemName: "plus").font(.title3)
                .frame(width: Theme.minTap, height: Theme.minTap)
        }
        .accessibilityLabel("Add a workout")
    }
}

extension View {
    /// The tools' sheets. A workout built to do now opens as soon as its sheet has closed.
    func workoutTools(_ tool: Binding<WorkoutTool?>) -> some View { modifier(WorkoutTools(tool: tool)) }

    /// Runs a workout full screen, then shows its recap.
    func runsWorkout(_ workout: Binding<Presented<Session>?>) -> some View { modifier(WorkoutRunner(workout: workout)) }
}

private struct WorkoutTools: ViewModifier {
    @Binding var tool: WorkoutTool?
    @State private var built: Session?
    @State private var workout: Presented<Session>?

    func body(content: Content) -> some View {
        content
            .sheet(item: $tool, onDismiss: {
                if let built { workout = Presented(built) }
                built = nil
            }) { which in
                NavigationStack {
                    switch which {
                    case .start: WorkoutBuilderView(mode: .start, onSaved: { built = $0 })
                    case .log: WorkoutBuilderView(mode: .log)
                    case .plan: WorkoutBuilderView(mode: .plan)
                    case .library:
                        ExerciseLibraryView()
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) { Button("Close") { tool = nil } }
                            }
                    }
                }
            }
            .runsWorkout($workout)
    }
}

private struct WorkoutRunner: ViewModifier {
    @Binding var workout: Presented<Session>?
    @State private var recap: Presented<Session>?

    func body(content: Content) -> some View {
        content
            .fullScreenCover(item: $workout) { item in
                WorkoutView(session: item.value) { finished in
                    workout = nil
                    if finished { recap = Presented(item.value) }
                }
            }
            .sheet(item: $recap) { item in
                NavigationStack { RecapView(session: item.value, showsDone: true) }
            }
    }
}
