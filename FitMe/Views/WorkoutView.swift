import SwiftData
import SwiftUI

/// The active workout: one exercise at a time, set by set. Logging a set saves
/// at once and starts the rest timer.
struct WorkoutView: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatGPTAccount.self) private var account
    @Query private var profiles: [EquipmentProfile]

    let session: Session
    /// Called with true when the workout was finished, false when the user stepped back.
    var onClose: (Bool) -> Void

    @State private var current = 0
    @State private var load: Double = 0
    @State private var reps = 0
    @State private var rir: Int?
    @State private var restEnd: Date?
    @State private var restLength: TimeInterval = 90
    @State private var editing: Presented<WorkoutSet>?
    @State private var finishing = false
    @State private var finishSkip: SkipReason = .notDone
    @State private var finishNote = ""
    @State private var coach: CoachConversation?
    @State private var loggedCount = 0
    @AppStorage(WorkoutPrefs.keepAwakeKey) private var keepAwake = true
    @AppStorage(WorkoutPrefs.hapticsKey) private var haptics = true

    private var journal: Journal { Journal(context: context) }
    private var entries: [ExerciseEntry] { session.orderedEntries }
    private var entry: ExerciseEntry? { entries.indices.contains(current) ? entries[current] : nil }

    var body: some View {
        VStack(spacing: 0) {
            header
            exerciseNav
            ScrollView {
                VStack(spacing: Theme.Spacing.m) {
                    if let entry { exerciseCard(entry) }
                    if let coach {
                        AskCoachCard(conversation: coach, current: entry,
                                     restSecondsLeft: { restEnd.map { max(0, Int($0.timeIntervalSinceNow)) } },
                                     onEffects: handle)
                    }
                }
                .padding(Theme.Spacing.l)
            }
        }
        .background(Theme.Palette.background)
        .sensoryFeedback(.success, trigger: loggedCount) { _, _ in haptics }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = keepAwake
            journal.start(session)
            try? context.save()
            if coach == nil {
                coach = CoachConversation(session: session, context: context, model: ChatGPTResponses(account: account))
            }
            current = entries.firstIndex { !$0.isComplete } ?? 0
            syncInputs()
        }
        .sheet(item: $editing, onDismiss: syncInputs) { SetEditor(set: $0.value) }
        .sheet(isPresented: $finishing) {
            FinishSheet(session: session) { effort in
                journal.finish(session, effort: effort, skipRemainingAs: finishSkip, note: finishNote)
                try? context.save()
                finishing = false
                onClose(true)
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: Theme.Spacing.m) {
            Button { onClose(false) } label: { Image(systemName: "chevron.left").font(.title3.weight(.semibold)) }
                .frame(width: Theme.minTap, height: Theme.minTap)
                .accessibilityLabel("Back to Today")
            VStack(alignment: .leading, spacing: 0) {
                Text(session.title).font(Theme.Typography.bodyStrong)
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text("\(Self.clock(ctx.date.timeIntervalSince(session.startedAt ?? ctx.date))) elapsed").font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute)
                }
            }
            Spacer()
            Button("Finish") { startFinish() }
                .font(Theme.Typography.bodyStrong)
                .foregroundStyle(Theme.Palette.ink)
                .padding(.horizontal, Theme.Spacing.m)
                .frame(minHeight: Theme.minTap)
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.Palette.line))
        }
        .padding(.horizontal, Theme.Spacing.s)
        .padding(.vertical, Theme.Spacing.s)
        .background(Theme.Palette.card)
    }

    private var exerciseNav: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Spacing.s) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { i, e in
                    Button {
                        current = i
                        syncInputs()
                    } label: {
                        HStack(spacing: 4) {
                            if e.isComplete { Image(systemName: "checkmark") }
                            Text("\(i + 1). \(e.exerciseName)")
                        }
                        .font(Theme.Typography.caption)
                        .padding(.horizontal, Theme.Spacing.m)
                        .frame(minHeight: 34)
                        .foregroundStyle(i == current ? Theme.Palette.onAccent : Theme.Palette.ink)
                        .background(i == current ? Theme.Palette.accent : Theme.Palette.card,
                                    in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control)
                            .strokeBorder(Theme.Palette.line, lineWidth: i == current ? 0 : 1))
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, Theme.Spacing.s)
        }
    }

    // MARK: Exercise

    private func exerciseCard(_ entry: ExerciseEntry) -> some View {
        let exercise = entry.performedExercise
        let next = entry.nextSet
        let shown = entry.workingSets.first { $0.status == .toDo } ?? entry.workingSets.last
        return VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text("Exercise \(current + 1) of \(entries.count)\(entry.isSwapped ? " · swapped from \(entry.plannedExercise?.name ?? "")" : "")")
                .eyebrow()
            Text(entry.exerciseName).font(Theme.Typography.title)
            if let cue = exercise?.cue, !cue.isEmpty {
                Text(cue).foregroundStyle(Theme.Palette.mute)
            }
            HStack(alignment: .top, spacing: Theme.Spacing.m) {
                infoBox("Target", shown.map { "\(entry.workingSets.count) × \(Load.set($0.targetLoadKg, $0.targetReps))" } ?? "–")
                infoBox("Last time", exercise.flatMap { journal.lastTime(exerciseKey: $0.key, before: session.date) } ?? "First time")
            }

            VStack(spacing: 0) {
                ForEach(entry.orderedSets, id: \.id) { set in
                    SetRow(set: set, isNext: set.id == next?.id)
                        .onTapGesture { if set.status != .toDo { editing = Presented(set) } }
                        .accessibilityAddTraits(set.status != .toDo ? .isButton : [])
                    if set.id != entry.orderedSets.last?.id { Divider() }
                }
            }

            if let restEnd { restBar(restEnd) }

            if let next {
                LoadRepsInputs(load: $load, reps: $reps,
                               step: profiles.first?.step(for: exercise?.equipment ?? []) ?? 2.5,
                               isBodyweight: exercise?.isBodyweight ?? false)
                if next.setType == .working { RIRPicker(value: $rir) }
                Button("Log set \(next.label)") { log(next, in: entry) }
                    .buttonStyle(PrimaryButtonStyle.signal)
                HStack {
                    Menu("Skip set") {
                        ForEach(SkipReason.allCases, id: \.self) { reason in
                            Button(reason.label) {
                                journal.skip(next, reason: reason)
                                try? context.save()
                                syncInputs()
                            }
                        }
                    }
                    Spacer()
                    Button("Add a set") {
                        journal.addSet(to: entry)
                        try? context.save()
                    }
                }
                .font(Theme.Typography.body)
                .foregroundStyle(Theme.Palette.mute)
            } else if let nextIndex = nextIncompleteIndex {
                Button("Next exercise: \(entries[nextIndex].exerciseName)") {
                    current = nextIndex
                    syncInputs()
                }
                .buttonStyle(PrimaryButtonStyle())
            } else {
                Button("Finish workout") { startFinish() }
                    .buttonStyle(PrimaryButtonStyle.signal)
            }
        }
        .card()
    }

    private func infoBox(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).eyebrow()
            Text(value).font(Theme.Typography.dataStrong)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.Spacing.m)
        .background(Theme.Palette.background, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
    }

    private func restBar(_ end: Date) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let left = max(0, end.timeIntervalSince(ctx.date))
            HStack(spacing: Theme.Spacing.m) {
                Text(left > 0 ? Self.clock(left) : "Rest done")
                    .font(Theme.Typography.dataStrong)
                ProgressView(value: restLength > 0 ? left / restLength : 0)
                    .tint(Theme.Palette.accent)
                Button("+15 s") {
                    restEnd = max(end, .now).addingTimeInterval(15)
                    restLength += 15
                }
                Button("Skip") { restEnd = nil }
            }
            .font(Theme.Typography.caption)
            .padding(Theme.Spacing.m)
            .background(Theme.Palette.accentSoft, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
        }
    }

    // MARK: Actions

    private var nextIncompleteIndex: Int? {
        let after = entries.indices.filter { $0 > current && !entries[$0].isComplete }
        return after.first ?? entries.indices.first { !entries[$0].isComplete }
    }

    private func log(_ set: WorkoutSet, in entry: ExerciseEntry) {
        journal.log(set, loadKg: load, reps: reps, repsInReserve: rir)
        try? context.save()
        loggedCount += 1
        restLength = TimeInterval(entry.restSeconds)
        restEnd = .now.addingTimeInterval(restLength)
        syncInputs()
    }

    private func startFinish(_ skip: SkipReason = .notDone, note: String = "") {
        finishSkip = skip
        finishNote = note
        finishing = true
    }

    /// Carries out what a tapped coach option asks of the screen.
    private func handle(_ effects: [CoachEffect]) {
        for effect in effects {
            switch effect {
            case .refresh:
                // Stay on the exercise unless it is finished; then move to the next one.
                if entry?.isComplete == true, let next = nextIncompleteIndex { current = next }
                syncInputs()
            case .extendRest(let seconds):
                if let end = restEnd {
                    restEnd = max(end, .now).addingTimeInterval(TimeInterval(seconds))
                    restLength += TimeInterval(seconds)
                }
            case .finish(let skip, let note):
                startFinish(skip, note: note)
            }
        }
    }

    private func syncInputs() {
        guard let next = entry?.nextSet else { return }
        load = next.targetLoadKg
        reps = next.targetReps
        rir = nil
    }

    static func clock(_ interval: TimeInterval) -> String {
        let s = max(0, Int(interval))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Ask for effort and save. Sets not done are saved as skipped.
struct FinishSheet: View {
    let session: Session
    let onSave: (Int?) -> Void
    @State private var effort: Int?

    var body: some View {
        let left = session.allSets.filter { $0.status == .toDo && $0.setType == .working }.count
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            Text("Finish workout").font(Theme.Typography.title)
            if left > 0 {
                Text("\(left) working \(left == 1 ? "set is" : "sets are") not done. They'll be saved as skipped, and every set you logged is kept.")
                    .foregroundStyle(Theme.Palette.mute)
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                Text("How hard was it? 1 is easy, 10 is all-out.").eyebrow()
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 6) {
                    ForEach(1...10, id: \.self) { n in
                        Button { effort = n } label: {
                            Text("\(n)")
                                .font(Theme.Typography.bodyStrong)
                                .frame(maxWidth: .infinity, minHeight: Theme.minTap)
                                .foregroundStyle(effort == n ? Theme.Palette.onAccent : Theme.Palette.ink)
                                .background(effort == n ? Theme.Palette.accent : Theme.Palette.background,
                                            in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                }
            }
            Button("Save workout") { onSave(effort) }
                .buttonStyle(PrimaryButtonStyle())
        }
        .padding(Theme.Spacing.xl)
        .presentationDetents([.medium])
    }
}
