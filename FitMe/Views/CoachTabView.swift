import SwiftData
import SwiftUI

/// The Coach tab: talk to your coach any time. It knows your goal, plan, history and
/// recovery; anything it offers to change waits for your tap.
struct CoachTabView: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatGPTAccount.self) private var account
    @Environment(HealthService.self) private var health
    @Environment(AppChrome.self) private var chrome
    @State private var chat: (any CoachTabModel)?
    @AppStorage(CoachAgent.enabledKey) private var agentEnabled = true
    @State private var text = ""
    @State private var confirmClear = false
    @FocusState private var typing: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                if !account.isSignedIn {
                    signedOut
                } else if let chat {
                    conversation(chat)
                    inputBar(chat)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(Theme.Palette.background)
            .toolbar(.hidden, for: .navigationBar)
        }
        .task(id: "\(account.isSignedIn)|\(account.activeModel)|\(agentEnabled)") {
            await chooseCoach()
            sendPendingRequest()
        }
        .onChange(of: chrome.coachRequest) { sendPendingRequest() }
        // Workout turns are saved by the workout screen's coach: show them here too.
        .onAppear { (chat as? CoachAgent)?.reload() }
        .confirmationDialog("Clear the conversation?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear conversation", role: .destructive) { chat?.clear() }
        } message: {
            Text("The coach forgets this chat. Your plan, history and About you stay.")
        }
    }

    /// The agent coach for models that passed the tool probe (checked once per model), the
    /// basic coach otherwise.
    private func chooseCoach() async {
        guard account.isSignedIn else { chat = nil; return }
        let slug = account.activeModel
        if agentEnabled, ToolSupportProbe.cached(for: slug) == .unknown {
            await ToolSupportProbe.probe(model: ChatGPTResponses(account: account, mode: "probe", model: slug), slug: slug)
        }
        if CoachAgent.isAvailable(for: slug) {
            if !(chat is CoachAgent) {
                chat = CoachAgent(context: context, model: ChatGPTResponses(account: account, mode: "chat"), health: health)
            }
        } else if !(chat is CoachChat) {
            chat = CoachChat(context: context, model: ChatGPTResponses(account: account, mode: "chat"))
        }
    }

    // MARK: Parts

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(account.isSignedIn ? "Knows your plan, history and recovery" : "Your AI strength coach").eyebrow()
                Text("Coach").font(Theme.Typography.largeTitle)
            }
            Spacer()
            if let chat, !chat.messages.isEmpty {
                Button { confirmClear = true } label: { Image(systemName: "square.and.pencil").font(.title3) }
                    .frame(width: Theme.minTap, height: Theme.minTap)
                    .accessibilityLabel("New conversation")
            }
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.top, Theme.Spacing.xl)
        .padding(.bottom, Theme.Spacing.s)
    }

    private var signedOut: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text("Sign in to talk to your coach").font(Theme.Typography.heading)
            Text("The coach runs on your ChatGPT plan. Logging, your plan and progress work without it.")
                .foregroundStyle(Theme.Palette.mute)
            Button(account.state == .signingIn ? "Signing in…" : "Sign in with ChatGPT") {
                Task { await account.signIn() }
            }
            .buttonStyle(PrimaryButtonStyle.signal)
            .disabled(account.state == .signingIn)
            if let error = account.lastError {
                Text(error).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.danger)
            }
            Spacer()
        }
        .padding(Theme.Spacing.l)
    }

    private func conversation(_ chat: any CoachTabModel) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    if chat.messages.isEmpty { starters(chat) }
                    ForEach(chat.messages) { message in
                        CoachChatBubble(message: message, chat: chat)
                    }
                    if chat.isWaiting && (chat.activity != nil || chat.messages.last?.role == .user) {
                        HStack(spacing: Theme.Spacing.s) {
                            ProgressView()
                            Text((chat.activity ?? "Coach is thinking") + "…").eyebrow()
                        }
                    }
                    if let error = chat.error {
                        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                            Text(error).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.danger)
                            Button("Try again") { Task { await chat.retry(recovery: health.recovery) } }
                                .buttonStyle(GhostButtonStyle())
                        }
                    }
                    if let last = chat.messages.last, last.role == .coach, !last.quickReplies.isEmpty, !chat.isWaiting {
                        chips(last.quickReplies, chat: chat)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.vertical, Theme.Spacing.m)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: chat.messages.count) { scrollDown(proxy) }
            .onChange(of: chat.isWaiting) { scrollDown(proxy) }
            .onChange(of: chat.messages.last?.text) { scrollDown(proxy) }
            .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    private func starters(_ chat: any CoachTabModel) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text(chat.intro)
                .foregroundStyle(Theme.Palette.mute)
            Text("Try").overline().padding(.top, Theme.Spacing.s)
            ForEach(CoachChatPrompt.starters, id: \.self) { starter in
                Button { send(starter, chat: chat) } label: {
                    HStack {
                        Text(starter).font(Theme.Typography.body).foregroundStyle(Theme.Palette.ink)
                        Spacer()
                        Image(systemName: "arrow.up.right").foregroundStyle(Theme.Palette.mute)
                    }
                    .padding(Theme.Spacing.m)
                    .frame(minHeight: Theme.minTap)
                    .background(Theme.Palette.card, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.Palette.line))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func chips(_ replies: [String], chat: any CoachTabModel) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Spacing.s) {
                ForEach(replies, id: \.self) { reply in
                    Button(reply) { send(reply, chat: chat) }
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.Palette.ink)
                        .lineLimit(1)
                        .padding(.horizontal, Theme.Spacing.m)
                        .frame(minHeight: 36)
                        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.Palette.line))
                }
            }
        }
    }

    private func inputBar(_ chat: any CoachTabModel) -> some View {
        HStack(alignment: .bottom, spacing: Theme.Spacing.s) {
            TextField("Message your coach", text: $text, axis: .vertical)
                .lineLimit(1...5)
                .focused($typing)
                .padding(.horizontal, Theme.Spacing.m)
                .padding(.vertical, 10)
                .background(Theme.Palette.card, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.Palette.line))
            Button { send(text, chat: chat) } label: {
                Image(systemName: "arrow.up")
                    .font(.headline)
                    .foregroundStyle(Theme.Palette.onSignal)
                    .frame(width: Theme.minTap, height: Theme.minTap)
                    .background(Theme.Palette.signal, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
            }
            .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty || chat.isWaiting)
            .opacity(text.trimmingCharacters(in: .whitespaces).isEmpty || chat.isWaiting ? 0.4 : 1)
            .accessibilityLabel("Send")
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.s)
        .background(Theme.Palette.background)
        .overlay(alignment: .top) { Rectangle().fill(Theme.Palette.line).frame(height: 1) }
    }

    /// The weekly review button on Plan leaves a request here.
    private func sendPendingRequest() {
        guard let request = chrome.coachRequest, let chat, !chat.isWaiting else { return }
        chrome.coachRequest = nil
        Task {
            if let agent = chat as? CoachAgent {
                await agent.send(request.text, recovery: health.recovery, mode: request.mode)
            } else {
                await chat.send(request.text, recovery: health.recovery)
            }
        }
    }

    private func send(_ message: String, chat: any CoachTabModel) {
        let m = message
        text = ""
        Task { await chat.send(m, recovery: health.recovery) }
    }

    private func scrollDown(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
    }
}

