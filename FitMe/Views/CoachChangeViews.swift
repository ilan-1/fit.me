import SwiftData
import SwiftUI

/// Turns an evidence ref into a line the user can read, from the journal itself (never from
/// model prose): "Bench press, Mon 30 Nov: 77.5 kg × 5, 5, 5 at RIR 2".
@MainActor
enum EvidenceText {
    static func line(_ ref: String, context: ModelContext) -> String {
        let parts = ref.split(separator: ":", maxSplits: 2).map(String.init)
        let fmt = Date.FormatStyle().weekday(.abbreviated).day().month(.abbreviated)
        func date(_ s: String) -> Date? { JournalCalendar.parseDay(s) }
        switch parts.first {
        case "h" where parts.count == 3:
            let key = parts[1]
            let name = Journal(context: context).exercise(key: key)?.name ?? key
            guard let d = date(parts[2]) else { return name }
            let exposure = ProgressionAdvisor(context: context, now: .distantFuture).exposures(of: key)
                .first { JournalCalendar.calendar.isDate($0.date, inSameDayAs: d) }
            return "\(name), \(d.formatted(fmt))" + (exposure.map { ": " + Progression.describe($0) } ?? "")
        case "s":
            guard parts.count >= 2, let d = date(parts[1]) else { return "A session" }
            let read = CoachReadTools(context: context)
            if let s = read.session(ref: ref) {
                return "\(s.activityType ?? s.title), \(d.formatted(fmt)) (\(s.status.words))"
            }
            return "Session on \(d.formatted(fmt))"
        case "w": return "Your week" + (parts.count >= 2 ? date(parts[1]).map { " from \($0.formatted(fmt))" } ?? "" : "")
        case "rt": return "Your routine"
        case "r":
            return parts.count >= 2 ? "Recovery from Apple Health, \(date(parts[1])?.formatted(fmt) ?? parts[1])" : "Recovery"
        case "k": return "Your consistency"
        case "p": return "Progress: " + (parts.count >= 2 ? (parts[1] == "e1rm" ? "estimated 1RM" : words(parts[1])) : "trend")
        case "goal": return "Your goal"
        case "c": return "An earlier change"
        case "cp": return "Your roadmap" + (parts.count >= 2 ? ", week \(parts[1])" : "")
        case "profile": return "Your profile"
        default: return words(ref)
        }
    }

    /// An identifier as words: "top_set" → "top set".
    nonisolated static func words(_ id: String) -> String {
        id.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
    }

    /// The rule behind a change: "progressive-overload/double-progression" → "Double progression".
    static func rule(_ principle: String) -> String {
        let name = words(principle.split(separator: "/").last.map(String.init) ?? principle)
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    /// The engine's suggestion with its code in words: "60 kg × 8 (avoid_discomfort)" → "60 kg × 8 (avoiding discomfort)".
    static func engine(_ suggestion: String) -> String {
        Progression.Code.allCases.reduce(suggestion) { text, code in
            let label = CoachReason(code: code.rawValue, text: "", evidence: [], principle: "").label.lowercased()
            return text.replacingOccurrences(of: "(\(code.rawValue))", with: "(\(label))")
        }
    }
}

/// The reason behind a change: what changed, why, the evidence and the rule.
struct WhyDetails: View {
    @Environment(\.modelContext) private var context
    let reason: CoachReason
    var engine: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(reason.text).font(Theme.Typography.body).fixedSize(horizontal: false, vertical: true)
            ForEach(reason.evidence, id: \.self) { ref in
                Label(EvidenceText.line(ref, context: context), systemImage: "doc.text.magnifyingglass")
                    .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // What the user asked for needs no rule to back it.
            if !reason.principle.isEmpty, reason.code != "preference" {
                HStack(spacing: 6) {
                    Pill(text: reason.label, tint: Theme.Palette.signalSoft, foreground: Theme.Palette.signalText)
                    Text(EvidenceText.rule(reason.principle)).font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            if let engine {
                Text("Engine suggested \(EvidenceText.engine(engine))").font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
            }
        }
    }
}

/// The coach's proposal in chat: each change with a Why to open, Apply / Not now, or, once
/// applied, a tick and Undo. Planned workouts get their own short card (`PlanCard`).
struct ProposalCard: View {
    @Environment(\.modelContext) private var context
    let proposal: CoachProposal
    let chat: CoachAgent

