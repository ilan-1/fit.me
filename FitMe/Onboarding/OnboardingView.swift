import SwiftData
import SwiftUI

/// First run: the welcome screen (sign in with ChatGPT or skip), seven short questions, then a
/// choice of how to get the first week: with the coach, by hand, or later from Home. Shown until
/// onboarding has been finished once, and again from Settings to change the answers.
struct OnboardingView: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatGPTAccount.self) private var account
    @Environment(AppChrome.self) private var chrome
    @AppStorage(AppFlags.exploringSample) private var exploringSample = false
    @AppStorage(AppFlags.redoingOnboarding) private var redoing = false

    private enum Stage { case welcome, questions, finish }

    @State private var stage: Stage = .welcome
    @State private var answers = OnboardingAnswers()
    /// What the last finished onboarding saved.
    @State private var previous: OnboardingAnswers?
    /// What the questions were filled in with when changing answers later.
    @State private var shown: OnboardingAnswers?
    @State private var record: OnboardingRecord?

    var body: some View {
        Group {
            switch stage {
            case .welcome:
                WelcomeView(onSkip: { withAnimation { stage = .questions } }, onSample: exploreSample)
            case .questions:
                OnboardingQuestionsView(answers: $answers, onBackFromFirst: backFromFirst,
                                        onDone: { withAnimation { stage = .finish } })
            case .finish:
                OnboardingFinishView(answers: answers, onBack: { withAnimation { stage = .questions } }, onChoose: finish)
            }
        }
        .background(Theme.Palette.background.ignoresSafeArea())
        .onAppear(perform: load)
        .onChange(of: answers) { save() }
        .onChange(of: account.isSignedIn) { _, signedIn in
            if signedIn, stage == .welcome { withAnimation { stage = .questions } }
        }
    }

    /// Back from the first question: to the welcome screen, or out again when changing answers from Settings.
    private func backFromFirst() {
        if redoing {
            if let record { context.delete(record) }
            try? context.save()
            redoing = false
        } else {
            withAnimation { stage = .welcome }
        }
    }

    // MARK: Saving

    private func load() {
        guard record == nil else { return }
        let all = (try? context.fetch(FetchDescriptor<OnboardingRecord>(sortBy: [SortDescriptor(\.startedAt, order: .reverse)]))) ?? []
        let lastDone = all.first { $0.completedAt != nil && $0.answersData != nil }
        previous = lastDone?.answers
        if let open = all.first(where: { $0.completedAt == nil }) {
            record = open
        } else {
            let r = OnboardingRecord(startedAt: .now)
            context.insert(r)
            record = r
        }
        var a = record?.answers ?? OnboardingAnswers()
        if let profile = try? context.fetch(FetchDescriptor<Profile>()).first, !profile.isSample {
            // Changing answers: always from what the app knows now, never from a half-finished earlier
            // try, whose values can be out of date.
            a = OnboardingAnswers.current(profile: profile, schedule: Journal(context: context).schedule(), last: previous)
            shown = a
        } else if record?.answersData == nil, let previous {
            a = previous
            a.step = 0
        }
        answers = a
        // Signed in already, or halfway through: straight to the questions.
        if account.isSignedIn || a.step > 0 || previous != nil || shown != nil { stage = .questions }
    }

    private func save() {
        record?.answers = answers
        try? context.save()
    }

    // MARK: Finishing

    enum Choice { case planWithCoach, buildMyself, home }

    private func finish(_ choice: Choice) {
        guard let record else { return }
        let journal = Journal(context: context)
        if redoing, let shown, answers.sameAnswers(as: shown) {
            // Nothing changed: the last finished onboarding stands.
            context.delete(record)
        } else {
            journal.applyOnboarding(answers, previous: previous, shown: shown)
            record.answers = answers
            record.completedAt = journal.now()
        }
        exploringSample = false
        redoing = false
        try? context.save()
        switch choice {
        case .planWithCoach:
            chrome.tab = .coach
            chrome.coachRequest = CoachRequest(text: CoachRequest.setGoals, mode: .chat)
        case .buildMyself:
            chrome.tab = .plan
        case .home:
            chrome.tab = .home
        }
    }

    private func exploreSample() {
        SampleData.seedIfNeeded(context)
        exploringSample = true
    }
}

