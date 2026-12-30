import SwiftData
import SwiftUI

/// Settings: appearance and colour theme, the coach (ChatGPT account, model, tone),
/// workout behaviour, About you and onboarding, Apple Health, and your data.
struct SettingsView: View {
    @Environment(ChatGPTAccount.self) private var account
    @Environment(HealthService.self) private var health
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query private var profiles: [Profile]
    @Query private var schedules: [Schedule]
    @Query private var gyms: [EquipmentProfile]
    @Query(filter: #Predicate<Restriction> { $0.clearedDate == nil }, sort: \Restriction.startDate) private var painBlocks: [Restriction]
    @AppStorage(AppFlags.exploringSample) private var exploringSample = false
    @AppStorage(AppFlags.redoingOnboarding) private var redoingOnboarding = false
    @AppStorage(AppTheme.storageKey) private var theme = AppTheme.monoLab.rawValue
    @AppStorage(Appearance.storageKey) private var appearance = Appearance.system.rawValue
    @AppStorage(CoachTone.storageKey) private var tone = CoachTone.direct.rawValue
    @AppStorage(WorkoutPrefs.keepAwakeKey) private var keepAwake = true
    @AppStorage(WorkoutPrefs.hapticsKey) private var haptics = true
    @AppStorage(WorkoutPrefs.restAlertKey) private var restAlert = true
    @AppStorage(CoachApplyMode.storageKey) private var applyMode = CoachApplyMode.askFirst.rawValue
    @AppStorage(AppClock.offsetKey) private var dayOffset = 0
    @State private var confirmErase = false
    @State private var exportURL: URL?
    /// Developer tools stay hidden until the version line is tapped five times (debug builds only).
    @AppStorage("settings.showDeveloper") private var showDeveloper = false
    @State private var versionTaps = 0

    var body: some View {
        NavigationStack {
            Form {
                coachSection
                youSection
                if !painBlocks.isEmpty { painSection }
                workoutSection
                appearanceSection
                healthSection
                dataSection
                #if DEBUG
                if showDeveloper { developerSection }
                #endif
                aboutSection
            }
            .scrollContentBackground(.hidden)
            .background(Theme.Palette.background)
            .confirmationDialog("Erase your training data?", isPresented: $confirmErase, titleVisibility: .visible) {
                Button("Erase training data", role: .destructive) { eraseData() }
            } message: {
                Text("Deletes your plan, routines, goal, About you, body weights, coach chat and every logged workout from this iPhone, then starts onboarding again. Apple Health is not touched. This can't be undone.")
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { Text("Settings").font(Theme.Typography.heading) }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.foregroundStyle(Theme.Palette.ink) }
            }
            .task {
                exportURL = TrainingExport.write(context: context)
                if account.isSignedIn && account.models.isEmpty { await account.loadModels() }
            }
        }
    }

    // MARK: Appearance

