import SwiftData
import SwiftUI

/// Recap after a workout, and the detail view for any day in Plan. Every logged set
/// can be edited here; each edit lands in "Changes and why". A workout still to do shows what is
/// planned instead, and can be started, moved or deleted.
struct RecapView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    let session: Session
    var showsDone = false

    @State private var editing: Presented<WorkoutSet>?
    @State private var changes: [ChangeRecord] = []
    @State private var records: [Metrics.Record] = []
    @State private var repeating = false
    @State private var savedRoutine = false
    @State private var workout: Presented<Session>?
    @State private var moving = false
    @State private var confirmDelete = false

    private var journal: Journal { Journal(context: context) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                if isUpcoming {
                    PlannedWorkoutCard(session: session, onStart: start, onMove: { moving = true })
                    SessionOutline(session: session).card()
                } else if session.kind == .gym {
                    summary
                    if !records.isEmpty {
                        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                            Text("New bests").overline()
                            ForEach(records, id: \.exerciseKey) { recordRow($0) }
                        }
                        .card()
                    }
                    sectionLabel("What you did")
                    whatYouDid.card()
                } else {
                    ActivityRow(session: session).card()
                }
                if !isUpcoming || !changes.isEmpty {
                    sectionLabel("Changes and why")
                    changeList.card()
                }
                if isUpcoming {
                    Button("Delete workout", role: .destructive) { confirmDelete = true }
                        .font(Theme.Typography.bodyStrong)
                        .foregroundStyle(Theme.Palette.danger)
                        .frame(maxWidth: .infinity, minHeight: Theme.minTap)
                }
                if showsDone {
                    Button("Back to Home") { dismiss() }
                        .buttonStyle(GhostButtonStyle())
                }
            }
            .padding(Theme.Spacing.l)
        }
        .background(Theme.Palette.background)
        .navigationTitle(session.date.formatted(.dateTime.weekday(.wide).day().month()))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing, onDismiss: reload) { SetEditor(set: $0.value) }
        .sheet(isPresented: $repeating) {
            NavigationStack {
                WorkoutBuilderView(mode: .plan, startTitle: session.title, startItems: journal.routineItems(from: session))
            }
        }
        .sheet(isPresented: $moving, onDismiss: reload) { MoveSessionSheet(session: session) }
        .fullScreenCover(item: $workout, onDismiss: reload) { item in
            WorkoutView(session: item.value) { _ in workout = nil }
        }
        .confirmationDialog("Delete \(session.title)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete workout", role: .destructive, action: delete)
        } message: {
            Text(isUpcoming ? "It comes off your plan."
                 : "Its sets no longer count towards your history, records, totals or streak.")
        }
        .toolbar {
            if session.kind == .gym {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button(savedRoutine ? "Saved as a routine" : "Save as routine", systemImage: "square.stack") {
                            if (try? journal.saveRoutine(name: session.title, items: journal.routineItems(from: session),
                                                         minutes: session.durationMin ?? session.plannedDurationMin,
                                                         madeBy: session.source == .manual ? "you" : "coach")) != nil {
                                try? context.save()
                                savedRoutine = true
                            }
                        }
                        .disabled(savedRoutine)
                        Button("Repeat on a day", systemImage: "calendar.badge.plus") { repeating = true }
                        Button("Delete workout", systemImage: "trash", role: .destructive) { confirmDelete = true }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel("More")
                }
            }
        }
        .onAppear(perform: reload)
    }

    /// A gym workout still to do, under way or missed: nothing to recap yet.
    private var isUpcoming: Bool { session.kind == .gym && !session.status.isFinished }

    /// Training happens today: a workout planned for another day moves here first.
    private func start() {
        if session.status != .inProgress {
            let today = AppClock.now
            if !JournalCalendar.calendar.isDate(session.date, inSameDayAs: today) {
                guard journal.moveSession(session, to: today, actor: .user, reason: "Started today") != nil else { return }
                try? context.save()
            }
        }
        workout = Presented(session)
    }

    private func delete() {
        WorkoutPlace.clear(for: session.id)
        journal.deleteSession(session)
        try? context.save()
        dismiss()
    }

    private func reload() {
        changes = journal.changes(for: session).filter { ![.startSession, .pauseSession, .resumeSession].contains($0.journalAction) }
        records = Metrics.newRecords(history: journal.samples(before: session.date), new: session.samples)
    }

    // MARK: Sections

    private var summary: some View {
        let done = session.doneSetCount
        let total = session.workingSetCount
        let volume = Metrics.volume(session.samples)
        let partial = done < total
        return VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Pill(text: session.title, tint: Theme.Palette.onHero.opacity(0.16), foreground: Theme.Palette.onHero)
            Text(session.status == .planned ? "Not started"
                 : total == 0 ? "Workout done"
                 : partial ? "Shorter workout, still counts" : "Workout complete")
                .font(Theme.Typography.title)
            if session.status != .planned && total == 0 {
                // Imported or logged without sets: say so, and show the notes it came with.
                Text(session.summary.isEmpty ? "Done, without sets recorded." : "Done, without sets recorded. \(session.summary)")
                    .opacity(0.9)
            } else if session.status != .planned {
                Text(partial ? "You did \(done) of \(total) sets and every one is saved." : "Every planned set, done.")
                    .opacity(0.9)
            }
            HStack {
                stat(session.durationMin.map(String.init) ?? "–", "min")
                stat("\(done)/\(total)", "sets")
                if cardioDone > 0 {
                    stat("\(cardioDone)", "min cardio")
                } else {
                    stat(Int(volume.kg).formatted(), "kg volume")
                }
            }
            .padding(.top, Theme.Spacing.s)
        }
        .foregroundStyle(Theme.Palette.onHero)
        .heroCard()
    }

    /// Minutes of cardio logged.
    private var cardioDone: Int {
        session.entries(in: .cardio).flatMap(\.sets).filter { $0.status == .done }
            .reduce(0) { $0 + ($1.actualSeconds ?? 0) } / 60
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading) {
            Text(value).font(Theme.Typography.numeric)
            Text(label).font(Theme.Typography.caption).opacity(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func recordRow(_ r: Metrics.Record) -> some View {
        let name = session.orderedEntries.first { $0.performedExercise?.key == r.exerciseKey }?.exerciseName ?? r.exerciseKey
        return HStack(spacing: Theme.Spacing.m) {
            Image(systemName: "star.fill").foregroundStyle(Theme.Palette.signal)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(Theme.Typography.bodyStrong)
                Text(r.loadKg == 0 || r.isBodyweight ? Load.set(r.loadKg, r.reps)
                     : "\(Load.set(r.loadKg, r.reps)) · e1RM \(Load.kg(r.value))")
                    .font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute)
            }
        }
    }

    private var whatYouDid: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            ForEach(session.orderedEntries, id: \.id) { entry in
                VStack(alignment: .leading, spacing: 0) {
                    if entry.id == session.entries(in: entry.block).first?.id, session.blocks.count > 1 {
                        Label(entry.block.label, systemImage: WorkoutView.icon(entry.block)).overline()
                            .padding(.bottom, Theme.Spacing.xs)
                    }
                    Text(entry.exerciseName).font(entry.isStrength ? Theme.Typography.heading : Theme.Typography.bodyStrong)
                    if entry.isSwapped { Text("Swapped from \(entry.plannedExercise?.name ?? "")").eyebrow() }
                    ForEach(entry.orderedSets, id: \.id) { set in
                        SetRow(set: set)
                            .onTapGesture { editing = Presented(set) }
                            .accessibilityAddTraits(.isButton)
                    }
                    Button {
                        let set = journal.addSet(to: entry)
                        try? context.save()
                        editing = Presented(set)
                    } label: {
                        Label("Add a missed set", systemImage: "plus").font(Theme.Typography.caption)
                    }
                    .padding(.top, Theme.Spacing.xs)
                }
            }
            Text("Tap a set to correct it. Every change is kept in the history below.").eyebrow()
        }
    }

    private var changeList: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            if changes.isEmpty {
                Text("No changes. You did the plan as written.").foregroundStyle(Theme.Palette.mute)
            }
            ForEach(changes, id: \.id) { change in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(describe(change)).font(Theme.Typography.body)
                        Text(meta(change)).eyebrow()
                        if let why = change.why {
                            WhyDetails(reason: why).padding(.top, 2)
                        }
                    }
                    Spacer()
                    if canUndo(change) {
                        Button("Undo") {
                            if change.reasonCode != nil { ProposalActions(context: context).undoRecord(change) } else { journal.undo(change) }
                            try? context.save()
                            reload()
                        }
                        .font(Theme.Typography.caption)
                    }
                }
            }
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text).overline()
            .padding(.top, Theme.Spacing.s).padding(.leading, Theme.Spacing.xs)
    }

    // MARK: Describing changes

    private func setName(_ id: UUID?) -> String {
        guard let id, let set = session.allSets.first(where: { $0.id == id }) else { return "a set" }
        return "\(set.entry?.exerciseName ?? "") set \(set.label)"
    }

    private func exerciseName(_ key: String?) -> String {
        let entries = session.orderedEntries
        let match = entries.lazy.compactMap { e in [e.plannedExercise, e.performedExercise].compactMap { $0 }.first { $0.key == key } }.first
        return match?.name ?? key.flatMap { journal.exercise(key: $0)?.name } ?? "an exercise"
    }

    private func entryName(_ id: UUID?) -> String {
        session.orderedEntries.first { $0.id == id }?.exerciseName ?? "an exercise"
    }

    private func value(_ d: [String: String]) -> String? {
        if let secs = d["actualSeconds"].flatMap(Int.init) {
            var s = Load.duration(secs)
            if let km = d["actualDistanceKm"].flatMap(Double.init) { s += " · \(Load.km(km))" }
            return s
        }
        guard let reps = d["actualReps"] else { return nil }
        let load = Double(d["actualLoadKg"] ?? "0") ?? 0
        return Load.set(load, Int(reps) ?? 0)
    }

    private func describe(_ c: ChangeRecord) -> String {
        let target = setName(c.targetIDs.first)
        switch c.journalAction {
        case .logSet: return "Logged \(target): \(value(c.after) ?? "")"
        case .editSet:
            if let was = value(c.before), let now = value(c.after) { return "Corrected \(target) from \(was) to \(now)" }
            return "Edited \(target)"
        case .skipSet: return "Skipped \(target)"
        case .addSet: return "Added \(target)"
        case .deleteSet: return "Deleted a set"
        case .reviseTargets:
            if c.reasonCode != nil, let name = c.targetIDs.lazy.compactMap({ id in self.session.allSets.first { $0.id == id }?.entry?.exerciseName }).first {
                return "\(name): \(CoachChangeText.short(c))"
            }
            return "Revised targets on \(c.targetIDs.count) sets"
        case .coachAddSets: return "\(entryName(c.targetIDs.last)): \(CoachChangeText.short(c))"
        case .coachRemoveSets: return "\(entryName(c.targetIDs.last)): \(CoachChangeText.short(c))"
        case .endSession: return c.after["status"] == SessionStatus.endedEarly.rawValue ? "Ended early" : "Finished the workout"
        case .swapExercise: return "Swapped \(exerciseName(c.before["exercise"])) for \(exerciseName(c.after["exercise"]))"
        case .undoSwap: return "Back to \(exerciseName(c.after["exercise"]))"
        case .extendRest: return "Rest set to \(c.after["restSeconds"] ?? "") seconds"
        case .shortenSession: return "Shortened the session, \(c.after["skippedSets"] ?? "0") sets skipped"
        case .stopExercise: return "Stopped \(entryName(c.targetIDs.first)) for pain"
        case .moveSession: return "Moved to another day"
        case .planWorkout: return "Planned by you"
        case .discardSession: return "Put back in the plan"
        case .logWorkout: return "Logged by hand"
        case .importActivity: return c.reason
        case .undo: return "Undid a change"
        case .coachPlanSession: return "Planned by the coach"
        case .deleteSession: return "Deleted"
        case .coachAddExercise: return "Added \(exerciseName(c.after["exercise"]))"
        case .coachRemoveExercise: return "Took out \(exerciseName(c.after["exercise"]))"
        case .coachMoveExercise: return "Moved \(entryName(c.targetIDs.first))"
        default: return EvidenceText.words(c.action)
        }
    }

    private func meta(_ c: ChangeRecord) -> String {
        var parts: [String] = []
        if !c.scope.label.isEmpty { parts.append(c.scope.label) }
        if !c.reason.isEmpty && c.journalAction != .importActivity && c.reasonCode == nil { parts.append(c.reason) }
        parts.append(c.at.formatted(date: .omitted, time: .shortened))
        if c.actor == .coach { parts.append("by coach") }
        return parts.joined(separator: " · ")
    }

    private func canUndo(_ c: ChangeRecord) -> Bool {
        guard let a = c.journalAction else { return false }
        if c.reasonCode != nil {
            return [.reviseTargets, .editSet, .coachAddSets, .coachRemoveSets, .swapExercise, .moveSession,
                    .coachAddExercise, .coachRemoveExercise, .coachMoveExercise].contains(a)
                && !changes.contains { $0.reverts == c.id }
        }
        guard [.editSet, .skipSet, .reviseTargets].contains(a) else { return false }
        return !changes.contains { $0.reverts == c.id }
    }
}
