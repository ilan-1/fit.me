import SwiftData
import SwiftUI

// MARK: - Goal tile

/// Bottom left of Home: the goals (up to five), one page each, swiped sideways, with an "Add a goal"
/// page while there's room. Tap a goal for its sheet.
struct GoalTile: View {
    @Environment(\.modelContext) private var context
    let goals: [Goal]
    let streak: Int
    let onOpen: (Goal?) -> Void
    @State private var page = 0

    var body: some View {
        let pages = goals.count + (goals.count < Journal.maxGoals ? 1 : 0)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(goals.count > 1 ? "Goals" : "Goal").overline()
                Spacer()
                if pages > 1 {
                    HStack(spacing: 4) {
                        ForEach(0..<pages, id: \.self) { i in
                            Circle()
                                .fill(i == page ? Theme.Palette.ink : Theme.Palette.line)
                                .frame(width: 7, height: 7)
                        }
                    }
                    .accessibilityHidden(true)
                }
            }
            TabView(selection: $page) {
                ForEach(Array(goals.enumerated()), id: \.element.id) { i, goal in
                    Button { onOpen(goal) } label: { goalPage(goal, main: i == 0 && goals.count > 1) }
                        .buttonStyle(.plain)
                        .tag(i)
                }
                if goals.count < Journal.maxGoals {
                    Button { onOpen(nil) } label: { addPage }
                        .buttonStyle(.plain)
                        .tag(goals.count)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
        }
        .foregroundStyle(Theme.Palette.ink)
        .padding(Theme.Spacing.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.Palette.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.Palette.line))
        .onChange(of: goals.count) { page = min(page, max(0, goals.count)) }
    }

    private func goalPage(_ goal: Goal, main: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if main {
                Text("Main").font(Theme.Typography.caption).foregroundStyle(Theme.Palette.signalText)
            }
            Text(GoalProgress.title(goal))
                .font(Theme.Typography.heading)
                .lineLimit(main ? 2 : 3)
                .minimumScaleFactor(0.8)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            let p = GoalProgress.of(goal, streak: streak, context: context)
            Text(p.caption).font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute).lineLimit(1)
                .minimumScaleFactor(0.8)
            ProgressBar(fraction: p.fraction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens this goal")
    }

    private var addPage: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(goals.isEmpty ? "No goal yet" : "Add a goal").font(Theme.Typography.heading)
            Text(goals.isEmpty ? "Set one with your coach, or yourself." : "Up to \(Journal.maxGoals). Swipe to see each one.")
                .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Label(goals.isEmpty ? "Set a goal" : "Add a goal", systemImage: "plus")
                .font(Theme.Typography.caption.weight(.semibold))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
    }
}

struct ProgressBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.Palette.sunken)
                Capsule().fill(Theme.Palette.signal).frame(width: max(6, geo.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: 6)
    }
}

/// How far along a goal is, in a fraction and a short caption.
@MainActor
enum GoalProgress {
    static func title(_ goal: Goal) -> String {
        goal.userWords.isEmpty ? goal.statement : goal.userWords
    }

    static func of(_ goal: Goal, streak: Int, context: ModelContext) -> (fraction: Double, caption: String) {
        switch goal.kind {
        case .lift:
            if let key = goal.exerciseKey, let load = goal.targetLoadKg, let reps = goal.targetReps, reps > 0 {
                let samples = Journal(context: context).samples(before: AppClock.now.addingTimeInterval(1))
                let best = Metrics.goalProgress(samples, exerciseKey: key, targetLoadKg: load, targetReps: reps)
                let at = load > 0 ? " at \(Load.kg(load))" : " reps"
                return (Double(best) / Double(reps), "\(best)/\(reps)\(at)")
            }
        case .consistency:
            if let weeks = goal.targetWeeks, weeks > 0 {
                return (Double(min(streak, weeks)) / Double(weeks), "\(min(streak, weeks))/\(weeks) weeks")
            }
        case .body:
            let fat = goal.bodyMetric == "body_fat"
            let journal = Journal(context: context)
            if let change = goal.targetChange, change != 0, let now = journal.latestBody(fat: fat) {
                let start = startValue(goal, fat: fat, context: context) ?? now
                let target = start + change
                let done = (now - start) / change
                let unit = fat ? " %" : " kg"
                return (done, "\(Load.number(now)) → \(Load.number(target))\(unit)")
            }
        }
        // Time through the goal when there is nothing to count yet.
        let cal = JournalCalendar.calendar
        let total = max(1, cal.dateComponents([.weekOfYear], from: goal.startDate, to: goal.reviewDate).weekOfYear ?? 12)
        let done = min(total, max(0, cal.dateComponents([.weekOfYear], from: goal.startDate, to: AppClock.now).weekOfYear ?? 0) + 1)
        return (Double(done) / Double(total), "week \(done) of \(total)")
    }

