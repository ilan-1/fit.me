import SwiftData
import SwiftUI

/// The coach line under the current exercise: the next target and why, from the progression
/// rules, so it works with no signal. Tapping it opens the coach.
struct WorkoutCoachLineView: View {
    let text: String
    var onTap: (() -> Void)?

    var body: some View {
        Button { onTap?() } label: {
            HStack(alignment: .top, spacing: Theme.Spacing.s) {
                Circle().fill(Theme.Palette.signal).frame(width: 8, height: 8).padding(.top, 4)
                Text(text)
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Palette.ink)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if onTap != nil {
                    Image(systemName: "bubble.left").foregroundStyle(Theme.Palette.mute)
                }
            }
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.vertical, Theme.Spacing.s)
            .background(Theme.Palette.signalSoft, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
        }
        .buttonStyle(.plain)
        .disabled(onTap == nil)
        .accessibilityLabel("Coach: \(text)")
    }
}

/// One tap after a working set: how many reps were left, or too heavy / too easy.
struct SetCheckInRow: View {
    let set: WorkoutSet
    let onPick: (_ rir: Int, _ tooHeavy: Bool) -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack(spacing: Theme.Spacing.m) {
                Text("Set \(set.label): reps left?").font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                word("Too heavy") { onPick(0, true) }
                word("Too easy") { onPick(4, false) }
                Button { onDismiss() } label: { Image(systemName: "xmark").font(.caption) }
                    .frame(width: 28, height: 32)
                    .accessibilityLabel("Skip check-in")
            }
            HStack(spacing: Theme.Spacing.xs) {
                ForEach(0...4, id: \.self) { n in
                    chip(n == 4 ? "4+" : "\(n)") { onPick(n, false) }
                        .accessibilityLabel("\(n) reps in reserve")
                }
            }
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.s)
        .background(Theme.Palette.background, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
    }

    private func word(_ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(Theme.Typography.caption.weight(.semibold)).lineLimit(1).fixedSize()
                .frame(minHeight: 32)
        }
        .foregroundStyle(Theme.Palette.ink)
    }

    private func chip(_ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(Theme.Typography.bodyStrong)
                .frame(maxWidth: .infinity, minHeight: 38)
                .foregroundStyle(Theme.Palette.ink)
                .background(Theme.Palette.card, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.Palette.line))
        }
    }
}

/// The app's own suggestion after a set that clearly beat or missed its target.
struct NudgeCard: View {
    let nudge: WorkoutNudge
    /// Set once applied (automatically or on tap): shows Undo.
    let appliedText: String?
    let canAsk: Bool
    let onApply: () -> Void
    let onKeep: () -> Void
    let onUndo: () -> Void
    let onAsk: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Label(nudge.direction == .up ? "Go heavier?" : "Lighter for the rest?",
                  systemImage: nudge.direction == .up ? "arrow.up.right" : "arrow.down.right")
                .font(Theme.Typography.bodyStrong)
            if let appliedText {
                HStack {
                    Label(appliedText, systemImage: "checkmark").font(Theme.Typography.caption).foregroundStyle(Theme.Palette.success)
                    Spacer()
                    Button("Undo", action: onUndo).font(Theme.Typography.caption)
                }
            } else {
                Text(nudge.text).font(Theme.Typography.body).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Theme.Spacing.s) {
                    Button(nudge.loadKg > 0 ? "Apply \(Load.kg(nudge.loadKg))" : "Apply \(nudge.reps) reps", action: onApply)
                        .buttonStyle(PrimaryButtonStyle.signal)
                    Button("Keep", action: onKeep).buttonStyle(GhostButtonStyle())
                }
                if canAsk {
                    Button("Ask why", action: onAsk).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.signalText)
                }
            }
        }
        .padding(Theme.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Palette.signalSoft, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
    }
}

/// Quick messages to the coach during a workout.
enum WorkoutCoachChip: CaseIterable {
    case tooHard, swap, shortOnTime, somethingHurts

    var label: String {
        switch self {
        case .tooHard: "Too hard"
        case .swap: "Swap"
        case .shortOnTime: "Short on time"
        case .somethingHurts: "Something hurts"
        }
    }

    func message(exercise: String?) -> String {
        let ex = exercise ?? "this exercise"
        switch self {
        case .tooHard: return "\(ex) feels too hard today."
        case .swap: return "Can I swap \(ex) for something else?"
        case .shortOnTime: return "I'm short on time. How should I finish?"
        case .somethingHurts: return "Something hurts."
        }
    }
}

