import SwiftUI

/// Ask coach, inside the workout. Quick actions and typed questions; the reply fits
/// between sets. Reported sets are saved at once, other changes wait for a tap.
struct AskCoachCard: View {
    @Environment(ChatGPTAccount.self) private var account
    @Environment(HealthService.self) private var health

    let conversation: CoachConversation
    let current: ExerciseEntry?
    let restSecondsLeft: () -> Int?
    let onEffects: ([CoachEffect]) -> Void

    @State private var text = ""
    @State private var settings = false
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack {
                Label("Ask coach", systemImage: "bubble.left.and.bubble.right").font(Theme.Typography.bodyStrong)
                Spacer()
                Button { settings = true } label: { Image(systemName: "gearshape") }
                    .frame(width: Theme.minTap, height: Theme.minTap)
                    .accessibilityLabel("Coach settings")
            }

            if !account.isSignedIn {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    Text("Sign in with ChatGPT so the coach can answer. Logging works without it.").eyebrow()
                    Button(account.state == .signingIn ? "Signing in…" : "Continue with ChatGPT") {
                        Task { await account.signIn() }
                    }
                    .buttonStyle(GhostButtonStyle())
                    .disabled(account.state == .signingIn)
                    if let error = account.lastError {
                        Text(error).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.danger)
                    }
                }
            }

            ForEach(conversation.turns.suffix(2)) { turn in
                TurnView(turn: turn) { option in
                    onEffects(conversation.choose(option: option, in: turn.id))
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Spacing.s) {
                    ForEach(CoachChip.allCases, id: \.self) { chip in
                        Button(chip.label) { send(chip: chip) }
                            .font(Theme.Typography.caption)
                            .padding(.horizontal, Theme.Spacing.m)
                            .frame(minHeight: 36)
                            .foregroundStyle(chip == .somethingHurts ? Theme.Palette.danger : Theme.Palette.ink)
                            .overlay(Capsule().strokeBorder(Theme.Palette.line))
                            .disabled(conversation.isWaiting)
                    }
                }
            }

            HStack(spacing: Theme.Spacing.s) {
                TextField("“I managed 7”, “cable machine is busy”…", text: $text, axis: .vertical)
                    .lineLimit(1...3)
                    .focused($typing)
                    .submitLabel(.send)
                    .onSubmit { send(chip: nil) }
                    .padding(.horizontal, Theme.Spacing.m)
                    .padding(.vertical, 10)
                    .background(Theme.Palette.background, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                Button { send(chip: nil) } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title)
                }
                .frame(width: Theme.minTap, height: Theme.minTap)
                .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty || conversation.isWaiting)
                .accessibilityLabel("Send to coach")
            }
        }
        .card()
        .sheet(isPresented: $settings) { SettingsView() }
    }

    private func send(chip: CoachChip?) {
        let typed = chip == nil ? text : nil
        if chip == nil {
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            text = ""
            typing = false
        }
        Task {
            await conversation.ask(text: typed, chip: chip, current: current,
                                   restSecondsLeft: restSecondsLeft(), recovery: health.recovery)
            onEffects([.refresh])
        }
    }
}

private struct TurnView: View {
    let turn: CoachTurn
    let onChoose: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text(turn.userText)
                .font(Theme.Typography.caption)
                .foregroundStyle(Theme.Palette.mute)
                .frame(maxWidth: .infinity, alignment: .trailing)

            switch turn.status {
            case .waiting:
                HStack(spacing: Theme.Spacing.s) {
                    ProgressView()
                    Text("Coach is thinking. You can keep logging.").eyebrow()
                }
            case .failed(let message):
                Text(message).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.danger)
            case .answered(let plan):
                answer(plan)
            }
        }
    }

    @ViewBuilder
    private func answer(_ plan: CoachPlan) -> some View {
        let isSafety = plan.safety != .none
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text(plan.message)
                .font(isSafety ? Theme.Typography.bodyStrong : Theme.Typography.body)
            ForEach(turn.autoNotes, id: \.self) { note in
                Label(note, systemImage: "checkmark").font(Theme.Typography.caption).foregroundStyle(Theme.Palette.success)
            }
            if let applied = turn.appliedOption, plan.options.indices.contains(applied) {
                Label(plan.options[applied].label, systemImage: "checkmark.circle.fill")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Palette.signalText)
            } else {
                ForEach(Array(plan.options.enumerated()), id: \.offset) { i, option in
                    Button(option.label) { onChoose(i) }
                        .buttonStyle(optionStyle(option, safety: isSafety))
                }
            }
        }
        .padding(Theme.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isSafety ? Theme.Palette.danger.opacity(0.08) : Theme.Palette.signalSoft,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.control))
    }

    private func optionStyle(_ option: CoachPlan.Option, safety: Bool) -> AnyButtonStyle {
        if option.primary {
            return AnyButtonStyle(safety ? PrimaryButtonStyle(tint: Theme.Palette.danger, foreground: .white) : PrimaryButtonStyle.signal)
        }
        return AnyButtonStyle(GhostButtonStyle())
    }
}

/// Lets one view pick between button styles.
struct AnyButtonStyle: ButtonStyle {
    private let make: (Configuration) -> AnyView
    init<S: ButtonStyle>(_ style: S) { make = { AnyView(style.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}
