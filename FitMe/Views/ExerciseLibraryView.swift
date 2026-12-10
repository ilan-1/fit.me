import SwiftData
import SwiftUI

/// Every exercise, searchable and filtered by muscle and equipment. Browsing opens an
/// exercise's details; picking (from the workout builder) returns the chosen exercises.
struct ExerciseLibraryView: View {
    enum Mode {
        case browse
        case pick(([Exercise]) -> Void)
    }

    var mode: Mode = .browse

    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Exercise.name) private var exercises: [Exercise]
    @Query private var profiles: [EquipmentProfile]
    @State private var search = ""
    @State private var muscle: MuscleGroup?
    @State private var kind: ExerciseKind?
    @State private var myEquipmentOnly = false
    @State private var picked: [String] = []
    @State private var creating = false

    private var isPicking: Bool { if case .pick = mode { true } else { false } }

    private var myEquipment: Set<String>? {
        guard let items = profiles.first?.equipment, !items.isEmpty else { return nil }
        return Set(items + ["bodyweight"])
    }

    private var shown: [Exercise] {
        exercises.filter { e in
            (muscle == nil || e.muscleGroup == muscle)
                && (kind == nil || e.kind == kind)
                && (!myEquipmentOnly || myEquipment.map { Set(e.equipment).isSubset(of: $0) } ?? true)
                && (search.isEmpty || e.name.localizedCaseInsensitiveContains(search)
                    || e.muscleGroup.label.localizedCaseInsensitiveContains(search)
                    || e.equipment.contains { EquipmentLabel.label($0).localizedCaseInsensitiveContains(search) })
        }
    }

    /// Strength by muscle, then pre-workout mobility, stretches and cardio in their own sections.
    private var groups: [(String, [Exercise])] {
        let strength = shown.filter { $0.kind == .strength }
        let byMuscle = Dictionary(grouping: strength, by: \.muscleGroup)
        var out: [(String, [Exercise])] = MuscleGroup.allCases.compactMap { m in byMuscle[m].map { (m.label, $0) } }
        for k in [ExerciseKind.mobility, .stretch, .cardio] {
            let items = shown.filter { $0.kind == k }
            if !items.isEmpty { out.append((Self.sectionTitle(k), items)) }
        }
        return out
    }

    static func sectionTitle(_ k: ExerciseKind) -> String {
        switch k {
        case .strength: "Strength"
        case .mobility: "Pre-workout mobility"
        case .stretch: "Post-workout stretches"
        case .cardio: "Cardio"
        }
    }

    var body: some View {
        List {
            if shown.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                        Text("No exercise matches").font(Theme.Typography.bodyStrong)
                        Button("Make “\(search.isEmpty ? "a new exercise" : search)”") { creating = true }
                    }
                }
            }
            ForEach(groups, id: \.0) { group, items in
                Section {
                    ForEach(items, id: \.id) { row($0) }
                } header: {
                    HStack {
                        Text(group).overline()
                        Spacer()
                        Text("\(items.count)").font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .contentMargins(.top, Theme.Spacing.xs, for: .scrollContent)
        .safeAreaInset(edge: .top, spacing: 0) {
            filters.background(Theme.Palette.background)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.Palette.background)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search \(exercises.count) exercises")
        .navigationTitle(isPicking ? "Add exercises" : "Exercises")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isPicking {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(picked.isEmpty ? "Add" : "Add \(picked.count)") { finishPick() }
                        .disabled(picked.isEmpty)
                        .fontWeight(.semibold)
                }
            }
            ToolbarItem(placement: isPicking ? .bottomBar : .primaryAction) {
                Button { creating = true } label: { Label("New exercise", systemImage: "plus") }
            }
        }
        .navigationDestination(for: Exercise.self) { ExerciseDetailView(exercise: $0) }
        .sheet(isPresented: $creating) {
            NavigationStack {
                CustomExerciseView(prefillName: search) { made in
                    if isPicking { picked.append(made.key) }
                    search = ""
                }
            }
        }
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Spacing.s) {
                    chip("Everything", selected: kind == nil) { kind = nil }
                    ForEach(ExerciseKind.allCases) { k in
                        chip(k.label, selected: kind == k) { kind = kind == k ? nil : k }
                    }
                }
                .padding(.horizontal, Theme.Spacing.l)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Spacing.s) {
                    chip("All", selected: muscle == nil) { muscle = nil }
                    ForEach(MuscleGroup.allCases) { m in
                        chip(m.label, selected: muscle == m) { muscle = muscle == m ? nil : m }
                    }
                }
                .padding(.horizontal, Theme.Spacing.l)
            }
            if myEquipment != nil {
                Toggle("Only my equipment", isOn: $myEquipmentOnly)
                    .font(Theme.Typography.caption)
                    .tint(Theme.Palette.ink)
                    .padding(.horizontal, Theme.Spacing.l)
                    .padding(.vertical, 2)
            }
        }
        .padding(.vertical, Theme.Spacing.s)
    }

    private func chip(_ text: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(Theme.Typography.caption)
                .padding(.horizontal, 12)
                .frame(minHeight: 34)
                .foregroundStyle(selected ? Theme.Palette.onAccent : Theme.Palette.ink)
                .background(selected ? Theme.Palette.ink : Theme.Palette.card, in: Capsule())
                .overlay(Capsule().strokeBorder(selected ? .clear : Theme.Palette.line))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func row(_ e: Exercise) -> some View {
        if isPicking {
            Button { toggle(e) } label: {
                HStack {
                    ExerciseRowLabel(exercise: e)
                    Spacer()
                    if let n = picked.firstIndex(of: e.key) {
                        Text("\(n + 1)")
                            .font(Theme.Typography.dataSmall)
                            .frame(width: 26, height: 26)
                            .foregroundStyle(Theme.Palette.onAccent)
                            .background(Theme.Palette.ink, in: Circle())
                    } else {
                        Circle().strokeBorder(Theme.Palette.line, lineWidth: 1.5).frame(width: 26, height: 26)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground(Theme.Palette.card)
        } else {
            NavigationLink(value: e) { ExerciseRowLabel(exercise: e) }
                .listRowBackground(Theme.Palette.card)
        }
    }

    private func toggle(_ e: Exercise) {
        if let i = picked.firstIndex(of: e.key) { picked.remove(at: i) } else { picked.append(e.key) }
    }

    private func finishPick() {
        guard case .pick(let done) = mode else { return }
        let byKey = Dictionary(exercises.map { ($0.key, $0) }) { a, _ in a }
        done(picked.compactMap { byKey[$0] })
        dismiss()
    }
}

struct ExerciseRowLabel: View {
    let exercise: Exercise

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Theme.Spacing.s) {
                Text(exercise.name).font(Theme.Typography.bodyStrong).foregroundStyle(Theme.Palette.ink)
                if exercise.isCustom { Pill(text: "Yours", tint: Theme.Palette.sunken, foreground: Theme.Palette.ink) }
            }
            Text(details).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
        }
        .padding(.vertical, 2)
    }

    private var details: String {
        var parts = [EquipmentLabel.summary(exercise.equipment)]
        if exercise.isPerSide { parts.append("per side") }
        return parts.joined(separator: " · ")
    }
}