    /// The first reading on or before the goal's start, else the first one after it.
    private static func startValue(_ goal: Goal, fat: Bool, context: ModelContext) -> Double? {
        let rows = (try? context.fetch(FetchDescriptor<BodyMeasurement>(sortBy: [SortDescriptor(\.date)]))) ?? []
        let values = rows.compactMap { r -> (Date, Double)? in
            guard let v = fat ? r.bodyFatPercent : r.weightKg else { return nil }
            return (r.date, v)
        }
        let start = JournalCalendar.calendar.date(byAdding: .day, value: 1, to: goal.startDate) ?? goal.startDate
        return values.last { $0.0 < start }?.1 ?? values.first?.1
    }
}

// MARK: - Coach tile

/// Bottom right of Home: the coach. Signed out it asks to sign in; signed in it offers to set the
/// goal or talk, and shows its note on the day once there is a goal.
struct CoachTile: View {
    @Environment(\.modelContext) private var context
    @Environment(HealthService.self) private var health
    @Environment(ChatGPTAccount.self) private var account
    @Environment(AppChrome.self) private var chrome
    let hasGoal: Bool
    let session: Session?
    let next: Session?
    let hasPlan: Bool
    let missed: [Session]

    @State private var written: String?
    @AppStorage(AppFlags.missedNotNow) private var notNow = ""

    /// Asked until the week is planned again or the user says not now, and never during a workout.
    private var asksToReplan: Bool {
        guard let last = missed.last else { return false }
        return session?.status != .inProgress && notNow != last.id.uuidString
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: Theme.Spacing.s) {
                CoachAvatar(size: 24)
                Text("Coach").overline()
                Spacer()
            }
            if !account.isSignedIn {
                Text("Sign in with ChatGPT to set goals and plan with your coach.")
                    .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button {
                    Task { await account.signIn() }
                } label: {
                    Text(account.state == .signingIn ? "Signing in…" : "Sign in")
                }
                .buttonStyle(TileButtonStyle(filled: true))
                .disabled(account.state == .signingIn)
            } else if asksToReplan {
                Text("You missed \(missed.count == 1 ? missed[0].title : "\(missed.count) workouts"). Re-plan the rest of the week?")
                    .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.ink)
                    .lineLimit(4)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    Button("Re-plan") { open(CoachRequest.replan(missed)) }
                        .buttonStyle(TileButtonStyle(filled: true))
                    Button("Not now") { notNow = missed.last?.id.uuidString ?? "" }
                        .buttonStyle(TileButtonStyle(filled: false))
                }
            } else if !hasGoal {
                Text("Tell me what you want from training and I'll set your goal.")
                    .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    Button("Set goals") { open(CoachRequest.setGoals) }
                        .buttonStyle(TileButtonStyle(filled: true))
                    Button("Talk") { open(nil) }
                        .buttonStyle(TileButtonStyle(filled: false))
                }
            } else {
                Text(written ?? note.localNote)
                    .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.ink)
                    .lineLimit(4)
                    .minimumScaleFactor(0.85)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Button("Talk to coach") { open(nil) }
                    .buttonStyle(TileButtonStyle(filled: false))
            }
        }
        .padding(Theme.Spacing.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.Palette.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.Palette.line))
        .task(id: hasGoal && account.isSignedIn ? note.cacheKey : "") {
            guard hasGoal, account.isSignedIn else { return }
            await write(note)
        }
    }

    private var note: HomeNoteFacts {
        var f = HomeNoteFacts.make(session: session, next: next, recovery: health.recovery, context: context)
        if session == nil, !hasPlan { f.localNote = "Ask me anything about your training, recovery or your goal." }
        return f
    }

    private func open(_ text: String?) {
        chrome.tab = .coach
        if let text { chrome.coachRequest = CoachRequest(text: text, mode: .chat) }
    }

    private func write(_ facts: HomeNoteFacts) async {
        written = HomeNoteCache.note(for: facts.cacheKey)
        guard written == nil, facts.asksModel else { return }
        let model = ChatGPTResponses(account: account)
        guard let raw = try? await model.complete(instructions: HomeNoteFacts.instructions, input: facts.json,
                                                  schema: HomeNoteFacts.schema),
              let note = HomeNoteFacts.parse(raw) else { return }
        HomeNoteCache.store(note, for: facts.cacheKey)
        written = note
    }
}