    private var appearanceSection: some View {
        Section {
            Picker("Mode", selection: $appearance) {
                ForEach(Appearance.allCases) { Text($0.label).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Theme.Palette.card)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: Theme.Spacing.s), GridItem(.flexible())],
                      spacing: Theme.Spacing.s) {
                ForEach(AppTheme.allCases) { t in
                    ThemeSwatchButton(theme: t, selected: t.rawValue == theme) { theme = t.rawValue }
                }
            }
            .padding(.vertical, Theme.Spacing.xs)
            .listRowBackground(Theme.Palette.card)
        } header: {
            header("App")
        } footer: {
            Text("System follows your iPhone's light and dark setting.").eyebrow()
        }
    }

    // MARK: Coach

    private var coachSection: some View {
        Section {
            Group {
                if account.isSignedIn {
                    LabeledContent("Signed in as", value: account.credentials?.email ?? account.credentials?.name ?? "ChatGPT account")
                    if !account.hasPlanUsage {
                        Text("This sign-in didn't grant use of your ChatGPT plan, so the coach can't answer. Sign out and sign in again, and allow plan usage.")
                            .font(Theme.Typography.caption)
                            .foregroundStyle(Theme.Palette.danger)
                    }
                    modelRow
                } else {
                    Button {
                        Task { await account.signIn() }
                    } label: {
                        HStack {
                            Label(account.state == .signingIn ? "Signing in…" : "Continue with ChatGPT",
                                  systemImage: "person.crop.circle.badge.checkmark")
                            Spacer()
                            if account.state == .signingIn { ProgressView() }
                        }
                    }
                    .foregroundStyle(Theme.Palette.signalText)
                    .disabled(account.state == .signingIn)
                }
                if let error = account.lastError {
                    Text(error).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.danger)
                }
                Picker("Coach tone", selection: $tone) {
                    ForEach(CoachTone.allCases) { Text($0.label).tag($0.rawValue) }
                }
                if let current = CoachTone(rawValue: tone) {
                    Text(current.blurb).eyebrow()
                }
                Picker("Apply coach changes", selection: $applyMode) {
                    ForEach(CoachApplyMode.allCases) { Text($0.label).tag($0.rawValue) }
                }
                if let mode = CoachApplyMode(rawValue: applyMode) {
                    Text(mode.blurb).eyebrow()
                }
                NavigationLink("What the coach remembers") { CoachMemoryView() }
                if account.isSignedIn {
                    Button("Sign out", role: .destructive) { Task { await account.signOut() } }
                }
            }
            .listRowBackground(Theme.Palette.card)
        } header: {
            header("Coach")
        } footer: {
            Text("The coach runs on your ChatGPT plan. Sign-in opens OpenAI in the browser; Fit.me never sees your password and keeps the connection in the iPhone Keychain. Each coach request sends today's workout, recent history, your goal, your About you profile and Apple Health summaries. Your name is never sent.")
                .eyebrow()
        }
    }

    @ViewBuilder
    private var modelRow: some View {
        if account.models.isEmpty {
            LabeledContent("Model") {
                Text(account.activeModel).font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute)
            }
            Button("Load available models") { Task { await account.loadModels() } }
        } else {
            Picker("Model", selection: Binding(
                get: { account.activeModel },
                set: { account.selectedModel = $0 }
            )) {
                ForEach(account.models) { model in
                    Text(Self.modelLabel(model)).tag(model.slug)
                }
            }
        }
    }

    // MARK: Workout

    private var workoutSection: some View {
        Section {
            Group {
                Toggle("Keep screen on during workouts", isOn: $keepAwake)
                Toggle("Haptic tap when you log a set", isOn: $haptics)
                Toggle("Alert when rest ends", isOn: $restAlert)
                if restAlert {
                    Button("Try the rest alert") { RestAlert.shared.play() }
                    if RestAlert.shared.isBlocked {
                        Button("Notifications are off. Turn them on") { openNotificationSettings() }
                            .foregroundStyle(Theme.Palette.danger)
                    }
                }
            }
            .tint(Theme.Palette.signal)
            .listRowBackground(Theme.Palette.card)
        } header: {
            header("Workouts")
        } footer: {
            Text("When rest ends you get a notification with a chime, with Fit.me open or closed, and three buzzes while it is open. A Focus can hold the notification back.").eyebrow()
        }
        .task { await RestAlert.shared.refreshPermission() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { await RestAlert.shared.refreshPermission() }
        }
    }

    // MARK: You

    private var youSection: some View {
        Section {
            Group {
                if let profile = profiles.first {
                    NavigationLink {
                        AboutYouEditor(profile: profile)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("About you")
                            Text(profile.aboutYou).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                                .lineLimit(2)
                        }
                    }
                }
                if let s = schedules.first {
                    LabeledContent("Gym days", value: s.dayNames)
                    LabeledContent("Workout length", value: "\(s.sessionLengthMin) min")
                }
                if let gym = gyms.first {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Equipment")
                        Text(EquipmentLabel.summary(EquipmentLabel.order.filter(gym.equipment.contains)))
                            .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                    }
                }
                if exploringSample {
                    Button("Start onboarding") {
                        exploringSample = false
                        dismiss()
                    }
                    .foregroundStyle(Theme.Palette.signalText)
                } else {
                    Button("Change your onboarding answers") { redoOnboarding() }
                        .foregroundStyle(Theme.Palette.ink)
                }
            }
            .listRowBackground(Theme.Palette.card)
        } header: {
            header("You")
        } footer: {
            Text(exploringSample
                 ? "You're looking around with a sample user. Onboarding replaces it with your own plan."
                 : "About you is what the coach remembers about you, and it goes with every coach request.")
                .eyebrow()
        }
    }

    // MARK: Pain

    /// Exercises stopped for pain: the coach doesn't plan or load them until they are cleared.
    private var painSection: some View {
        Section {
            ForEach(painBlocks) { block in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Journal(context: context).exercise(key: block.exerciseKey)?.name ?? block.exerciseKey)
                        Text("Since \(block.startDate.formatted(.dateTime.day().month(.abbreviated)))")
                            .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                    }
                    Spacer()
                    Button("Clear") {
                        Journal(context: context).clearPain(block)
                        try? context.save()
                    }
                    .foregroundStyle(Theme.Palette.signalText)
                }
                .listRowBackground(Theme.Palette.card)
            }
        } header: {
            header("Paused for pain")
        } footer: {
            Text("The coach leaves these out. Clear one when it no longer hurts.").eyebrow()
        }
    }

    // MARK: Apple Health

    private var healthSection: some View {
        Section {
            Group {
                switch health.state {
                case .unavailable:
                    LabeledContent("Status", value: "Not available on this device")
                case .notAsked:
                    Button("Connect Apple Health") { Task { await health.requestAccess() } }
                        .foregroundStyle(Theme.Palette.signalText)
                case .asked:
                    LabeledContent("Status", value: "Connected")
                    Text("To change what Fit.me can read, open the Health app → Sharing → Apps → Fit.me.").eyebrow()
                case .failed(let message):
                    Text(message).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.danger)
                    Button("Try again") { Task { await health.requestAccess() } }
                }
            }
            .listRowBackground(Theme.Palette.card)
        } header: {
            header("Apple Health")
        } footer: {
            Text("Sleep, heart rate and other workouts help the coach judge recovery. Health data stays on your iPhone apart from the summaries sent with coach requests.")
                .eyebrow()
        }
    }

    // MARK: Data

    private var dataSection: some View {
        Section {
            Group {
                if let url = exportURL {
                    ShareLink(item: url) { Label("Export workouts (CSV)", systemImage: "square.and.arrow.up") }
                }
                NavigationLink { HistoryImportView() } label: {
                    Label("Import training history", systemImage: "square.and.arrow.down")
                }
                Button("Erase training data", role: .destructive) { confirmErase = true }
            }
            .listRowBackground(Theme.Palette.card)
        } header: {
            header("Your data")
        } footer: {
            Text("Your journal lives on this iPhone. The export has one row per set.").eyebrow()
        }
    }

    /// The model's name, marked once the tool-support probe has checked it.
    private static func modelLabel(_ model: ChatGPTModel) -> String {
        switch ToolSupportProbe.cached(for: model.slug) {
        case .supported: "\(model.displayName) · tools"
        case .unsupported: "\(model.displayName) · can't run the coach"
        case .unknown: model.displayName
        }
    }

    // MARK: Developer

    #if DEBUG
    private var developerSection: some View {
        Section {
            Group {
                Stepper(value: $dayOffset, in: 0...60) {
                    LabeledContent("Pretend today is", value: dayOffset == 0 ? "today" : "+\(dayOffset) day\(dayOffset == 1 ? "" : "s")")
                }
            }
            .listRowBackground(Theme.Palette.card)
        } header: {
            header("Developer")
        } footer: {
            Text("Pretend today moves the app's date forward, to see a week end and the weekly review.").eyebrow()
        }
    }
    #endif

    // MARK: About

    private var aboutSection: some View {
        Section {
            LabeledContent("Version") {
                Text(Self.version).font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.mute)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                #if DEBUG
                versionTaps += 1
                if versionTaps >= 5 { showDeveloper.toggle(); versionTaps = 0 }
                #endif
            }
            .listRowBackground(Theme.Palette.card)
        } header: {
            header("About")
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "–"
        let b = info?["CFBundleVersion"] as? String ?? "–"
        return "\(v) (\(b))"
    }

    private func header(_ text: String) -> some View {
        Text(text).overline()
    }

    // MARK: Actions

    /// Shows the onboarding questions again, filled in. History and the plan stay.
    private func redoOnboarding() {
        redoingOnboarding = true
        dismiss()
    }

    private func eraseData() {
        Journal(context: context).eraseTrainingData()
        if let exportURL { try? FileManager.default.removeItem(at: exportURL) }
        exploringSample = false
        dismiss()
    }
}