enum AppFlags {
    /// The user chose to look around with the sample user instead of doing onboarding.
    static let exploringSample = "onboarding.exploringSample"
    /// Settings > Change your answers: onboarding shows again over a finished one.
    static let redoingOnboarding = "onboarding.redoing"
}

/// The fit.me wordmark: "fit.me" with the full stop in the signal colour.
struct FitMeWordmark: View {
    var size: CGFloat = 56
    var ink: Color = Theme.Palette.ink

    var body: some View {
        (Text("fit").foregroundStyle(ink) + Text(".").foregroundStyle(Theme.Palette.signal) + Text("me").foregroundStyle(ink))
            .font(.custom(Theme.FontName.display, size: size))
            .accessibilityLabel("fit.me")
    }
}

// MARK: - Welcome

struct WelcomeView: View {
    @Environment(ChatGPTAccount.self) private var account
    let onSkip: () -> Void
    let onSample: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: Theme.Spacing.m) {
                FitMeWordmark(size: 72)
                Text("Your AI gym coach")
                    .font(Theme.Typography.heading)
                    .foregroundStyle(Theme.Palette.mute)
            }
            Spacer()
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
                Button("Skip for now", action: onSkip)
                    .buttonStyle(GhostButtonStyle())
                if let error = account.lastError {
                    Text(error).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.danger)
                        .multilineTextAlignment(.center)
                }
                Text("The coach runs on your ChatGPT plan. You can sign in later from the Coach tab.")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Palette.mute)
                    .multilineTextAlignment(.center)
                Button("Just looking? Explore with a sample user", action: onSample)
                    .font(Theme.Typography.caption.weight(.semibold))
                    .foregroundStyle(Theme.Palette.ink)
                    .underline()
                    .frame(minHeight: Theme.minTap)
            }
            .padding(.horizontal, Theme.Spacing.xxl)
            .padding(.bottom, Theme.Spacing.s)
        }
    }
}

// MARK: - Questions

struct OnboardingQuestionsView: View {
    @Binding var answers: OnboardingAnswers
    let onBackFromFirst: () -> Void
    let onDone: () -> Void
    @FocusState private var nameFocused: Bool

    private var question: OnboardingQuestion {
        OnboardingQuestion(rawValue: min(max(answers.step, 0), OnboardingQuestion.allCases.count - 1)) ?? .name
    }
    private var count: Int { OnboardingQuestion.allCases.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                Text(question.title)
                    .font(Theme.Typography.title)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = question.detail {
                    Text(detail).font(Theme.Typography.body).foregroundStyle(Theme.Palette.mute)
                }
            }
            .padding(.top, Theme.Spacing.xxl)
            .padding(.bottom, Theme.Spacing.xxl)

            ScrollView {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)