/// A compact button that fits two across a Home tile.
struct TileButtonStyle: ButtonStyle {
    let filled: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.Typography.caption.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: 36)
            .foregroundStyle(filled ? Theme.Palette.onSignal : Theme.Palette.ink)
            .background(filled ? Theme.Palette.signal : Theme.Palette.background,
                        in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                .strokeBorder(filled ? .clear : Theme.Palette.line))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

// MARK: - Goal sheet

/// One goal: what it is, why, how far along, and what to do with it (change with the coach or by
/// hand, make it the main goal, remove it). With no goal: add one, with the coach or by hand.
struct GoalSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(ChatGPTAccount.self) private var account
    @Environment(AppChrome.self) private var chrome
    let goal: Goal?
    let streak: Int
    @State private var editing = false
    @State private var confirmRemove = false

    private var journal: Journal { Journal(context: context) }
    private var isMain: Bool { goal.map { journal.activeGoal()?.id == $0.id } ?? false }
    private var count: Int { journal.activeGoals().count }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                    if let goal {
                        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                            if isMain && count > 1 { Pill(text: "Main goal") }
                            Text(GoalProgress.title(goal)).font(Theme.Typography.title)
                            if !goal.reason.isEmpty, goal.reason != Journal.onboardingGoalReason {
                                Text(goal.reason).font(Theme.Typography.body).foregroundStyle(Theme.Palette.mute)
                            }
                            let p = GoalProgress.of(goal, streak: streak, context: context)
                            Text(p.caption).font(Theme.Typography.data).padding(.top, Theme.Spacing.s)
                            ProgressBar(fraction: p.fraction)
                            Text("Review on \(goal.reviewDate.formatted(.dateTime.day().month(.wide)))")
                                .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                        }
                        .card()
                    } else {
                        Text("A goal gives your weeks a direction: a lift, a body weight or body fat, or simply training regularly. You can have up to \(Journal.maxGoals); the first is your main goal.")
                            .font(Theme.Typography.body).foregroundStyle(Theme.Palette.mute)
                    }

                    VStack(spacing: Theme.Spacing.m) {
                        Button {
                            dismiss()
                            chrome.tab = .coach
                            let text = goal.map { "I want to change my goal: \($0.statement)." }
                                ?? (count == 0 ? CoachRequest.setGoals : "Help me add another goal.")
                            chrome.coachRequest = CoachRequest(text: text, mode: .chat)
                        } label: {
                            Label(goal == nil ? (count == 0 ? "Set it with the coach" : "Add one with the coach") : "Change it with the coach",
                                  systemImage: "sparkles")
                        }
                        .buttonStyle(PrimaryButtonStyle.signal)
                        .disabled(!account.isSignedIn)
                        Button(goal == nil ? "Set it myself" : "Change it myself") { editing = true }
                            .buttonStyle(GhostButtonStyle())
                        if let goal {
                            if !isMain {
                                Button("Make it my main goal") {
                                    journal.makeMainGoal(goal)
                                    try? context.save()
                                    dismiss()
                                }
                                .buttonStyle(GhostButtonStyle())
                            }
                            Button("Remove goal", role: .destructive) { confirmRemove = true }
                                .font(Theme.Typography.bodyStrong)
                                .foregroundStyle(Theme.Palette.danger)
                                .frame(minHeight: Theme.minTap)
                        }
                        if !account.isSignedIn {
                            Text("Sign in with ChatGPT on the Coach tab to set goals with the coach.")
                                .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                        }
                    }
                }
                .padding(Theme.Spacing.l)
            }
            .background(Theme.Palette.background)
            .navigationTitle(goal == nil ? "New goal" : "Goal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .navigationDestination(isPresented: $editing) {
                GoalEditorView(replacing: goal) { dismiss() }
            }
            .confirmationDialog("Remove this goal?", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Remove goal", role: .destructive) {
                    if let goal { journal.removeGoal(goal) }
                    try? context.save()
                    dismiss()
                }
            } message: {
                Text("It stays in your history.")
            }
        }
    }
}

// MARK: - Goal editor

/// Set a goal by hand: a lift (load × reps), a body weight, a body fat %, or weeks in a row of
/// training, and how many weeks to give it.
struct GoalEditorView: View {
    enum Kind: String, CaseIterable, Identifiable {
        case lift = "Lift", weight = "Weight", fat = "Body fat", consistency = "Regular"
        var id: String { rawValue }
    }