/// Workout preferences from Settings.
enum WorkoutPrefs {
    static let keepAwakeKey = "workout.keepScreenOn"
    static let hapticsKey = "workout.haptics"
    static let restAlertKey = "workout.restAlert"
}

/// One theme in the picker: its paper, ink and signal colours, and its name.
struct ThemeSwatchButton: View {
    let theme: AppTheme
    let selected: Bool
    let action: () -> Void

    var body: some View {
        let sw = theme.swatch
        Button(action: action) {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                HStack(spacing: 0) {
                    Rectangle().fill(Color(light: sw.background.0, dark: sw.background.1))
                    Rectangle().fill(Color(light: sw.ink.0, dark: sw.ink.1))
                    Rectangle().fill(Color(light: sw.signal.0, dark: sw.signal.1))
                }
                .frame(height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.Palette.line))
                HStack {
                    Text(theme.name).font(Theme.Typography.bodyStrong).foregroundStyle(Theme.Palette.ink)
                    Spacer()
                    if selected { Image(systemName: "checkmark").foregroundStyle(Theme.Palette.ink) }
                }
                Text(theme.blurb).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                    .lineLimit(2, reservesSpace: true)
            }
            .padding(Theme.Spacing.s)
            .background(Theme.Palette.background, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control)
                .strokeBorder(selected ? Theme.Palette.ink : Theme.Palette.line, lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(theme.name) theme")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Writes every logged set to a CSV file for sharing.
@MainActor
enum TrainingExport {
    /// The day of a workout as the user saw it, in the phone's time zone (the ISO style alone uses UTC,
    /// which puts midnight in India on the day before).
    static func day(_ date: Date, timeZone: TimeZone = .current) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day())
    }

