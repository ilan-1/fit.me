import SwiftData
import SwiftUI

/// The active workout: one exercise at a time, set by set. Logging a set saves
/// at once and starts the rest timer. The weight, reps and Log button stay at the bottom of the
/// screen; the exercise and its sets are above them.
struct WorkoutView: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatGPTAccount.self) private var account
    @Environment(HealthService.self) private var health
    @Query private var profiles: [EquipmentProfile]

    let session: Session
    /// Called with true when the workout was finished, false when the user stepped back.
    var onClose: (Bool) -> Void

    @State private var current: Int
    @State private var load: Double = 0
    @State private var reps = 0
    @State private var seconds = 30
    @State private var distanceKm: Double = 0
    /// A running countdown for a hold or a cardio piece.
    @State private var holdEnd: Date?
    @State private var restEnd: Date?
    @State private var restLength: TimeInterval
    @State private var editing: Presented<WorkoutSet>?
    @State private var finishing = false
    @State private var finishSkip: SkipReason = .notDone
    @State private var finishNote = ""
    @State private var agent: CoachAgent?
    @State private var link: WorkoutLink?
    @State private var coachSheet = false
    /// The rest ended while the coach conversation was open: move on when it closes.
    @State private var moveOnAfterCoach = false
    /// The working set waiting for its one-tap check-in.
    @State private var checkInSetID: UUID?
    @State private var nudge: WorkoutNudge?
    /// The nudge's change once applied, for Undo.
    @State private var nudgeRecord: ChangeRecord?
    @State private var loggedCount = 0
    @AppStorage(CoachApplyMode.storageKey) private var applyModeRaw = CoachApplyMode.askFirst.rawValue
    @AppStorage(WorkoutPrefs.keepAwakeKey) private var keepAwake = true
    @AppStorage(WorkoutPrefs.hapticsKey) private var haptics = true

    /// Opens where the user left this workout, with its timers still running; else at the first
    /// exercise not done.
    init(session: Session, onClose: @escaping (Bool) -> Void) {
        self.session = session
        self.onClose = onClose
        let entries = session.orderedEntries
        let place = WorkoutPlace.load(for: session.id)
        // A finished exercise whose rest ran out meanwhile gives way to the next one.
        _current = State(initialValue: entries.firstIndex { $0.id == place?.entryID && (!$0.isComplete || place?.restEnd != nil) }
                         ?? entries.firstIndex { !$0.isComplete } ?? 0)
        _restEnd = State(initialValue: place?.restEnd)
        _restLength = State(initialValue: place?.restLength ?? 90)
        _holdEnd = State(initialValue: place?.holdEnd)
        _seconds = State(initialValue: place?.holdSeconds ?? 30)
    }

    private var journal: Journal { Journal(context: context) }
    private var entries: [ExerciseEntry] { session.orderedEntries }
    private var entry: ExerciseEntry? { entries.indices.contains(current) ? entries[current] : nil }

    var body: some View {
        VStack(spacing: 0) {
            header
            setsBar
            // One exercise per page: swipe left for the next, right for the previous.
            TabView(selection: $current) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { i, e in
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(spacing: Theme.Spacing.s) {
                                exerciseCard(e)
                                setsCard(e)
                            }
                            .padding(.horizontal, Theme.Spacing.l)
                            .padding(.vertical, 6)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .scrollDismissesKeyboard(.interactively)
                        // On a small iPhone the sets can run past the fold: keep the next one in view.
                        .onChange(of: e.nextSet?.id) { _, next in
                            guard let next else { return }
                            Task {
                                // "Reps left?" comes in with the same tap and would cancel the scroll: let it land first.
                                try? await Task.sleep(for: .milliseconds(150))
                                withAnimation { proxy.scrollTo(next) }
                            }
                        }
                    }
                    .tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .onChange(of: current) { syncInputs() }
            if let entry { logPanel(entry) }
        }
        .background(Theme.Palette.background)
        .sensoryFeedback(.success, trigger: loggedCount) { _, _ in haptics }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = keepAwake
            // With no rest here, one still running belongs to another workout.
            if let restEnd { RestAlert.shared.countDown(to: restEnd) } else { RestAlert.shared.cancel() }
            journal.start(session)
            try? context.save()
            setUpCoach()
            if holdEnd == nil { syncInputs() }
            keepPlace()
        }
        .onChange(of: restEnd) { keepPlace() }
        .task(id: restEnd) { await waitForRest() }
        .onChange(of: holdEnd) { keepPlace() }
        .task { await checkCoachModel() }
        .onChange(of: current) {
            link?.currentEntryID = entry?.id
            keepPlace()
        }
        .onChange(of: agent?.changeTick) { coachChanged() }
        .sheet(isPresented: $coachSheet, onDismiss: {
            if moveOnAfterCoach { moveOn() }
        }) {
            if let agent { WorkoutCoachSheet(agent: agent, session: session, send: askCoach) }
        }
        .sheet(item: $editing, onDismiss: syncInputs) { SetEditor(set: $0.value) }
        .sheet(isPresented: $finishing) {
            FinishSheet(session: session) { effort in
                journal.finish(session, effort: effort, skipRemainingAs: finishSkip, note: finishNote)
                close(finished: true)
            } onDiscard: {
                journal.discard(session)
                close(finished: false)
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

    /// Sets done out of all sets in the session, as one bar.
    private var setsBar: some View {
        let all = entries.flatMap(\.workingSets)
        let done = all.filter { $0.status != .toDo }.count
        return HStack(spacing: Theme.Spacing.m) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.Palette.sunken)
                    Capsule().fill(Theme.Palette.signal)
                        .frame(width: all.isEmpty ? 0 : geo.size.width * CGFloat(done) / CGFloat(all.count))
                }
            }
            .frame(height: 6)
            Text("\(done)/\(all.count) sets").font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute)
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.s)
        .background(Theme.Palette.card)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(done) of \(all.count) sets done")
    }

    // MARK: Exercise

    /// The exercise on top: where you are, target, last time and the coach for this exercise.
    private func exerciseCard(_ entry: ExerciseEntry) -> some View {
        let exercise = entry.performedExercise
        let shown = entry.workingSets.first { $0.status == .toDo } ?? entry.workingSets.last
        let blockEntries = entries.filter { $0.block == entry.block }
        let place = (blockEntries.firstIndex { $0.id == entry.id } ?? 0) + 1
        let index = entries.firstIndex { $0.id == entry.id } ?? 0
        let checkIn = entry.workingSets.first { $0.id == checkInSetID }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: Self.icon(entry.block)).foregroundStyle(Theme.Palette.signalText)
                Text("\(entry.block.label) · \(place) of \(blockEntries.count)\(entry.isSwapped ? " · swapped" : "")")
                Spacer()
                exerciseMenu(index)
            }
            .font(Theme.Typography.caption)
            .foregroundStyle(Theme.Palette.mute)
            Text(entry.exerciseName).font(Theme.Typography.heading).lineLimit(2).minimumScaleFactor(0.8)
            if checkIn != nil {
                // The question after a set takes the place of the cue and the coach line.
            } else if !entry.note.isEmpty {
                Label(entry.note, systemImage: "quote.bubble").font(Theme.Typography.caption).lineLimit(2)
            } else if let cue = exercise?.cue, !cue.isEmpty {
                Text(cue).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute).lineLimit(2)
            }
            HStack(alignment: .top, spacing: Theme.Spacing.s) {
                infoBox("Target", shown.map { entry.workingSets.count > 1 ? "\(entry.workingSets.count) × \($0.targetText)" : $0.targetText } ?? "–")
                infoBox("Last time", exercise.flatMap { journal.lastTime(exerciseKey: $0.key, before: session.date) } ?? "First time")
            }
            if let checkIn {
                SetCheckInRow(set: checkIn, onPick: { self.checkIn(checkIn, rir: $0, tooHeavy: $1) }, onDismiss: { checkInSetID = nil })
            } else if let line = WorkoutCoachLine.text(for: entry, journal: journal, changeReason: todaysChangeReason(entry)) {
                WorkoutCoachLineView(text: line, onTap: agent == nil ? nil : { coachSheet = true })
            }
            if let nudge, nudge.entryID == entry.id {
                NudgeCard(nudge: nudge, appliedText: nudgeRecord.map { _ in appliedText(nudge) }, canAsk: agent != nil,
                          onApply: { applyNudge(nudge) }, onKeep: { self.nudge = nil },
                          onUndo: undoNudge, onAsk: { askCoach("Why \(nudge.text.lowercased())") })
            }
            if entry.isSwapped, let planned = entry.plannedExercise {
                let actions = ProposalActions(context: context)
                AppliedChangeLine(text: AppliedChangeLine.swapText(from: planned.name, to: entry.exerciseName),
                                  icon: "arrow.left.arrow.right",
                                  onUndo: actions.undoableSwap(on: entry).map { r in { actions.undoSwap(r); coachChanged() } })
            }
            WorkoutCoachStrip(agent: agent, session: session, current: entry, send: askCoach,
                              onOpen: { coachSheet = true },
                              onFinish: { startFinish(.notDone, note: $0) },
                              onStopExercise: stopCurrentExercise)
        }
        .card(padding: Theme.Spacing.m)
    }

    /// "3 / 9" that opens a list of every exercise, to jump without swiping.
    private func exerciseMenu(_ index: Int) -> some View {
        Menu {
            ForEach(Array(entries.enumerated()), id: \.element.id) { i, e in
                Button { withAnimation { current = i } } label: {
                    Label("\(i + 1). \(e.exerciseName)", systemImage: e.isComplete ? "checkmark" : Self.icon(e.block))
                }
            }
        } label: {
            HStack(spacing: 2) {
                Text("\(index + 1) / \(entries.count)").font(Theme.Typography.dataSmall)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .foregroundStyle(Theme.Palette.ink)
            .frame(minHeight: 24)
        }
        .accessibilityLabel("Exercise \(index + 1) of \(entries.count). Jump to another")
    }

    /// Every set, two in a row; tap one already logged to correct it.
    private func setsCard(_ entry: ExerciseEntry) -> some View {
        let next = entry.nextSet
        let sets = entry.orderedSets
        // Not lazy: scrolling to a row that is not built yet moves the pager sideways instead of the list.
        return Grid(horizontalSpacing: 6, verticalSpacing: 6) {
            ForEach(Array(stride(from: 0, to: sets.count, by: 2)), id: \.self) { row in
                GridRow {
                    ForEach(sets[row..<min(row + 2, sets.count)], id: \.id) { set in
                        SetCell(set: set, isNext: set.id == next?.id)
                            .onTapGesture { if set.status != .toDo { editing = Presented(set) } }
                            .accessibilityAddTraits(set.status != .toDo ? .isButton : [])
                    }
                    if row + 1 == sets.count {
                        Color.clear.gridCellUnsizedAxes(.vertical)
                    }
                }
            }
        }
        .card(padding: Theme.Spacing.s)
    }

    /// Rest, the inputs and Log set, always on screen under the exercise.
    private func logPanel(_ entry: ExerciseEntry) -> some View {
        let exercise = entry.performedExercise
        let next = entry.nextSet
        return VStack(spacing: Theme.Spacing.s) {
            if let restEnd { restBar(restEnd) }

            if let next {
                if next.isTimed {
                    TimeInputs(seconds: $seconds, distanceKm: $distanceKm, showsDistance: exercise?.kind == .cardio)
                    if let holdEnd {
                        holdBar(holdEnd)
                    } else {
                        Button {
                            holdEnd = .now.addingTimeInterval(TimeInterval(seconds))
                            rest(until: nil)
                        } label: {
                            Label("Start \(Load.duration(seconds)) timer", systemImage: "timer")
                        }
                        .buttonStyle(GhostButtonStyle())
                    }
                } else {
                    LoadRepsInputs(load: $load, reps: $reps,
                                   step: profiles.first?.step(for: exercise?.equipment ?? []) ?? 2.5,
                                   exercise: exercise)
                }
                HStack(spacing: Theme.Spacing.s) {
                    Button(logLabel(next, in: entry)) { log(next, in: entry) }
                        .buttonStyle(PrimaryButtonStyle.signal)
                    setMenu(next, in: entry)
                }
            } else if let nextIndex = nextIncompleteIndex {
                Button("Next exercise: \(entries[nextIndex].exerciseName)") {
                    withAnimation { current = nextIndex }
                }
                .buttonStyle(PrimaryButtonStyle())
            } else {
                Button("Finish workout") { startFinish() }
                    .buttonStyle(PrimaryButtonStyle.signal)
            }
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.s)
        .background(Theme.Palette.card)
        .overlay(alignment: .top) { Divider() }
    }

    /// Skip this set, or add one more.
    private func setMenu(_ next: WorkoutSet, in entry: ExerciseEntry) -> some View {
        Menu {
            Menu("Skip set \(next.label)") {
                ForEach(SkipReason.allCases, id: \.self) { reason in
                    Button(reason.label) {
                        journal.skip(next, reason: reason)
                        try? context.save()
                        syncInputs()
                    }
                }
            }
            Button("Add a set", systemImage: "plus") {
                journal.addSet(to: entry)
                try? context.save()
            }
        } label: {
            Image(systemName: "ellipsis")
                .frame(width: Theme.minTap + 6, height: Theme.minTap + 6)
                .foregroundStyle(Theme.Palette.ink)
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.Palette.line))
        }
        .accessibilityLabel("Skip or add a set")
    }

    private func infoBox(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).eyebrow()
            Text(value).font(Theme.Typography.dataStrong)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.s)
        .background(Theme.Palette.background, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
    }

    private func restBar(_ end: Date) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let left = max(0, end.timeIntervalSince(ctx.date))
            let over = left <= 0
            HStack(spacing: Theme.Spacing.m) {
                if RestAlert.shared.isBlocked {
                    Button { openNotificationSettings() } label: { Image(systemName: "bell.slash") }
                        .frame(minHeight: Theme.minTap)
                        .accessibilityLabel("Notifications are off, so a locked phone stays silent. Open Settings")
                }
                Text(over ? "Rest is over" : Self.clock(left))
                    .font(Theme.Typography.dataStrong)
                    .lineLimit(1)
                    .fixedSize()
                ProgressView(value: restLength > 0 ? left / restLength : 0)
                    .tint(Theme.Palette.accent)
                    .opacity(over ? 0 : 1)
                Button("+15 s") { rest(until: max(end, .now).addingTimeInterval(15), length: restLength + 15) }
                    .frame(minHeight: Theme.minTap)
                Button(over ? "OK" : "Skip") {
                    rest(until: nil)
                    moveOn()
                }
                    .frame(minHeight: Theme.minTap)
            }
            .font(Theme.Typography.caption)
            .foregroundStyle(over ? Theme.Palette.onSignal : Theme.Palette.ink)
            .padding(.horizontal, Theme.Spacing.m)
            .background(over ? Theme.Palette.signal : Theme.Palette.accentSoft, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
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
            let length = TimeInterval(entry.restSeconds)
            rest(until: .now.addingTimeInterval(length), length: length)
        } else {
            rest(until: nil)
        }
        syncInputs()
    }

    // MARK: Rest and place

    /// Starts, moves or (with nil) ends the rest, and its alert with it.
    private func rest(until end: Date?, length: TimeInterval? = nil) {
        restEnd = end
        if let length { restLength = length }
        guard let end else {
            RestAlert.shared.cancel()
            return
        }
        RestAlert.shared.schedule(at: end, next: upNext)
    }

    /// When the rest ends: on to the next set, or the next exercise if this one is done. The
    /// "Rest is over" bar stays long enough to be seen, then goes by itself.
    private func waitForRest() async {
        guard let end = restEnd else { return }
        moveOnAfterCoach = false
        while end.timeIntervalSinceNow > 0 {
            try? await Task.sleep(for: .seconds(max(0.01, end.timeIntervalSinceNow)), tolerance: .milliseconds(100))
            if Task.isCancelled { return }
        }
        if coachSheet {
            moveOnAfterCoach = true
        } else if agent?.isWaiting != true, agent?.painTurn == nil {
            // A coach reply on its way, or a pain report, belongs to this exercise: stay on it.
            moveOn()
        }
        try? await Task.sleep(for: .seconds(10))
        if !Task.isCancelled { rest(until: nil) }
    }

    /// To the next exercise not done, if the one on screen is. The next set is already up otherwise.
    private func moveOn() {
        moveOnAfterCoach = false
        guard entry?.isComplete == true, let next = nextIncompleteIndex else { return }
        withAnimation { current = next }
    }

    /// "Next: Back squat · set 2 · 55 kg × 8", for the notification.
    private var upNext: String? {
        guard let e = entry?.isComplete == false ? entry : nextIncompleteIndex.map({ entries[$0] }), let set = e.nextSet else { return nil }
        return "Next: \(e.exerciseName) · set \(set.label) · \(set.targetText)"
    }

    private func keepPlace() {
        guard session.status == .inProgress else { return }
        WorkoutPlace(sessionID: session.id, entryID: entry?.id, restEnd: restEnd, restLength: restLength,
                     holdEnd: holdEnd, holdSeconds: holdEnd == nil ? nil : seconds).save()
    }

    private func close(finished: Bool) {
        WorkoutPlace.clear(for: session.id)
        try? context.save()
        finishing = false
        onClose(finished)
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
            let end = max(restEnd ?? .now, .now).addingTimeInterval(TimeInterval(seconds))
            rest(until: end, length: max(restLength, end.timeIntervalSinceNow))
        }
        guard agent == nil, account.isSignedIn, CoachAgent.isAvailable(for: account.activeModel) else { return }
        agent = CoachAgent(context: context, model: ChatGPTResponses(account: account, mode: "workout"), health: health)
    }

    /// The model check normally runs when the Coach tab opens; a workout started first runs it
    /// here, so the in-workout coach turns on without a visit to the Coach tab.
    private func checkCoachModel() async {
        let slug = account.activeModel
        let on = UserDefaults.standard.object(forKey: CoachAgent.enabledKey) as? Bool ?? true
        guard agent == nil, account.isSignedIn, on, ToolSupportProbe.cached(for: slug) == .unknown else { return }
        await ToolSupportProbe.probe(model: ChatGPTResponses(account: account, mode: "probe", model: slug), slug: slug)
        setUpCoach()
    }

    private func askCoach(_ text: String) {
        guard let agent, let link else { return }
        link.currentEntryID = entry?.id
        Task { await agent.send(text, recovery: health.recovery, mode: .workout, workout: link) }
    }

    /// After a coach turn or an apply/undo: stay on the exercise, as the coach's reply is under it.
    /// When it's finished the end of the rest, or the panel's button, goes to the next one.
    private func coachChanged() {
        syncInputs()
    }

    private func stopCurrentExercise() {
        guard let entry else { return }
        journal.stopExercise(entry, reason: "Pain", coachRequestID: nil)
        try? context.save()
        if let next = nextIncompleteIndex { current = next }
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
        load = next.startingLoadKg
        reps = next.targetReps
        seconds = max(5, next.targetSeconds)
        distanceKm = 0
    }

    static func clock(_ interval: TimeInterval) -> String {
        let s = max(0, Int(interval))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Ask for effort and save. Sets not done are saved as skipped. With nothing done there is nothing
/// to save, so the workout goes back in the plan instead.
struct FinishSheet: View {
    let session: Session
    let onSave: (Int?) -> Void
    let onDiscard: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var effort: Int?

    var body: some View {
        Group {
            if session.hasTraining { finish } else { nothingDone }
        }
        .padding(Theme.Spacing.xl)
        .presentationDetents([.medium])
    }

    private var nothingDone: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            Text("Nothing to save yet").font(Theme.Typography.title)
            Text("You haven't logged a working set, so this workout won't count towards your week. Put it back in your plan to do it another time.")
                .foregroundStyle(Theme.Palette.mute)
                .fixedSize(horizontal: false, vertical: true)
            Button("Put back in plan", action: onDiscard)
                .buttonStyle(PrimaryButtonStyle())
            Button("Keep training") { dismiss() }
                .buttonStyle(GhostButtonStyle())
        }
    }

    private var finish: some View {
        let left = session.strengthEntries.flatMap(\.workingSets).filter { $0.status == .toDo }.count
        return VStack(alignment: .leading, spacing: Theme.Spacing.l) {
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
    }
}
