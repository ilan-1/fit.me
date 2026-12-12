import SwiftData
import SwiftUI

/// Onboarding: sign in with ChatGPT, then the Apple Health step and a typed chat with
/// the coach, then the proposal to accept. Shown until onboarding has been accepted once.
struct OnboardingView: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatGPTAccount.self) private var account
    @Environment(HealthService.self) private var health
    @AppStorage(AppFlags.exploringSample) private var exploringSample = false

    @State private var flow: OnboardingFlow?

    var body: some View {
        Group {
            if !account.isSignedIn {
                welcome
            } else if let flow {
                if flow.stage == .proposal, flow.proposal != nil {
                    ProposalView(flow: flow)
                } else {
                    OnboardingChatView(flow: flow)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.Palette.background)
        .task(id: account.isSignedIn) {
            guard account.isSignedIn, flow == nil else { return }
            let f = OnboardingFlow(context: context, model: ChatGPTResponses(account: account, mode: "onboarding"))
            flow = f
            if f.stage != .health { f.health = await HealthSummary.load(from: health) }
        }
    }

    private var welcome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.xxl) {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    Text("fit.me").font(.custom(Theme.FontName.display, size: 56, relativeTo: .largeTitle))
                    Text("Your AI strength coach. It gets to know you, plans your week and adjusts while you train.")
                        .font(Theme.Typography.heading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, Theme.Spacing.xxxl)

                VStack(alignment: .leading, spacing: 0) {
                    Text("How it starts").overline().padding(.bottom, Theme.Spacing.s)
                    ForEach(Array(OnboardingStep.allCases.enumerated()), id: \.element) { i, step in
                        WelcomeStepRow(number: i + 1, step: step)
                        if i < OnboardingStep.allCases.count - 1 { Divider().overlay(Theme.Palette.line) }
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.xxl)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: Theme.Spacing.m) {
                Button {
                    Task { await account.signIn() }
                } label: {
                    HStack(spacing: Theme.Spacing.s) {
                        if account.state == .signingIn { ProgressView().tint(Theme.Palette.onSignal) }
                        Text(account.state == .signingIn ? "Signing in…" : "Sign in with ChatGPT")
                    }
                }
                .buttonStyle(PrimaryButtonStyle.signal)
                .disabled(account.state == .signingIn)
                if let error = account.lastError {
                    Text(error).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.danger)
                }
                Text("The coach runs on your ChatGPT plan. Sign-in opens OpenAI; Fit.me never sees your password.")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Palette.mute)
                    .multilineTextAlignment(.center)
                Button("Just looking? Explore with a sample user") {
                    SampleData.seedIfNeeded(context)
                    exploringSample = true
                }
                .font(Theme.Typography.caption.weight(.semibold))
                .foregroundStyle(Theme.Palette.ink)
                .underline()
                .frame(minHeight: Theme.minTap)
            }
            .padding(.horizontal, Theme.Spacing.xxl)
            .padding(.top, Theme.Spacing.m)
            .padding(.bottom, Theme.Spacing.s)
            .background(Theme.Palette.background)
        }
    }
}

/// The four steps of onboarding, shown on the welcome screen and as "Step n of 4" along the way.
enum OnboardingStep: CaseIterable {
    case signIn, health, chat, week

    var title: String {
        switch self {
        case .signIn: "Sign in with ChatGPT"
        case .health: "Connect Apple Health"
        case .chat: "Chat with your coach"
        case .week: "Get your first week"
        }
    }

    var detail: String {
        switch self {
        case .signIn: "The coach thinks with your ChatGPT plan."
        case .health: "Optional. Sleep, heart rate and other workouts help it judge recovery."
        case .chat: "About five minutes: your goal, your week, your gym, anything to work around."
        case .week: "Review the plan, change anything in words, then start."
        }
    }

    var number: Int { (Self.allCases.firstIndex(of: self) ?? 0) + 1 }

    init(_ stage: OnboardingStage) {
        switch stage {
        case .health: self = .health
        case .chat: self = .chat
        default: self = .week
        }
    }
}

struct WelcomeStepRow: View {
    let number: Int
    let step: OnboardingStep

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.m) {
            Text(String(format: "%02d", number))
                .font(Theme.Typography.dataSmall)
                .foregroundStyle(number == 1 ? Theme.Palette.signalText : Theme.Palette.mute)
                .frame(width: 24, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title).font(Theme.Typography.bodyStrong)
                Text(step.detail).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, Theme.Spacing.m)
        .accessibilityElement(children: .combine)
    }
}

/// "STEP 2 OF 4 · CONNECT APPLE HEALTH" above each onboarding screen.
struct OnboardingStepLabel: View {
    let step: OnboardingStep

    var body: some View {
        HStack(spacing: 6) {
            Text("Step \(step.number) of \(OnboardingStep.allCases.count)")
                .font(Theme.Typography.overline).tracking(1).textCase(.uppercase)
                .foregroundStyle(Theme.Palette.signalText)
            Text("·").foregroundStyle(Theme.Palette.mute)
            Text(step.title).overline()
        }
    }
}

enum AppFlags {
    /// The user chose to look around with the sample user instead of doing onboarding.
    static let exploringSample = "onboarding.exploringSample"
}

// MARK: - Chat

struct OnboardingChatView: View {
    @Environment(HealthService.self) private var health
    let flow: OnboardingFlow