    var body: some View {
        let changes = proposal.changes
        if !changes.isEmpty, changes.allSatisfy({ $0.op == .planSession }) {
            PlanCard(proposal: proposal, chat: chat)
        } else {
            changeList(changes)
        }
    }

    private func changeList(_ changes: [ProposedChange]) -> some View {
        let pending = changes.filter(\.isPending)
        return VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text(proposal.summary).font(Theme.Typography.heading)
            ForEach(changes) { c in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        // Arrows only for weights, reps and sets that go up or down, not for minutes.
                        if [.setTargets, .addSets, .removeSets].contains(c.op), c.seconds == nil, c.direction != .same {
                            Text(arrow(c.direction)).foregroundStyle(c.direction == .up ? Theme.Palette.signalText : Theme.Palette.mute)
                        }
                        Text(c.title).font(Theme.Typography.body).fixedSize(horizontal: false, vertical: true)
                    }
                    if let r = c.routine { routine(r) }
                    // A change the user asked for needs no explaining.
                    if c.reason.code != "preference" {
                        DisclosureGroup("Why") {
                            WhyDetails(reason: c.reason, engine: c.engine).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .font(Theme.Typography.caption).tint(Theme.Palette.signalText)
                    }
                    HStack {
                        if c.isApplied {
                            Label("Applied", systemImage: "checkmark").font(Theme.Typography.caption).foregroundStyle(Theme.Palette.success)
                            Spacer()
                            Button("Undo") { chat.undoChange(proposal, change: c.id) }.font(Theme.Typography.caption)
                        } else if c.undone {
                            Label("Undone", systemImage: "arrow.uturn.backward").font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                        } else if c.dismissed {
                            Text("Not applied").font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                        }
                    }
                }
                .padding(.vertical, 4)
                if c.id != changes.last?.id { Divider() }
            }
            if !pending.isEmpty {
                HStack(spacing: Theme.Spacing.s) {
                    Button("Apply") { chat.applyProposal(proposal, change: nil) }
                        .buttonStyle(PrimaryButtonStyle.signal)
                    Button("Not now") { chat.dismissProposal(proposal) }
                        .buttonStyle(GhostButtonStyle())
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.Spacing.l)
        .background(Theme.Palette.background, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.Palette.line))
    }

    /// A new or changed routine: its length and lifts.
    private func routine(_ r: RoutineCopy) -> some View {
        let w = PlannedWorkout(date: "", title: r.name, summary: "", durationMin: r.minutes, items: Journal(context: context).placed(r.items))
        let names = ExerciseNames.all(in: context)
        return VStack(alignment: .leading, spacing: 4) {
            Text(w.lengthLine).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
            ForEach(w.lifts) { LiftLine(item: $0, names: names) }
        }
        .padding(.vertical, 4)
    }

    private func arrow(_ d: Progression.Direction) -> String {
        switch d {
        case .up: "▲"
        case .down: "▼"
        case .same: "="
        }
    }
}

/// A coach change on Today or in a session: arrow, new target and "Why", opening the card.
struct CoachChangeLine: View {
    let change: ChangeRecord
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            HStack(spacing: 4) {
                Text(CoachChangeText.arrow(change)).foregroundStyle(Theme.Palette.signalText)
                Text("Coach: \(CoachChangeText.short(change))").foregroundStyle(Theme.Palette.ink)
                Text("· Why").foregroundStyle(Theme.Palette.signalText)
            }
            .font(Theme.Typography.dataSmall)
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showing) { WhySheet(change: change) }
    }
}