/// The coach inside the exercise card: the latest exchange about this exercise (what it saved,
/// proposed or offered), quick asks for the exercise, and Ask coach, which opens the conversation to type.
struct WorkoutCoachStrip: View {
    @Environment(ChatGPTAccount.self) private var account
    let agent: CoachAgent?
    let session: Session
    let current: ExerciseEntry?
    let send: (String) -> Void
    let onOpen: () -> Void
    let onFinish: (String) -> Void
    let onStopExercise: () -> Void

    static let quick: [WorkoutCoachChip] = [.tooHard, .swap, .shortOnTime, .somethingHurts]

    var body: some View {
        if !account.isSignedIn {
            HStack(spacing: Theme.Spacing.s) {
                CoachAvatar(size: 20)
                Text("Sign in with ChatGPT to ask the coach. The coach line and nudges work without it.")
                    .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
            }
        } else if let agent {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                if let current, let exchange = agent.workoutExchange(session: session.id, entry: current.id) {
                    WorkoutLatestExchange(agent: agent, exchange: exchange, current: current,
                                          onFinish: onFinish, onStopExercise: onStopExercise)
                        .padding(Theme.Spacing.s)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.Palette.background, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                }
                // One row: Ask coach first, then the quick asks, scrolling sideways if they don't fit,
                // so the set card below stays on screen.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Button(action: onOpen) {
                            HStack(spacing: 6) {
                                CoachAvatar(size: 18)
                                Text("Ask coach").font(Theme.Typography.caption.weight(.semibold))
                            }
                            .padding(.horizontal, Theme.Spacing.s)
                            .frame(minHeight: 34)
                            .background(Theme.Palette.background, in: Capsule())
                            .overlay(Capsule().strokeBorder(Theme.Palette.ink))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.Palette.ink)
                        chips(agent)
                    }
                }
            }
        } else if ToolSupportProbe.cached(for: account.activeModel) == .unsupported {
            Text("Pick another model in Settings to ask the coach mid-workout. The coach line and nudges still work.")
                .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
        } else if (UserDefaults.standard.object(forKey: CoachAgent.enabledKey) as? Bool ?? true) {
            HStack(spacing: Theme.Spacing.s) {
                CoachAvatar(size: 20)
                Text("Coach is getting ready. The coach line and nudges already work.")
                    .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
            }
        }
    }

    private func chips(_ agent: CoachAgent, _ list: [WorkoutCoachChip] = WorkoutCoachStrip.quick) -> some View {
        ForEach(list, id: \.self) { chip in
            Button(chip.label) { send(chip.message(exercise: current?.exerciseName)) }
                .font(Theme.Typography.caption)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, Theme.Spacing.m)
                .frame(minHeight: 34)
                .foregroundStyle(chip == .somethingHurts ? Theme.Palette.danger : Theme.Palette.ink)
                .overlay(Capsule().strokeBorder(Theme.Palette.line))
                .disabled(agent.isWaiting)
        }
    }
}

/// One line for a change that was applied: "Swapped Bench press for Push-up", with Undo while it can be undone.
struct AppliedChangeLine: View {
    let text: String
    var icon = "checkmark"
    let onUndo: (() -> Void)?

    static func swapText(from: String, to: String) -> String { "Swapped \(from) for \(to)" }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
            Label(text, systemImage: icon)
                .font(Theme.Typography.caption)
                .foregroundStyle(Theme.Palette.mute)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let onUndo { Button("Undo", action: onUndo).font(Theme.Typography.caption) }
        }
    }
}

