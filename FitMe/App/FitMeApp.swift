import SwiftData
import SwiftUI

@main
struct FitMeApp: App {
    let container: ModelContainer
    @State private var health = HealthService()
    @State private var chatGPT = ChatGPTAccount()

    init() {
        Theme.registerFonts()
        RestAlert.shared.register()
        let schema = Schema(JournalSchema.models)
        do {
            container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema))
        } catch {
            fatalError("Could not open the journal: \(error)")
        }
        // The catalog the coach plans from. New exercises are added on update; the user's data starts with onboarding.
        ExerciseCatalog.ensure(in: container.mainContext)
        Journal(context: container.mainContext).tidyStoredData()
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
    var tab: MainTab = .home
    /// A message for the coach to send when the Coach tab opens (the weekly review button).
    var coachRequest: CoachRequest?
    /// A day tapped on Home's calendar, for Plan to show.
    var planDate: Date?
}

enum MainTab: Hashable { case home, coach, plan, progress }

struct CoachRequest: Equatable {
    var id = UUID()
    var text: String
    var mode: CoachAgentPrompt.Mode

    /// Opens the goal conversation: the coach asks what the user wants, then sets the goal.
    static let setGoals = "Help me set my goal."

    /// Asks for a new plan for the days left after missed workouts.
    static func replan(_ missed: [Session]) -> String {
        "I missed " + missed.map { "\($0.title) on \($0.date.formatted(.dateTime.weekday(.wide)))" }.formatted(.list(type: .and))
            + ". Re-plan the rest of my week."
    }
}

/// Onboarding until it has been finished once (or the user chose the sample user), then the tabs.
struct RootView: View {
    @Query(filter: #Predicate<OnboardingRecord> { $0.completedAt != nil }) private var completed: [OnboardingRecord]
    @AppStorage(AppFlags.exploringSample) private var exploringSample = false
    @AppStorage(AppFlags.redoingOnboarding) private var redoing = false

    var body: some View {
        if (completed.isEmpty && !exploringSample) || redoing {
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
            HomeView()
                .tabItem { tabLabel("Home", .home) }
                .tag(MainTab.home)
            CoachTabView()
                .tabItem { tabLabel("Coach", .coach) }
                .tag(MainTab.coach)
            PlanView()
                .tabItem { tabLabel("Plan", .plan) }
                .tag(MainTab.plan)
            ProgressScreen()
                .tabItem { tabLabel("Progress", .progress) }
                .tag(MainTab.progress)
        }
    }

    /// The tab's own rounded icon, with a light fill when selected.
    private func tabLabel(_ title: String, _ tab: MainTab) -> some View {
        let name = "Tab" + title + (chrome.tab == tab ? "On" : "")
        return Label { Text(title) } icon: { Image(name).renderingMode(.template) }
    }
}