struct WhySheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let change: ChangeRecord

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    Text(CoachChangeText.short(change)).font(Theme.Typography.heading)
                    if let why = change.why { WhyDetails(reason: why) }
                    Text("Changed by the coach, \(change.at.formatted(date: .abbreviated, time: .shortened))")
                        .eyebrow()
                    if !Journal(context: context).isUndone(change) {
                        Button("Undo this change") {
                            if ProposalActions(context: context).undoRecord(change) {
                                try? context.save()
                                dismiss()
                            }
                        }
                        .buttonStyle(GhostButtonStyle())
                    }
                }
                .padding(Theme.Spacing.l)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.Palette.background)
            .navigationTitle("Why")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Short words for coach change records.
enum CoachChangeText {
    static func arrow(_ c: ChangeRecord) -> String {
        switch direction(c) {
        case .up: "▲"
        case .down: "▼"
        case .same: "="
        }
    }

    static func direction(_ c: ChangeRecord) -> Progression.Direction {
        switch c.journalAction {
        case .coachAddSets: return .up
        case .coachRemoveSets: return .down
        case .reviseTargets:
            if let key = c.after.keys.sorted().first(where: { $0.hasSuffix(".targetSeconds") }) {
                let was = c.before[key].flatMap { Int($0) } ?? 0, now = c.after[key].flatMap { Int($0) } ?? 0
                return now > was ? .up : now < was ? .down : .same
            }
            let key = c.after.keys.sorted().first { $0.hasSuffix(".targetLoadKg") }
            let b = key.flatMap { c.before[$0] }.flatMap(Double.init) ?? 0
            let a = key.flatMap { c.after[$0] }.flatMap(Double.init) ?? 0
            if a > b + 0.001 { return .up }
            if a < b - 0.001 { return .down }
            let rk = c.after.keys.sorted().first { $0.hasSuffix(".targetReps") }
            let br = rk.flatMap { c.before[$0] }.flatMap(Int.init) ?? 0
            let ar = rk.flatMap { c.after[$0] }.flatMap(Int.init) ?? 0
            return ar > br ? .up : ar < br ? .down : .same
        default: return .same
        }
    }

    static func short(_ c: ChangeRecord) -> String {
        switch c.journalAction {
        case .reviseTargets:
            if let key = c.after.keys.sorted().first(where: { $0.hasSuffix(".targetSeconds") }), let seconds = c.after[key].flatMap({ Int($0) }) {
                return c.targetIDs.count == 1 ? Load.duration(seconds) : "\(c.targetIDs.count) × \(Load.duration(seconds))"
            }
            let lk = c.after.keys.sorted().first { $0.hasSuffix(".targetLoadKg") }
            let rk = c.after.keys.sorted().first { $0.hasSuffix(".targetReps") }
            let load = lk.flatMap { c.after[$0] }.flatMap(Double.init) ?? 0
            let reps = rk.flatMap { c.after[$0] }.flatMap(Int.init) ?? 0
            return "\(c.targetIDs.count) × \(Load.set(load, reps))"
        case .coachAddSets: return "+\(c.after["sets"] ?? "1") set\(c.after["sets"] == "1" ? "" : "s")"
        case .coachRemoveSets: return "−\(c.after["sets"] ?? "1") set\(c.after["sets"] == "1" ? "" : "s")"
        case .swapExercise: return "swapped exercise"
        case .moveSession: return "moved to another day"
        case .coachAddExercise: return "added an exercise"
        case .coachRemoveExercise: return "took out an exercise"
        case .coachMoveExercise: return "changed the order"
        case .deleteSession: return "deleted this workout"
        case .editSet: return "corrected a set"
        case .coachPlanSession: return "planned this session" + (c.after["phase"] == "deload" ? " (deload week)" : "")
        default: return EvidenceText.words(c.action)
        }
    }
}