/// One message: the user's on the right in ink, the coach's on the left with its suggestions.
struct CoachChatBubble: View {
    let message: CoachChatMessage
    let chat: any CoachTabModel

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 48)
                Text(message.text)
                    .foregroundStyle(Theme.Palette.onAccent)
                    .padding(.horizontal, Theme.Spacing.m)
                    .padding(.vertical, 10)
                    .background(Theme.Palette.accent, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            }
        case .coach:
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                HStack(spacing: 6) {
                    Circle().fill(message.isSafety ? Theme.Palette.danger : Theme.Palette.signal).frame(width: 8, height: 8)
                    Text("Coach").font(Theme.Typography.overline).tracking(1).textCase(.uppercase)
                        .foregroundStyle(Theme.Palette.mute)
                }
                Text(message.text)
                    .font(message.isSafety ? Theme.Typography.bodyStrong : Theme.Typography.body)
                    .foregroundStyle(Theme.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(chat.proposals(for: message), id: \.id) { p in
                    ProposalCard(proposal: p, chat: chat)
                }
                ForEach(Array(message.suggestions.enumerated()), id: \.offset) { i, s in
                    if let done = message.applied[i] {
                        Label(done, systemImage: "checkmark").font(Theme.Typography.caption)
                            .foregroundStyle(Theme.Palette.success)
                    } else {
                        Button(s.label) { chat.apply(messageID: message.id, index: i) }
                            .buttonStyle(i == 0 ? AnyButtonStyle(PrimaryButtonStyle.signal) : AnyButtonStyle(GhostButtonStyle()))
                            .disabled(!chat.canApply(s))
                    }
                }
            }
            .padding(Theme.Spacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(message.isSafety ? Theme.Palette.danger.opacity(0.08) : Theme.Palette.card,
                        in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.Palette.line))
        }
    }
}