            Button(question == OnboardingQuestion.allCases.last ? "Finish" : "Continue", action: next)
                .buttonStyle(PrimaryButtonStyle.signal)
                .disabled(!question.isAnswered(answers))
                .opacity(question.isAnswered(answers) ? 1 : 0.4)
                .padding(.bottom, Theme.Spacing.s)
        }
        .padding(.horizontal, Theme.Spacing.xxl)
        .contentShape(Rectangle())
        .onTapGesture { nameFocused = false }
        .id(question)
        .transition(.asymmetric(insertion: .move(edge: .trailing), removal: .opacity))
        .onAppear { if question == .name && answers.trimmedName.isEmpty { nameFocused = true } }
    }

    private var header: some View {
        HStack(spacing: Theme.Spacing.m) {
            Button(action: back) {
                Image(systemName: "chevron.left").font(.body.weight(.semibold))
                    .frame(width: Theme.minTap, height: Theme.minTap, alignment: .leading)
            }
            .foregroundStyle(Theme.Palette.ink)
            .accessibilityLabel("Back")
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.Palette.sunken)
                    Capsule().fill(Theme.Palette.signal)
                        .frame(width: geo.size.width * CGFloat(question.rawValue + 1) / CGFloat(count))
                }
            }
            .frame(height: 4)
            Text("\(question.rawValue + 1)/\(count)")
                .font(Theme.Typography.dataSmall)
                .foregroundStyle(Theme.Palette.mute)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch question {
        case .name:
            TextField("First name", text: $answers.name)
                .font(Theme.Typography.title)
                .textContentType(.givenName)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.next)
                .focused($nameFocused)
                .onSubmit { if question.isAnswered(answers) { next() } }
                .padding(.vertical, Theme.Spacing.m)
                .overlay(alignment: .bottom) { Rectangle().fill(Theme.Palette.line).frame(height: 1) }
        case .gender:
            options(Gender.allCases, selected: answers.gender, label: \.label, detail: { _ in nil }) { answers.gender = $0 }
        case .height:
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                HStack(spacing: Theme.Spacing.m) {
                    NumberStepper(value: $answers.heightFeet, range: 4...7, unit: "ft")
                    NumberStepper(value: $answers.heightInches, range: 0...11, unit: "in")
                }
                Text("\(Int(answers.heightCm.rounded())) cm")
                    .font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute)
            }
        case .weight:
            WeightStepper(kg: $answers.weightKg)
        case .experience:
            options(TrainingExperience.allCases, selected: answers.experience, label: \.label, detail: { $0.detail }) { answers.experience = $0 }
        case .days:
            HStack(spacing: Theme.Spacing.s) {
                ForEach(2...6, id: \.self) { n in
                    let on = answers.daysPerWeek == n
                    Button { answers.daysPerWeek = n } label: {
                        Text("\(n)")
                            .font(Theme.Typography.dataLarge)
                            .frame(maxWidth: .infinity, minHeight: 64)
                            .foregroundStyle(on ? Theme.Palette.onAccent : Theme.Palette.ink)
                            .background(on ? Theme.Palette.accent : Theme.Palette.card,
                                        in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                                .strokeBorder(on ? .clear : Theme.Palette.line))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
    }

    /// One row per choice; picking one moves on.
    private func options<T: Hashable>(_ items: [T], selected: T?, label: KeyPath<T, String>, detail: @escaping (T) -> String?,
                                      pick: @escaping (T) -> Void) -> some View {
        VStack(spacing: Theme.Spacing.s) {
            ForEach(items, id: \.self) { item in
                let on = item == selected
                Button {
                    pick(item)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { if question != OnboardingQuestion.allCases.last { next() } }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item[keyPath: label]).font(Theme.Typography.bodyStrong)
                            if let d = detail(item) {
                                Text(d).font(Theme.Typography.caption)
                                    .foregroundStyle(on ? Theme.Palette.onAccent.opacity(0.75) : Theme.Palette.mute)
                            }
                        }
                        Spacer()
                        if on { Image(systemName: "checkmark").font(.body.weight(.semibold)) }
                    }
                    .padding(.horizontal, Theme.Spacing.l)
                    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                    .foregroundStyle(on ? Theme.Palette.onAccent : Theme.Palette.ink)
                    .background(on ? Theme.Palette.accent : Theme.Palette.card,
                                in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                        .strokeBorder(on ? .clear : Theme.Palette.line))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }

    private func next() {
        guard question.isAnswered(answers) else { return }
        nameFocused = false
        if question.rawValue + 1 < count {
            withAnimation(.easeOut(duration: 0.2)) { answers.step = question.rawValue + 1 }
        } else {
            onDone()
        }
    }

    private func back() {
        nameFocused = false
        if question.rawValue == 0 {
            onBackFromFirst()
        } else {
            withAnimation(.easeOut(duration: 0.2)) { answers.step = question.rawValue - 1 }
        }
    }
}

/// A big number with minus and plus buttons.
struct NumberStepper: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    let unit: String

    var body: some View {
        HStack(spacing: 0) {
            stepButton("minus", enabled: value > range.lowerBound) { value -= 1 }
            Spacer(minLength: 0)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(value)").font(Theme.Typography.dataLarge).monospacedDigit()
                Text(unit).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
            }
            Spacer(minLength: 0)
            stepButton("plus", enabled: value < range.upperBound) { value += 1 }
        }
        .padding(Theme.Spacing.s)
        .background(Theme.Palette.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.Palette.line))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(value) \(unit)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: if value < range.upperBound { value += 1 }
            case .decrement: if value > range.lowerBound { value -= 1 }
            @unknown default: break
            }
        }
    }
}