/// The goal's roadmap on Plan: now, week 4, 8 and 12, with on track / ahead / behind. Tap for
/// each checkpoint's reason.
struct RoadmapStrip: View {
    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<Goal> { $0.statusRaw == "active" }) private var goals: [Goal]
    @Query(filter: #Predicate<GoalCheckpoint> { $0.statusRaw == "active" }, sort: \GoalCheckpoint.week) private var all: [GoalCheckpoint]
    @Environment(HealthService.self) private var healthService
    @State private var showWhy = false

    var body: some View {
        if let goal = goals.min(by: { ($0.rank, $0.startDate) < ($1.rank, $1.startDate) }) {
            let roadmap = GoalRoadmap(context: context, now: AppClock.now, health: healthService.recovery)
            let m = roadmap.metric(for: goal)
            let cps = all.filter { $0.goalID == goal.id }
            let current = roadmap.current(for: goal)?.value
            Button { if !cps.isEmpty { showWhy = true } } label: {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    HStack {
                        Text("Goal").eyebrow()
                        Spacer()
                        if let s = roadmap.status(of: goal) {
                            Pill(text: s.status.label,
                                 tint: s.status == .behind ? Theme.Palette.signalSoft : Theme.Palette.card,
                                 foreground: s.status == .behind ? Theme.Palette.signalText : Theme.Palette.ink)
                        }
                    }
                    Text(goal.statement).font(Theme.Typography.body).foregroundStyle(Theme.Palette.ink)
                        .multilineTextAlignment(.leading)
                    if cps.isEmpty {
                        Text("No roadmap yet. Ask the coach: \"Make a roadmap for my goal.\"")
                            .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                    } else {
                        HStack(alignment: .top, spacing: 0) {
                            column("Now", current.map { GoalRoadmap.format($0, m) } ?? "–", met: nil)
                            ForEach(cps) { c in
                                column("Week \(c.week)", GoalRoadmap.format(c.target, m), met: roadmap.outcome(c, goal: goal))
                            }
                        }
                        Text(m.label + " · tap for why").font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .card()
            .sheet(isPresented: $showWhy) {
                NavigationStack {
                    List(cps) { c in
                        Section("Week \(c.week): \(GoalRoadmap.format(c.target, m))") { WhyDetails(reason: c.why) }
                    }
                    .navigationTitle("Roadmap")
                    .toolbar { Button("Done") { showWhy = false } }
                }
            }
        }
    }

    private func column(_ title: String, _ value: String, met: GoalRoadmap.Status?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
            Text(value).font(Theme.Typography.dataSmall).foregroundStyle(met == .missed ? Theme.Palette.signalText : Theme.Palette.ink)
            if let met, met == .met || met == .missed {
                Text(met.label).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A planned session's lifts on the week card: target, what it was last time, and why.
struct WeekSessionLifts: View {
    let spec: WeekSessionSpec
    let names: [String: String]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            if spec.phase == WeekPhase.deload.rawValue {
                Pill(text: "Deload week", tint: Theme.Palette.signalSoft, foreground: Theme.Palette.signalText)
            }
            ForEach(Array(spec.session.lifts.enumerated()), id: \.offset) { _, e in
                VStack(alignment: .leading, spacing: 1) {
                    LiftLine(item: e, names: names, showsWarmUps: true)
                    // A lift that stays the same needs no explaining.
                    if let was = spec.changedFrom(e) {
                        Text(["Was \(Load.kg(was)).", spec.exerciseReasons[e.exerciseKey]?.text].compactMap { $0 }.joined(separator: " "))
                            .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

/// "Bench press          3 × 80 kg × 5", or "Stationary bike          15 min"
struct LiftLine: View {
    let item: WorkoutItem
    let names: [String: String]
    /// Also says how many warm-up sets come first.
    var showsWarmUps = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
            Text(names[item.exerciseKey] ?? item.exerciseKey).font(Theme.Typography.body)
            Spacer(minLength: 0)
            if let top = item.top {
                Text((showsWarmUps && !item.warmUps.isEmpty ? "\(item.warmUps.count)W + " : "")
                     + (item.working.count == 1 && top.seconds > 0 ? top.text : "\(item.working.count) × \(top.text)"))
                    .font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute).fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
    }
}
