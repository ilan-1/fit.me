import SwiftData
import SwiftUI

/// The active workout: one exercise at a time, set by set. Logging a set saves
/// at once and starts the rest timer.
struct WorkoutView: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatGPTAccount.self) private var account
    @Environment(HealthService.self) private var health
    @Query private var profiles: [EquipmentProfile]

    let session: Session
    /// Called with true when the workout was finished, false when the user stepped back.
    var onClose: (Bool) -> Void

    @State private var current = 0
    @State private var load: Double = 0
    @State private var reps = 0
    @State private var seconds = 30
    @State private var distanceKm: Double = 0
    /// A running countdown for a hold or a cardio piece.
    @State private var holdEnd: Date?
    @State private var restEnd: Date?
    @State private var restLength: TimeInterval = 90
    @State private var editing: Presented<WorkoutSet>?
    @State private var finishing = false
    @State private var finishSkip: SkipReason = .notDone
    @State private var finishNote = ""
    @State private var agent: CoachAgent?
    @State private var link: WorkoutLink?
    @State private var coachSheet = false
    /// The working set waiting for its one-tap check-in.
    @State private var checkInSetID: UUID?
    @State private var nudge: WorkoutNudge?
    /// The nudge's change once applied, for Undo.
    @State private var nudgeRecord: ChangeRecord?
    @State private var loggedCount = 0
    @AppStorage(CoachApplyMode.storageKey) private var applyModeRaw = CoachApplyMode.askFirst.rawValue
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
                    WorkoutCoachCard(agent: agent, session: session, current: entry, send: askCoach,
                                     onOpen: { coachSheet = true },
                                     onFinish: { startFinish(.notDone, note: $0) },
                                     onStopExercise: stopCurrentExercise)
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
            current = entries.firstIndex { !$0.isComplete } ?? 0
            setUpCoach()
            syncInputs()
        }
        .onChange(of: current) { link?.currentEntryID = entry?.id }
        .onChange(of: agent?.changeTick) { coachChanged() }
        .sheet(isPresented: $coachSheet) {
            if let agent { WorkoutCoachSheet(agent: agent, session: session, send: askCoach) }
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
                .accessibilityLabel("Back to Home")
            VStack(alignment: .leading, spacing: 0) {
                Text(session.title).font(Theme.Typography.bodyStrong)
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text(session.isPaused ? "Paused · \(Self.clock(session.activeSeconds(at: ctx.date)))"
                         : "\(Self.clock(session.activeSeconds(at: ctx.date))) elapsed")
                        .font(Theme.Typography.dataSmall)
                        .foregroundStyle(session.isPaused ? Theme.Palette.signalText : Theme.Palette.mute)
                }
            }
            Spacer()
            Button {
                if session.isPaused { journal.resume(session) } else { journal.pause(session) }
                try? context.save()
            } label: {
                Image(systemName: session.isPaused ? "play.fill" : "pause.fill")
                    .frame(width: Theme.minTap, height: Theme.minTap)
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.Palette.line))
            }
            .foregroundStyle(Theme.Palette.ink)
            .accessibilityLabel(session.isPaused ? "Resume workout" : "Pause workout")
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
                            if e.isComplete {
                                Image(systemName: "checkmark")
                            } else if e.block != .main {
                                Image(systemName: Self.icon(e.block))
                            }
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
        let blockEntries = entries.filter { $0.block == entry.block }
        let place = (blockEntries.firstIndex { $0.id == entry.id } ?? 0) + 1
        return VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text("\(entry.block.label) · \(place) of \(blockEntries.count)\(entry.isSwapped ? " · swapped from \(entry.plannedExercise?.name ?? "")" : "")")
                .eyebrow()
            Text(entry.exerciseName).font(Theme.Typography.title)
            if let cue = exercise?.cue, !cue.isEmpty {
                Text(cue).foregroundStyle(Theme.Palette.mute)
            }
            if !entry.note.isEmpty {
                Label(entry.note, systemImage: "quote.bubble").font(Theme.Typography.body)
            }
            HStack(alignment: .top, spacing: Theme.Spacing.m) {
                infoBox("Target", shown.map { entry.workingSets.count > 1 ? "\(entry.workingSets.count) × \($0.targetText)" : $0.targetText } ?? "–")
                infoBox("Last time", exercise.flatMap { journal.lastTime(exerciseKey: $0.key, before: session.date) } ?? "First time")
            }
            if let line = WorkoutCoachLine.text(for: entry, journal: journal, changeReason: todaysChangeReason(entry)) {
                WorkoutCoachLineView(text: line, onTap: agent == nil ? nil : { coachSheet = true })
            }

            VStack(spacing: 0) {
                ForEach(entry.orderedSets, id: \.id) { set in
                    SetRow(set: set, isNext: set.id == next?.id)
                        .onTapGesture { if set.status != .toDo { editing = Presented(set) } }
                        .accessibilityAddTraits(set.status != .toDo ? .isButton : [])
                    if set.id != entry.orderedSets.last?.id { Divider() }
                }
            }

            if let id = checkInSetID, let set = entry.workingSets.first(where: { $0.id == id }) {
                SetCheckInRow(set: set, onPick: { checkIn(set, rir: $0, tooHeavy: $1) }, onDismiss: { checkInSetID = nil })
            }
            if let nudge, nudge.entryID == entry.id {
                NudgeCard(nudge: nudge, appliedText: nudgeRecord.map { _ in appliedText(nudge) }, canAsk: agent != nil,
                          onApply: { applyNudge(nudge) }, onKeep: { self.nudge = nil },
                          onUndo: undoNudge, onAsk: { askCoach("Why \(nudge.text.lowercased())") })
            }

            if let restEnd { restBar(restEnd) }

            if let next {
                if next.isTimed {
                    TimeInputs(seconds: $seconds, distanceKm: $distanceKm, showsDistance: exercise?.kind == .cardio)
                    if let holdEnd {
                        holdBar(holdEnd)
                    } else {
                        Button {
                            holdEnd = .now.addingTimeInterval(TimeInterval(seconds))
                            restEnd = nil
                        } label: {
                            Label("Start \(Load.duration(seconds)) timer", systemImage: "timer")
                        }
                        .buttonStyle(GhostButtonStyle())
                    }
                } else {
                    LoadRepsInputs(load: $load, reps: $reps,
                                   step: profiles.first?.step(for: exercise?.equipment ?? []) ?? 2.5,
                                   isBodyweight: exercise?.isBodyweight ?? false)
                }
                Button(logLabel(next, in: entry)) { log(next, in: entry) }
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

    /// Counts down a hold or a cardio piece; buzzes when time is up.
    private func holdBar(_ end: Date) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let left = max(0, end.timeIntervalSince(ctx.date))
            HStack(spacing: Theme.Spacing.m) {
                Text(left > 0 ? Self.clock(left) : "Time")
                    .font(Theme.Typography.dataStrong)
                ProgressView(value: seconds > 0 ? left / TimeInterval(seconds) : 0)
                    .tint(Theme.Palette.signal)
                Button("Stop") {
                    // Log what was actually held.
                    seconds = max(5, seconds - Int(left.rounded()))
                    holdEnd = nil
                }
            }
            .font(Theme.Typography.caption)
            .padding(Theme.Spacing.m)
            .background(Theme.Palette.accentSoft, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
            .sensoryFeedback(.success, trigger: left == 0) { _, done in done && haptics }
        }
    }

    private func logLabel(_ set: WorkoutSet, in entry: ExerciseEntry) -> String {
        switch entry.block {
        case .main: return "Log set \(set.label)"
        case .cardio: return entry.workingSets.count > 1 ? "Log round \(set.label)" : "Log cardio"
        case .preWorkout, .postWorkout:
            return entry.workingSets.count > 1 ? "Done · \(set.label) of \(entry.workingSets.count)" : "Done"
        }
    }

    static func icon(_ block: SessionBlock) -> String {
        switch block {
        case .preWorkout: "figure.flexibility"
        case .main: "dumbbell"
        case .cardio: "heart"
        case .postWorkout: "figure.cooldown"
        }
    }

    // MARK: Actions

    private var nextIncompleteIndex: Int? {
        let after = entries.indices.filter { $0 > current && !entries[$0].isComplete }
        return after.first ?? entries.indices.first { !entries[$0].isComplete }
    }

    private func log(_ set: WorkoutSet, in entry: ExerciseEntry) {
        // Logging a set means training again.
        if session.isPaused { journal.resume(session) }
        if set.isTimed {
            journal.log(set, loadKg: 0, reps: 0, seconds: seconds, distanceKm: distanceKm)
        } else {
            journal.log(set, loadKg: load, reps: reps, repsInReserve: nil)
        }
        try? context.save()
        loggedCount += 1
        holdEnd = nil
        // One-tap check-in for working sets; a clear miss gets a nudge at once.
        if set.setType == .working && entry.isStrength && !set.isTimed {
            checkInSetID = set.id
            showNudge(WorkoutNudge.evaluate(after: set, context: context, recovery: health.recovery))
        }
        // Stretches have no rest; per-side holds go straight to the other side.
        if entry.restSeconds > 0 && (entry.isStrength || !entry.isComplete) {
            restLength = TimeInterval(entry.restSeconds)
            restEnd = .now.addingTimeInterval(restLength)
        } else {
            restEnd = nil
        }
        syncInputs()
    }

    private func startFinish(_ skip: SkipReason = .notDone, note: String = "") {
        finishSkip = skip
        finishNote = note
        finishing = true
    }

    // MARK: Coach

    /// The agent coach in workout mode, when signed in with a model that can use tools.
    private func setUpCoach() {
        if link == nil {
            let l = WorkoutLink(sessionID: session.id, currentEntryID: entry?.id)
            link = l
        }
        link?.restSecondsLeft = { restEnd.map { max(0, Int($0.timeIntervalSinceNow)) } }
        link?.extendRest = { seconds in
            let end = max(restEnd ?? .now, .now)
            restEnd = end.addingTimeInterval(TimeInterval(seconds))
            restLength = max(restLength, restEnd!.timeIntervalSinceNow)
        }
        guard agent == nil, account.isSignedIn, CoachAgent.isAvailable(for: account.activeModel) else { return }
        agent = CoachAgent(context: context, model: ChatGPTResponses(account: account, mode: "workout"), health: health)
    }

    private func askCoach(_ text: String) {
        guard let agent, let link else { return }
        link.currentEntryID = entry?.id
        Task { await agent.send(text, recovery: health.recovery, mode: .workout, workout: link) }
    }

    /// After a coach turn or an apply/undo: stay on the exercise unless it's finished.
    private func coachChanged() {
        if entry?.isComplete == true, let next = nextIncompleteIndex { current = next }
        syncInputs()
    }

    private func stopCurrentExercise() {
        guard let entry else { return }
        journal.stopExercise(entry, reason: "Pain", coachRequestID: nil)
        try? context.save()
        coachChanged()
    }

    private func checkIn(_ set: WorkoutSet, rir: Int, tooHeavy: Bool) {
        journal.checkIn(set, repsInReserve: rir)
        try? context.save()
        checkInSetID = nil
        if let n = WorkoutNudge.evaluate(after: set, context: context, recovery: health.recovery, tooHeavy: tooHeavy) {
            showNudge(n)
        }
    }

    private var applyMode: CoachApplyMode { CoachApplyMode(rawValue: applyModeRaw) ?? .askFirst }

    private func showNudge(_ n: WorkoutNudge?) {
        guard let n else { return }
        nudgeRecord = nil
        nudge = n
        if applyMode == .automatically { applyNudge(n) }
    }

    private func applyNudge(_ n: WorkoutNudge) {
        let ids = Set(n.setIDs)
        let sets = entries.flatMap(\.workingSets).filter { ids.contains($0.id) }
        nudgeRecord = journal.reviseTargets(sets, loadKg: n.loadKg, reps: n.reps, actor: .coach, reason: n.reason)
        try? context.save()
        syncInputs()
    }

    private func undoNudge() {
        if let r = nudgeRecord { journal.undo(r); try? context.save() }
        nudgeRecord = nil
        nudge = nil
        syncInputs()
    }

    private func appliedText(_ n: WorkoutNudge) -> String {
        n.loadKg > 0 ? "Remaining sets now \(Load.set(n.loadKg, n.reps))" : "Remaining sets now \(n.reps) reps"
    }

    /// Why today's targets for this exercise changed, if the coach or a nudge changed them.
    private func todaysChangeReason(_ entry: ExerciseEntry) -> String? {
        guard let next = entry.nextSet, next.targetsRevised else { return nil }
        let id = next.id
        return journal.changes(for: session)
            .filter { $0.journalAction == .reviseTargets && $0.targetIDs.contains(id) }
            .last?.reason
    }

    private func syncInputs() {
        holdEnd = nil
        guard let next = entry?.nextSet else { return }
        load = next.targetLoadKg
        reps = next.targetReps
        seconds = max(5, next.targetSeconds)
        distanceKm = 0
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
        let left = session.strengthEntries.flatMap(\.workingSets).filter { $0.status == .toDo }.count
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