/// One exercise: how to do it, the last time you did it and your best set.
struct ExerciseDetailView: View {
    let exercise: Exercise
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var confirmDelete = false

    private var journal: Journal { Journal(context: context) }

    var body: some View {
        let history = journal.history(exerciseKey: exercise.key, before: .distantFuture, sessions: 5)
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(exercise.kind == .strength ? exercise.muscleGroup.label
                         : "\(Self.kindLabel(exercise.kind)) · \(exercise.muscleGroup.label)").eyebrow()
                    Text(exercise.name).font(Theme.Typography.title)
                }
                HStack(spacing: Theme.Spacing.s) {
                    ForEach(exercise.equipment, id: \.self) { Pill(text: EquipmentLabel.label($0), tint: Theme.Palette.sunken, foreground: Theme.Palette.ink) }
                    if exercise.isPerSide { Pill(text: "Per side", tint: Theme.Palette.sunken, foreground: Theme.Palette.ink) }
                }
                if !exercise.cue.isEmpty {
                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        Text("Coach's cue").overline()
                        Text(exercise.cue).font(Theme.Typography.body)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card()
                }
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    Text("Your history").overline()
                    if history.isEmpty {
                        Text("Not logged yet.").foregroundStyle(Theme.Palette.mute)
                    } else {
                        if let best = bestSet(history.flatMap { $0 }) {
                            HStack {
                                Text("Best set").font(Theme.Typography.bodyStrong)
                                Spacer()
                                Text(best).font(Theme.Typography.dataStrong)
                            }
                        }
                        ForEach(Array(history.enumerated()), id: \.offset) { _, sets in
                            HStack(alignment: .firstTextBaseline) {
                                Text(sets.first?.entry?.session?.date ?? .now, format: .dateTime.day().month())
                                    .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                                    .frame(width: 60, alignment: .leading)
                                Text(line(sets)).font(Theme.Typography.data)
                                Spacer()
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, Theme.Spacing.l)
        }
        .background(Theme.Palette.background)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if exercise.isCustom {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Edit", systemImage: "pencil") { editing = true }
                        Button("Delete", systemImage: "trash", role: .destructive) { confirmDelete = true }
                            .disabled(journal.isUsed(exercise))
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
        }
        .sheet(isPresented: $editing) {
            NavigationStack { CustomExerciseView(editing: exercise) }
        }
        .confirmationDialog("Delete \(exercise.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete exercise", role: .destructive) {
                if journal.deleteCustomExercise(exercise) {
                    try? context.save()
                    dismiss()
                }
            }
        } message: {
            Text("It isn't in any workout, so no history is lost.")
        }
    }

    static func kindLabel(_ k: ExerciseKind) -> String { ExerciseLibraryView.sectionTitle(k) }

    private func line(_ sets: [WorkoutSet]) -> String {
        if sets.first?.isTimed == true { return sets.map(\.actualText).joined(separator: ", ") }
        let load = sets.first?.actualLoadKg ?? 0
        let reps = sets.compactMap(\.actualReps).map(String.init).joined(separator: ", ")
        return load == 0 ? "\(reps) reps" : "\(Load.kg(load)) × \(reps)"
    }

    private func bestSet(_ sets: [WorkoutSet]) -> String? {
        if sets.first?.isTimed == true { return nil }
        return sets.max { a, b in
            let la = a.actualLoadKg ?? 0, lb = b.actualLoadKg ?? 0
            return la == lb ? (a.actualReps ?? 0) < (b.actualReps ?? 0) : la < lb
        }.map { Load.set($0.actualLoadKg ?? 0, $0.actualReps ?? 0) }
    }
}