/// Body weight in kg: steps of 0.5 kg, hold to repeat.
struct WeightStepper: View {
    @Binding var kg: Double
    private let range = 30.0...250.0

    var body: some View {
        HStack(spacing: 0) {
            stepButton("minus", enabled: kg > range.lowerBound) { kg = max(range.lowerBound, kg - 0.5) }
            Spacer(minLength: 0)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(Load.number(kg)).font(Theme.Typography.dataHero).monospacedDigit()
                Text("kg").font(Theme.Typography.heading).foregroundStyle(Theme.Palette.mute)
            }
            Spacer(minLength: 0)
            stepButton("plus", enabled: kg < range.upperBound) { kg = min(range.upperBound, kg + 0.5) }
        }
        .padding(Theme.Spacing.m)
        .background(Theme.Palette.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.Palette.line))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(Load.number(kg)) kilograms")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: kg = min(range.upperBound, kg + 0.5)
            case .decrement: kg = max(range.lowerBound, kg - 0.5)
            @unknown default: break
            }
        }
    }
}

private func stepButton(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Image(systemName: symbol)
            .font(.title3.weight(.semibold))
            .frame(width: 52, height: 52)
            .background(Theme.Palette.sunken, in: Circle())
    }
    .buttonStyle(.plain)
    .buttonRepeatBehavior(.enabled)
    .foregroundStyle(Theme.Palette.ink)
    .disabled(!enabled)
    .opacity(enabled ? 1 : 0.35)
}

// MARK: - Finish

struct OnboardingFinishView: View {
    @Environment(ChatGPTAccount.self) private var account
    @Environment(HealthService.self) private var health
    let answers: OnboardingAnswers
    let onBack: () -> Void
    let onChoose: (OnboardingView.Choice) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onBack) {
                Image(systemName: "chevron.left").font(.body.weight(.semibold))
                    .frame(width: Theme.minTap, height: Theme.minTap, alignment: .leading)
            }
            .foregroundStyle(Theme.Palette.ink)
            .accessibilityLabel("Back")

            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                Text(answers.trimmedName.isEmpty ? "You're set" : "You're set, \(answers.trimmedName)")
                    .font(Theme.Typography.title)
                Text(summary).font(Theme.Typography.body).foregroundStyle(Theme.Palette.mute)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, Theme.Spacing.xxl)

            if health.state == .notAsked {
                Button {
                    Task { await health.requestAccess() }
                } label: {
                    HStack(spacing: Theme.Spacing.m) {
                        Image(systemName: "heart.fill").foregroundStyle(Theme.Palette.signal)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Connect Apple Health").font(Theme.Typography.bodyStrong)
                            Text("Optional. Sleep and heart data help the coach judge recovery.")
                                .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(Theme.Palette.mute)
                    }
                    .card()
                }
                .buttonStyle(.plain)
                .padding(.top, Theme.Spacing.xl)
            }

            Spacer()

            Text("Next").overline().padding(.bottom, Theme.Spacing.s)
            VStack(spacing: Theme.Spacing.m) {
                if account.isSignedIn {
                    Button { onChoose(.planWithCoach) } label: {
                        Label("Set my goal with the coach", systemImage: "sparkles")
                    }
                    .buttonStyle(PrimaryButtonStyle.signal)
                } else {
                    Button {
                        Task { await account.signIn() }
                    } label: {
                        HStack(spacing: Theme.Spacing.s) {
                            if account.state == .signingIn { ProgressView().tint(Theme.Palette.onSignal) }
                            Text(account.state == .signingIn ? "Signing in…" : "Sign in to set goals with the coach")
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle.signal)
                    .disabled(account.state == .signingIn)
                }
                Button("Build it myself") { onChoose(.buildMyself) }
                    .buttonStyle(GhostButtonStyle())
                Button("Go to Home") { onChoose(.home) }
                    .font(Theme.Typography.bodyStrong)
                    .foregroundStyle(Theme.Palette.ink)
                    .frame(minHeight: Theme.minTap)
            }
            .padding(.bottom, Theme.Spacing.s)
        }
        .padding(.horizontal, Theme.Spacing.xxl)
    }

    private var summary: String {
        "\(answers.daysPerWeek) gym days a week. Talk with the coach to set your goal and plan your week, or build workouts yourself."
    }
}