    @State private var text = ""
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Theme.Spacing.m) {
                        ForEach(flow.messages) { Bubble(message: $0) }
                        if flow.stage == .health { healthButtons }
                        status
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, Theme.Spacing.l)
                    .padding(.vertical, Theme.Spacing.m)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: flow.messages.count) { scrollDown(proxy) }
                .onChange(of: flow.isWaiting) { scrollDown(proxy) }
                .onChange(of: flow.canBuildPlan) { scrollDown(proxy) }
                .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            if flow.stage == .chat { inputBar }
        }
        .background(Theme.Palette.background)
    }

    private func scrollDown(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
    }

    // MARK: Parts

    private var header: some View {
        let answered = flow.answeredCount
        let total = OnboardingTopic.allCases.count
        return VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            OnboardingStepLabel(step: OnboardingStep(flow.stage))
            Text(flow.stage == .health ? "Before we talk" : "Getting to know you").font(Theme.Typography.heading)
            HStack(spacing: 4) {
                ForEach(OnboardingTopic.allCases, id: \.self) { topic in
                    Capsule()
                        .fill(flow.facts.isAnswered(topic) ? Theme.Palette.signal : Theme.Palette.line)
                        .frame(height: 4)
                }
            }
            Text(flow.stage == .health ? "Apple Health"
                 : flow.openTopics.first.map { "\(answered) of \(total) · \($0.title)" } ?? "\(total) of \(total) · Ready to plan")
                .eyebrow()
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.top, Theme.Spacing.l)
        .padding(.bottom, Theme.Spacing.m)
        .background(Theme.Palette.background)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.Palette.line).frame(height: 1) }
    }

    @ViewBuilder
    private var healthButtons: some View {
        VStack(spacing: Theme.Spacing.s) {
            if health.state == .unavailable {
                Text("Apple Health isn't available on this device.").eyebrow()
                Button("Continue") { answerHealth(connect: false) }.buttonStyle(PrimaryButtonStyle.signal)
            } else {
                Button("Connect Apple Health") { answerHealth(connect: true) }.buttonStyle(PrimaryButtonStyle.signal)
                Button("Not now") { answerHealth(connect: false) }.buttonStyle(GhostButtonStyle())
            }
        }
        .disabled(flow.isWaiting)
        .padding(.top, Theme.Spacing.s)
    }

    private func answerHealth(connect: Bool) {
        Task {
            if connect { await health.requestAccess() }
            let summary = connect ? await HealthSummary.load(from: health) : .notConnected
            await flow.answerHealth(connected: connect && health.state == .asked, summary: summary)
        }
    }

    @ViewBuilder
    private var status: some View {
        if flow.isWaiting {
            HStack(spacing: Theme.Spacing.s) {
                ProgressView()
                Text("Coach is typing…").eyebrow()
            }
        }
        if let error = flow.error {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                Text(error).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.danger)
                Button("Try again") { Task { await flow.retry() } }.buttonStyle(GhostButtonStyle())
            }
        }
        if flow.isBuilding {
            HStack(spacing: Theme.Spacing.s) {
                ProgressView()
                Text("Building your first week. This can take up to a minute.").eyebrow()
            }
            .padding(.top, Theme.Spacing.s)
        } else if flow.stage == .chat, flow.canBuildPlan {
            VStack(spacing: Theme.Spacing.s) {
                Button("Build my first week") { Task { await flow.buildPlan() } }
                    .buttonStyle(PrimaryButtonStyle.signal)
                if flow.proposal != nil {
                    Button("Back to my plan") { flow.showProposal() }.buttonStyle(GhostButtonStyle())
                }
            }
            .padding(.top, Theme.Spacing.s)
        }
    }

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            if !flow.examples.isEmpty, !flow.isWaiting {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Theme.Spacing.s) {
                        ForEach(flow.examples, id: \.self) { example in
                            Button(example) { send(example) }
                                .font(Theme.Typography.caption)
                                .foregroundStyle(Theme.Palette.ink)
                                .lineLimit(1)
                                .padding(.horizontal, Theme.Spacing.m)
                                .frame(minHeight: 36)
                                .overlay(Capsule().strokeBorder(Theme.Palette.line))
                        }
                    }
                }
            }
            HStack(spacing: Theme.Spacing.s) {
                TextField("Type your answer…", text: $text, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($typing)
                    .padding(.horizontal, Theme.Spacing.m)
                    .padding(.vertical, 10)
                    .background(Theme.Palette.card, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.Palette.line))
                Button { send(text) } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title).foregroundStyle(Theme.Palette.signal)
                }
                .frame(width: Theme.minTap, height: Theme.minTap)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || flow.isWaiting || flow.isBuilding)
                .accessibilityLabel("Send")
            }
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.s)
        .background(Theme.Palette.background)
        .overlay(alignment: .top) { Rectangle().fill(Theme.Palette.line).frame(height: 1) }
    }

    private func send(_ value: String) {
        let typed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, !flow.isWaiting, !flow.isBuilding else { return }
        text = ""
        Task { await flow.send(typed) }
    }
}

private struct Bubble: View {
    let message: OnboardingMessage

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 48)
                Text(message.text)
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.Palette.onAccent)
                    .padding(.horizontal, Theme.Spacing.m)
                    .padding(.vertical, 10)
                    .background(Theme.Palette.accent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        case .coach, .app:
            HStack {
                Text(message.text)
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.Palette.ink)
                    .padding(.horizontal, Theme.Spacing.m)
                    .padding(.vertical, 10)
                    .background(message.role == .app ? Theme.Palette.signalSoft : Theme.Palette.card,
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(message.role == .app ? .clear : Theme.Palette.line))
                Spacer(minLength: 48)
            }
        }
    }
}