/// Make or edit your own exercise: a name, a muscle group and equipment.
struct CustomExerciseView: View {
    var editing: Exercise?
    var prefillName = ""
    var onSave: (Exercise) -> Void = { _ in }

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var muscle: MuscleGroup = .chest
    @State private var equipment: Set<String> = []
    @State private var perSide = false
    @State private var bodyweight = false
    @State private var error: String?

    init(editing: Exercise? = nil, prefillName: String = "", onSave: @escaping (Exercise) -> Void = { _ in }) {
        self.editing = editing
        self.prefillName = prefillName
        self.onSave = onSave
    }

    var body: some View {
        Form {
            Section {
                TextField("Name, for example Landmine press", text: $name)
                    .font(Theme.Typography.bodyStrong)
            } footer: {
                if let error { Text(error).foregroundStyle(Theme.Palette.danger) }
            }
            Section {
                Picker("Muscle group", selection: $muscle) {
                    ForEach(MuscleGroup.allCases) { Text($0.label).tag($0) }
                }
            }
            Section {
                ForEach(EquipmentLabel.order.filter { $0 != "bodyweight" }, id: \.self) { word in
                    Button {
                        if equipment.contains(word) { equipment.remove(word) } else { equipment.insert(word) }
                    } label: {
                        HStack {
                            Text(EquipmentLabel.label(word)).foregroundStyle(Theme.Palette.ink)
                            Spacer()
                            if equipment.contains(word) { Image(systemName: "checkmark").foregroundStyle(Theme.Palette.ink) }
                        }
                    }
                }
            } header: { Text("Equipment") } footer: { Text("Leave empty for body weight.") }
            Section {
                Toggle("One arm or one leg at a time", isOn: $perSide)
                Toggle("Body weight (log reps, load optional)", isOn: $bodyweight)
            }
            .tint(Theme.Palette.ink)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.Palette.background)
        .navigationTitle(editing == nil ? "New exercise" : "Edit exercise")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }
                    .fontWeight(.semibold)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .onAppear(perform: load)
    }

    private func load() {
        if let e = editing {
            name = e.name
            muscle = e.muscleGroup
            equipment = Set(e.equipment.filter { $0 != "bodyweight" })
            perSide = e.isPerSide
            bodyweight = e.isBodyweight
        } else {
            name = prefillName
        }
    }

    private func save() {
        let journal = Journal(context: context)
        let gear = EquipmentLabel.order.filter(equipment.contains)
        do {
            if let e = editing {
                try journal.editCustomExercise(e, name: name, muscle: muscle, equipment: gear,
                                               isPerSide: perSide, isBodyweight: bodyweight)
                try? context.save()
                onSave(e)
            } else {
                let made = try journal.addCustomExercise(name: name, muscle: muscle, equipment: gear,
                                                         isPerSide: perSide, isBodyweight: bodyweight)
                try? context.save()
                onSave(made)
            }
            dismiss()
        } catch Journal.LibraryError.duplicateName {
            error = "There's already an exercise with that name."
        } catch {
            self.error = "Give the exercise a name."
        }
    }
}
