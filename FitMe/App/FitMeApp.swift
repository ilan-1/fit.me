import SwiftData
import SwiftUI

@main
struct FitMeApp: App {
    let container: ModelContainer
    @State private var health = HealthService()
    @State private var chatGPT = ChatGPTAccount()

    init() {
        Theme.registerFonts()
        let schema = Schema(JournalSchema.models)
        do {
            container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema))
        } catch {
            fatalError("Could not open the journal: \(error)")
        }
        // The catalog the coach plans from. New exercises are added on update; the user's data starts with onboarding.
        ExerciseCatalog.ensure(in: container.mainContext)
        try? container.mainContext.save()
    }

    var body: some Scene {
        WindowGroup {
            ThemedRoot()
                .environment(health)
                .environment(chatGPT)
        }
        .modelContainer(container)
    }
}

/// Applies the appearance and colour theme from Settings. Settings is presented here, above the
/// themed content, so changing the theme redraws the app without closing Settings.
struct ThemedRoot: View {
    @AppStorage(AppTheme.storageKey) private var theme = AppTheme.monoLab.rawValue
    @AppStorage(Appearance.storageKey) private var appearance = Appearance.system.rawValue
    @State private var chrome = AppChrome()

    var body: some View {
        RootView()
            .id(theme)
            .sheet(isPresented: $chrome.showSettings) { SettingsView() }
            .environment(chrome)
            .tint(Theme.Palette.ink)
            .preferredColorScheme(Appearance(rawValue: appearance)?.colorScheme)
    }
}

/// App-wide presentation state shared by screens.
@MainActor
@Observable
final class AppChrome {
    var showSettings = false
    var tab: MainTab = .today
    /// A message for the coach to send when the Coach tab opens (the weekly review button).
    var coachRequest: CoachRequest?
}

enum MainTab: Hashable { case today, plan, coach, progress }

struct CoachRequest: Equatable {
    var id = UUID()
    var text: String
    var mode: CoachAgentPrompt.Mode
}

/// Onboarding until it has been accepted once (or the user chose the sample user), then the tabs.
struct RootView: View {
    @Query(filter: #Predicate<OnboardingRecord> { $0.completedAt != nil }) private var completed: [OnboardingRecord]
    @AppStorage(AppFlags.exploringSample) private var exploringSample = false

    var body: some View {
        if completed.isEmpty && !exploringSample {
            OnboardingView()
        } else {
            MainTabs()
        }
    }
}

struct MainTabs: View {
    @Environment(AppChrome.self) private var chrome

    var body: some View {
        @Bindable var chrome = chrome
        TabView(selection: $chrome.tab) {
            TodayView()
                .tabItem { Label("Today", systemImage: "sun.max") }
                .tag(MainTab.today)
            PlanView()
                .tabItem { Label("Plan", systemImage: "calendar") }
                .tag(MainTab.plan)
            CoachTabView()
                .tabItem { Label("Coach", systemImage: "bubble.left.and.text.bubble.right") }
                .tag(MainTab.coach)
            ProgressScreen()
                .tabItem { Label("Progress", systemImage: "chart.line.uptrend.xyaxis") }
                .tag(MainTab.progress)
        }
    }
}
