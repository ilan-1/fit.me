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
                    connecting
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
        HStack(alignment: .center, spacing: Theme.Spacing.m) {
            CoachAvatar(size: 36)
            VStack(alignment: .leading, spacing: 0) {
                Text("Coach").font(Theme.Typography.heading)
                Text(subtitle).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
            }
            Spacer()
            if let chat, !chat.messages.isEmpty {
                Button { confirmClear = true } label: { Image(systemName: "square.and.pencil").font(.title3) }
                    .frame(width: Theme.minTap, height: Theme.minTap)
                    .foregroundStyle(Theme.Palette.ink)
                    .accessibilityLabel("New conversation")
            }
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.top, Theme.Spacing.s)
        .padding(.bottom, Theme.Spacing.s)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.Palette.line).frame(height: 1) }
    }

    private var subtitle: String {
        if !account.isSignedIn { return "Not connected" }
        if let chat, chat.isWaiting { return chat.activity ?? "Thinking…" }
        return "Knows your plan, history and recovery"
    }

    /// Signed out: what the coach does, the sign-in, and what works without it.
    private var signedOut: some View {
        VStack(spacing: Theme.Spacing.l) {
            Spacer()
            CoachAvatar(size: 64)
            VStack(spacing: Theme.Spacing.s) {
                Text("Log in for coach").font(Theme.Typography.title)
                Text("Your coach plans your weeks, adjusts sets while you train and answers questions. It runs on your ChatGPT plan.")
                    .font(Theme.Typography.body).foregroundStyle(Theme.Palette.mute)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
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
                Text(error).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.danger).multilineTextAlignment(.center)
            }
            Spacer()
            Text("Without the coach you can still log workouts, build your own plan and follow your progress.")
                .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                .multilineTextAlignment(.center)
        }
        .padding(Theme.Spacing.xxl)
    }

    /// Signed in, while the app checks which coach the model can run.
    private var connecting: some View {
        VStack(spacing: Theme.Spacing.m) {
            CoachAvatar(size: 48)
            HStack(spacing: Theme.Spacing.s) {
                ProgressView()
                Text("Connecting to your coach…").eyebrow()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func conversation(_ chat: any CoachTabModel) -> some View {
        let lastUser = chat.messages.last { $0.role == .user }?.id
        let streamingID = chat.isWaiting ? chat.messages.last.flatMap { $0.role == .coach ? $0.id : nil } : nil
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.Spacing.l) {
                    if chat.messages.isEmpty { starters(chat) }
                    ForEach(chat.messages) { message in
                        CoachChatBubble(message: message, chat: chat, isStreaming: message.id == streamingID)
                        if message.id == lastUser {
                            CoachSteps(steps: chat.steps, working: chat.isWaiting && streamingID == nil,
                                       current: chat.activity)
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
            // A tap anywhere on the conversation closes the keyboard; buttons still get their taps.
            .simultaneousGesture(TapGesture().onEnded { typing = false })
            .onChange(of: chat.messages.count) { scrollDown(proxy) }
            .onChange(of: chat.isWaiting) { scrollDown(proxy) }
            .onChange(of: chat.steps.count) { scrollDown(proxy) }
            .onChange(of: chat.messages.last?.text) { scrollDown(proxy) }
            .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    private func starters(_ chat: any CoachTabModel) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack(alignment: .top, spacing: Theme.Spacing.m) {
                CoachAvatar(size: 28)
                Text(chat.intro).foregroundStyle(Theme.Palette.ink).fixedSize(horizontal: false, vertical: true)
            }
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

/// One message. The user's in a grey bubble on the right; the coach's as plain text under its
/// mark, with a cursor while it streams, then any proposal cards and suggestions.
struct CoachChatBubble: View {
    let message: CoachChatMessage
    let chat: any CoachTabModel
    var isStreaming = false

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 56)
                Text(message.text)
                    .foregroundStyle(Theme.Palette.ink)
                    .padding(.horizontal, Theme.Spacing.m)
                    .padding(.vertical, 10)
                    .background(Theme.Palette.sunken, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .textSelection(.enabled)
            }
        case .coach:
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                if message.isSafety {
                    Text(message.text)
                        .font(Theme.Typography.bodyStrong)
                        .foregroundStyle(Theme.Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(Theme.Spacing.m)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.Palette.danger.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                } else {
                    (Self.rich(message.text) + Text(isStreaming ? " ▍" : "").foregroundStyle(Theme.Palette.signal))
                        .font(Theme.Typography.body)
                        .foregroundStyle(Theme.Palette.ink)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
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
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Bold, italics and links from the coach's text; anything else stays as written.
    static func rich(_ text: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let a = try? AttributedString(markdown: text, options: options) { return Text(a) }
        return Text(text)
    }
}

/// What the coach is doing in this turn, line by line, then folded into one line you can open.
struct CoachSteps: View {
    let steps: [String]
    /// The coach is still working and hasn't started writing.
    let working: Bool
    let current: String?
    @State private var open = false

    var body: some View {
        if working {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                    line(step, done: i < steps.count - 1 || current == nil)
                }
                if steps.isEmpty || current == nil {
                    HStack(spacing: Theme.Spacing.s) {
                        ProgressView().controlSize(.small)
                        Text("Thinking…").font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                    }
                }
            }
            .transition(.opacity)
        } else if !steps.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Button { withAnimation(.easeOut(duration: 0.2)) { open.toggle() } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "checklist").font(.caption)
                        Text(steps.count == 1 ? "1 step" : "\(steps.count) steps").font(Theme.Typography.caption)
                        Image(systemName: open ? "chevron.up" : "chevron.down").font(.caption2)
                    }
                    .foregroundStyle(Theme.Palette.mute)
                }
                .buttonStyle(.plain)
                if open { ForEach(Array(steps.enumerated()), id: \.offset) { _, step in line(step, done: true) } }
            }
        }
    }

    private func line(_ text: String, done: Bool) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            if done {
                Image(systemName: "checkmark").font(.caption2.weight(.bold)).foregroundStyle(Theme.Palette.mute)
                    .frame(width: 18)
            } else {
                ProgressView().controlSize(.small).frame(width: 18)
            }
            Text(text).font(Theme.Typography.caption).foregroundStyle(done ? Theme.Palette.mute : Theme.Palette.ink)
        }
    }
}