    @Environment(\.modelContext) private var context
    /// The goal this one takes over, or nil to add a goal.
    var replacing: Goal?
    let onSaved: () -> Void

    @State private var kind: Kind = .lift
    @State private var exercise: Exercise?
    @State private var picking = false
    @State private var loadKg = 40.0
    @State private var reps = 5
    @State private var nowValue = 75.0
    @State private var targetValue = 72.0
    @State private var weeksInARow = 8
    @State private var weeks = 12
    @State private var name = ""
    @State private var error: String?
    @State private var loaded = false

    private var journal: Journal { Journal(context: context) }

    var body: some View {
        Form {
            Section {
                Picker("Kind", selection: $kind) {
                    ForEach(Kind.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            switch kind {
            case .lift:
                Section("Target") {
                    Button {
                        picking = true
                    } label: {
                        HStack {
                            Text("Exercise").foregroundStyle(Theme.Palette.ink)
                            Spacer()
                            Text(exercise?.name ?? "Choose").foregroundStyle(Theme.Palette.mute)
                        }
                    }
                    Stepper(value: $loadKg, in: 0...400, step: 2.5) {
                        HStack {
                            Text(exercise?.isBodyweight == true ? "Added load" : "Load")
                            Spacer()
                            Text(Load.kg(loadKg)).font(Theme.Typography.data)
                        }
                    }
                    Stepper(value: $reps, in: 1...50) {
                        HStack { Text("Reps"); Spacer(); Text("\(reps)").font(Theme.Typography.data) }
                    }
                }
            case .weight, .fat:
                let unit = kind == .fat ? "%" : "kg"
                let step = kind == .fat ? 0.5 : 0.5
                Section(footer: Text("Now is saved to your body log.")) {
                    Stepper(value: $nowValue, in: kind == .fat ? 3...60 : 30...250, step: step) {
                        HStack { Text("Now"); Spacer(); Text("\(Load.number(nowValue)) \(unit)").font(Theme.Typography.data) }
                    }
                    Stepper(value: $targetValue, in: kind == .fat ? 3...60 : 30...250, step: step) {
                        HStack { Text("Target"); Spacer(); Text("\(Load.number(targetValue)) \(unit)").font(Theme.Typography.data) }
                    }
                }
            case .consistency:
                Section(footer: Text("Weeks in a row where you train your planned days.")) {
                    Stepper(value: $weeksInARow, in: 2...52) {
                        HStack { Text("Weeks in a row"); Spacer(); Text("\(weeksInARow)").font(Theme.Typography.data) }
                    }
                }
            }

            Section("Time") {
                Stepper(value: $weeks, in: 2...52) {
                    HStack { Text("Review in"); Spacer(); Text("\(weeks) weeks").font(Theme.Typography.data) }
                }
            }

            Section("Name (optional)") {
                TextField("For example: first strict muscle-up", text: $name)
            }

            if let error {
                Text(error).foregroundStyle(Theme.Palette.danger).font(Theme.Typography.caption)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.Palette.background)
        .navigationTitle(replacing == nil ? "Set a goal" : "Change goal")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(kind == .lift && exercise == nil) }
        }
        .sheet(isPresented: $picking) {
            NavigationStack {
                ExerciseLibraryView(mode: .pick { picked in
                    if let first = picked.first { exercise = first }
                    picking = false
                })
            }
        }
        .onChange(of: kind) { fillBody() }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            fillBody()
        }
    }

    private func fillBody() {
        guard kind == .weight || kind == .fat else { return }
        let fat = kind == .fat
        let now = journal.latestBody(fat: fat) ?? (fat ? 20 : 75)
        nowValue = now
        targetValue = fat ? max(3, now - 3) : now - 3
    }

    private func save() {
        let target: Journal.GoalTarget
        var current: Double?
        switch kind {
        case .lift:
            guard let exercise else { return }
            target = .lift(exerciseKey: exercise.key, loadKg: loadKg, reps: reps)
        case .weight:
            target = .bodyWeight(targetKg: targetValue)
            current = nowValue
        case .fat:
            target = .bodyFat(targetPercent: targetValue)
            current = nowValue
        case .consistency:
            target = .consistency(weeksInARow: weeksInARow)
        }
        do {
            try journal.setGoal(target, weeks: weeks, statement: name, currentBody: current, replacing: replacing)
            try? context.save()
            onSaved()
        } catch let e as Journal.GoalInputError {
            error = e.message
        } catch {
            self.error = "Couldn't save the goal."
        }
    }
}