    static func write(context: ModelContext) -> URL? {
        let sessions = (try? context.fetch(FetchDescriptor<Session>(sortBy: [SortDescriptor(\.date)]))) ?? []
        var lines = ["date,session,block,exercise,set,type,status,load_kg,reps,reps_in_reserve,seconds,distance_km"]
        for s in sessions where s.kind == .gym && !s.isHidden {
            for entry in s.orderedEntries {
                for set in entry.orderedSets {
                    let done = set.status == .done
                    lines.append([
                        day(s.date), csv(s.title), entry.block.rawValue, csv(entry.exerciseName), set.label,
                        set.setType == .working ? "working" : "warm-up", set.status.rawValue,
                        done ? Load.number(set.actualLoadKg ?? 0) : Load.number(set.targetLoadKg),
                        done ? "\(set.actualReps ?? 0)" : "\(set.targetReps)",
                        set.repsInReserve.map(String.init) ?? "",
                        set.isTimed ? "\(done ? set.actualSeconds ?? 0 : set.targetSeconds)" : "",
                        set.actualDistanceKm.map(Load.number) ?? "",
                    ].joined(separator: ","))
                }
            }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fitme-workouts.csv")
        do {
            try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    private static func csv(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

/// Edit the About you profile. Each save is a change record.
struct AboutYouEditor: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let profile: Profile
    @State private var text = ""

    var body: some View {
        Form {
            Section {
                TextField("About you", text: $text, axis: .vertical)
                    .lineLimit(5...20)
            } footer: {
                Text("Written by the coach in onboarding. Correct anything, or tell the coach and it will offer an update.")
            }
        }
        .navigationTitle("About you")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    Journal(context: context).updateAboutYou(text)
                    try? context.save()
                    dismiss()
                }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .onAppear { text = profile.aboutYou }
    }
}