/// The last question asked on this exercise and the reply, with what the coach saved and proposed.
/// Once its changes are applied only a line per change stays; Ask coach still has the conversation.
struct WorkoutLatestExchange: View {
    @Environment(HealthService.self) private var health
    @Environment(\.modelContext) private var context
    let agent: CoachAgent
    let exchange: WorkoutExchange
    let current: ExerciseEntry?
    let onFinish: (String) -> Void
    let onStopExercise: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            if !exchange.isSettled {
                Text(exchange.question.text)
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Palette.mute)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if exchange.isLatest, exchange.reply == nil {
                if agent.isWaiting {
                    HStack(spacing: Theme.Spacing.s) {
                        ProgressView()
                        Text((agent.activity ?? "Coach is thinking") + ". You can keep logging.").eyebrow()
                    }
                } else if let error = agent.error {
                    Text(error).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.danger)
                    Button("Try again") { Task { await agent.retry(recovery: health.recovery) } }
                        .buttonStyle(GhostButtonStyle())
                }
            }
            if let reply = exchange.reply {
                if !exchange.isSettled {
                    Text(reply.text)
                        .font(reply.isSafety ? Theme.Typography.bodyStrong : Theme.Typography.body)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let turn = reply.turnID {
                    ForEach(agent.loggedSets(turn: turn)) { row in
                        HStack {
                            Label(row.text, systemImage: row.undone ? "arrow.uturn.backward" : "checkmark")
                                .font(Theme.Typography.caption)
                                .foregroundStyle(row.undone ? Theme.Palette.mute : Theme.Palette.success)
                            Spacer()
                            if !row.undone {
                                Button("Undo") { agent.undoLogged(row.record) }.font(Theme.Typography.caption)
                            }
                        }
                    }
                    if exchange.isSettled {
                        ForEach(exchange.applied) { c in
                            AppliedChangeLine(text: line(c), onUndo: proposal(of: c).map { p in { agent.undoChange(p, change: c.id) } })
                        }
                    } else {
                        ForEach(exchange.proposals, id: \.id) { p in
                            ProposalCard(proposal: p, chat: agent)
                        }
                    }
                    if let offer = agent.finishOffer, offer.turn == turn {
                        Button("Finish workout") { onFinish(offer.reason) }
                            .buttonStyle(PrimaryButtonStyle.signal)
                    }
                    if agent.painTurn == turn {
                        HStack(spacing: Theme.Spacing.s) {
                            if let current, !current.isComplete {
                                Button("Stop \(current.exerciseName)") { onStopExercise(); agent.clearPain() }
                                    .buttonStyle(PrimaryButtonStyle(tint: Theme.Palette.danger, foreground: .white))
                            }
                            Button("End workout") { onFinish("Pain"); agent.clearPain() }
                                .buttonStyle(GhostButtonStyle())
                        }
                    }
                }
            }
        }
    }

    private func proposal(of c: ProposedChange) -> CoachProposal? {
        exchange.proposals.first { $0.changes.contains { $0.id == c.id } }
    }

    private func line(_ c: ProposedChange) -> String {
        guard c.op == .swapExercise, let key = c.newExerciseKey, let new = Journal(context: context).exercise(key: key) else { return c.title }
        return AppliedChangeLine.swapText(from: c.exerciseName ?? "exercise", to: new.name)
    }
}

/// The whole workout segment of the coach thread, half height over the workout.
struct WorkoutCoachSheet: View {
    let agent: CoachAgent
    let session: Session
    let send: (String) -> Void
    @State private var text = ""

    var body: some View {
        VStack(spacing: 0) {
            Text("Coach · \(session.title)").font(Theme.Typography.bodyStrong).padding(Theme.Spacing.m)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Theme.Spacing.m) {
                        let mine = agent.messages.filter { $0.sessionID == session.id }
                        if mine.isEmpty {
                            Text("Tell the coach what you just did, or ask for a swap, more rest or a shorter finish.")
                                .foregroundStyle(Theme.Palette.mute)
                        }
                        ForEach(mine) { CoachChatBubble(message: $0, chat: agent) }
                        if agent.isWaiting {
                            HStack(spacing: Theme.Spacing.s) {
                                ProgressView()
                                Text((agent.activity ?? "Coach is thinking") + "…").eyebrow()
                            }
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(Theme.Spacing.l)
                }
                .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: agent.messages.count) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            HStack(spacing: Theme.Spacing.s) {
                TextField("Message your coach", text: $text, axis: .vertical)
                    .lineLimit(1...3)
                    .padding(.horizontal, Theme.Spacing.m)
                    .padding(.vertical, 10)
                    .background(Theme.Palette.card, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                Button {
                    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !t.isEmpty else { return }
                    text = ""
                    send(t)
                } label: { Image(systemName: "arrow.up.circle.fill").font(.title) }
                    .frame(width: Theme.minTap, height: Theme.minTap)
                    .disabled(agent.isWaiting)
                    .accessibilityLabel("Send")
            }
            .padding(Theme.Spacing.m)
        }
        .background(Theme.Palette.background)
        .presentationDetents([.medium, .large])
    }
}

/// Lets one view pick between button styles.
struct AnyButtonStyle: ButtonStyle {
    private let make: (Configuration) -> AnyView
    init<S: ButtonStyle>(_ style: S) { make = { AnyView(style.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}
