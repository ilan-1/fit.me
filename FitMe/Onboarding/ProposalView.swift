import SwiftData
import SwiftUI

/// The end of onboarding: About you (editable), the goal card, the week and the first
/// session. Nothing is written until the user taps Looks good; any change can be asked in words.
struct ProposalView: View {
    let flow: OnboardingFlow

    @Query private var exercises: [Exercise]
    @State private var aboutYou = ""
    @State private var change = ""
    @FocusState private var focus: Field?

    private enum Field { case about, change }

    var body: some View {
        if let p = flow.proposal {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    VStack(alignment: .leading, spacing: 2) {
                        OnboardingStepLabel(step: .week)
                        Text("Here's what I heard").font(Theme.Typography.largeTitle)
                    }
                    if !p.message.isEmpty { Text(p.message).foregroundStyle(Theme.Palette.mute) }
                    aboutCard
                    GoalProposalCard(goal: p.goal)
                    weekCard(p)
                    if let first = p.sessions.first { sessionCard(first, first: true) }
                    ForEach(p.sessions.dropFirst(), id: \.date) { sessionCard($0, first: false) }
                    if !p.week2Outline.isEmpty {
                        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                            Text("Week 2").font(Theme.Typography.bodyStrong)
                            Text(p.week2Outline).foregroundStyle(Theme.Palette.mute)
                        }
                        .card()
                    }
                    changeCard
                    if let error = flow.error {
                        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                            Text(error).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.danger)
                            Button("Try again") { Task { await flow.retry() } }.buttonStyle(GhostButtonStyle())
                        }
                    }
                    Button("Looks good") { flow.accept(aboutYou: aboutYou) }
                        .buttonStyle(PrimaryButtonStyle.signal)
                        .disabled(flow.isBuilding)
                        .padding(.top, Theme.Spacing.s)
                }
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.vertical, Theme.Spacing.xl)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.Palette.background)
            .overlay { if flow.isBuilding { building } }
            .onAppear { aboutYou = p.aboutYou }
            .onChange(of: p.aboutYou) { aboutYou = p.aboutYou }
        }
    }

    private var names: [String: String] {
        Dictionary(exercises.map { ($0.key, $0.name) }) { a, _ in a }
    }

    // MARK: Cards

    private var aboutCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("About you").font(Theme.Typography.bodyStrong)
            TextField("About you", text: $aboutYou, axis: .vertical)
                .lineLimit(3...12)
                .focused($focus, equals: .about)
                .font(Theme.Typography.body)
            Text("Edit anything I got wrong. The coach reads this before every reply, without your name.").eyebrow()
        }
        .card()
    }

    private func weekCard(_ p: PlanProposal) -> some View {
        let days = flow.planDays()
        return VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text(p.weekSummary).font(Theme.Typography.bodyStrong)
            if !p.weekFocus.isEmpty { Text(p.weekFocus).eyebrow() }
            VStack(spacing: 0) {
                ForEach(days, id: \.date) { day in
                    let session = p.sessions.first { $0.date == day.date }
                    let sports = p.schedule.sports.filter { $0.main && $0.days.contains(day.isoWeekday) }.map(\.name)
                    HStack(spacing: Theme.Spacing.m) {
                        Text(String(day.weekday.prefix(3))).eyebrow().frame(width: 36, alignment: .leading)
                        Circle()
                            .fill(session != nil ? Theme.Palette.accent : sports.isEmpty ? .clear : Theme.Palette.hot)
                            .overlay(Circle().strokeBorder(session != nil ? Theme.Palette.accent
                                                           : sports.isEmpty ? Theme.Palette.line : Theme.Palette.hot, lineWidth: 2))
                            .frame(width: 12, height: 12)
                        if let session {
                            Text(session.title).font(Theme.Typography.bodyStrong)
                            Spacer()
                            Text(Self.weekLine(session)).eyebrow()
                        } else if !sports.isEmpty {
                            Text(sports.joined(separator: ", ")).font(Theme.Typography.body)
                            Spacer()
                        } else {
                            Text("Rest").foregroundStyle(Theme.Palette.mute)
                            Spacer()
                        }
                    }
                    .padding(.vertical, Theme.Spacing.s)
                }
            }
        }
        .card()
    }

    private func sessionCard(_ s: PlanProposal.SessionPart, first: Bool) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack {
                Text(first ? "First session" : dayLabel(s.date)).eyebrow()
                Spacer()
                if first { Text(dayLabel(s.date)).eyebrow() }
            }
            Text(s.title).font(Theme.Typography.heading)
            if !s.summary.isEmpty { Text(s.summary).foregroundStyle(Theme.Palette.mute) }
            activityGroup(.preWorkout, s.preWorkout)
            if !s.exercises.isEmpty {
                Text(SessionBlock.main.label).overline().padding(.top, Theme.Spacing.s)
            }
            ForEach(Array(s.exercises.enumerated()), id: \.offset) { _, e in
                VStack(alignment: .leading, spacing: 2) {
                    Text(names[e.key] ?? e.key).font(Theme.Typography.bodyStrong)
                    Text(setLine(e)).font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute)
                }
                .padding(.top, Theme.Spacing.xs)
            }
            activityGroup(.cardio, s.cardio)
            activityGroup(.postWorkout, s.postWorkout)
        }
        .card()
    }

    @ViewBuilder
    private func activityGroup(_ block: SessionBlock, _ items: [PlanProposal.ActivityPart]) -> some View {
        if !items.isEmpty {
            Text(block.label).overline().padding(.top, Theme.Spacing.s)
            ForEach(Array(items.enumerated()), id: \.offset) { _, a in
                HStack(alignment: .firstTextBaseline) {
                    Text(names[a.key] ?? a.key).font(Theme.Typography.body)
                    Spacer()
                    Text(Self.activityLine(a)).font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute)
                }
            }
        }
    }

    /// "5 exercises · 10 min cardio · 45 min"
    static func weekLine(_ s: PlanProposal.SessionPart) -> String {
        var parts: [String] = []
        if !s.exercises.isEmpty { parts.append("\(s.exercises.count) exercises") }
        let cardio = PlanValidator.cardioMinutes(s)
        if cardio > 0 { parts.append("\(cardio) min cardio") }
        parts.append("\(s.durationMin) min")
        return parts.joined(separator: " · ")
    }

    /// "2 × 30 s", "10 reps", "20 min", "6 × 30 s, 90 s rest".
    static func activityLine(_ a: PlanProposal.ActivityPart) -> String {
        let each = a.seconds.map(Load.duration) ?? "\(a.reps ?? 0) reps"
        var s = a.rounds > 1 ? "\(a.rounds) × \(each)" : each
        if a.rounds > 1, a.restSeconds > 0, a.seconds != nil, a.restSeconds >= 30 { s += ", \(Load.duration(a.restSeconds)) rest" }
        return s
    }

    private var changeCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("Change something").font(Theme.Typography.bodyStrong)
            HStack(spacing: Theme.Spacing.s) {
                TextField("“Make it 3 days”, “no deadlifts”…", text: $change, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($focus, equals: .change)
                    .padding(.horizontal, Theme.Spacing.m)
                    .padding(.vertical, 10)
                    .background(Theme.Palette.background, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                Button {
                    let text = change
                    change = ""
                    focus = nil
                    Task { await flow.buildPlan(change: text) }
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title).foregroundStyle(Theme.Palette.signal)
                }
                .frame(width: Theme.minTap, height: Theme.minTap)
                .disabled(change.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || flow.isBuilding)
                .accessibilityLabel("Ask for this change")
            }
            Button("Back to the conversation") { flow.backToChat() }
                .font(Theme.Typography.caption)
                .foregroundStyle(Theme.Palette.signalText)
        }
        .card()
    }

    private var building: some View {
        VStack(spacing: Theme.Spacing.m) {
            ProgressView()
            Text("Updating your plan…").font(Theme.Typography.bodyStrong)
        }
        .padding(Theme.Spacing.xxl)
        .background(Theme.Palette.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Theme.Palette.line))
    }

    // MARK: Formatting

    private func dayLabel(_ date: String) -> String {
        CoachValidator.parseDay(date)?.formatted(.dateTime.weekday(.wide).day().month()) ?? date
    }

    /// "W 8 kg × 10 · 3 × 16 kg × 10"
    private func setLine(_ e: PlanProposal.ExercisePart) -> String {
        var parts = e.warmUp.map { "W \(Load.set($0.loadKg, $0.reps))" }
        var groups: [(PlanProposal.SetPart, Int)] = []
        for s in e.working {
            if let last = groups.last, last.0 == s { groups[groups.count - 1].1 += 1 } else { groups.append((s, 1)) }
        }
        parts += groups.map { "\($0.1) × \(Load.set($0.0.loadKg, $0.0.reps))" }
        return parts.joined(separator: " · ")
    }
}

/// The goal as proposed: statement, why, and review date.
struct GoalProposalCard: View {
    let goal: PlanProposal.GoalPart

    var body: some View {
        let review = JournalCalendar.calendar.date(byAdding: .weekOfYear, value: goal.reviewWeeks, to: .now) ?? .now
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Pill(text: "Goal · review \(review.formatted(.dateTime.day().month()))",
                 tint: Theme.Palette.onHero.opacity(0.16), foreground: Theme.Palette.onHero)
            Text(goal.statement).font(Theme.Typography.title)
            if !goal.reason.isEmpty { Text(goal.reason).font(Theme.Typography.body).opacity(0.9) }
            if let words = goal.userWords, !words.isEmpty {
                Text("You said: “\(words)”").font(Theme.Typography.caption).opacity(0.75)
            }
        }
        .foregroundStyle(Theme.Palette.onHero)
        .heroCard()
    }
}
