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
            RootView()
                .environment(health)
                .environment(chatGPT)
                .tint(Theme.Palette.signal)
        }
        .modelContainer(container)
    }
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
    var body: some View {
        TabView {
            TodayView()
                .tabItem { Label("Today", systemImage: "sun.max") }
            PlanView()
                .tabItem { Label("Plan", systemImage: "calendar") }
            ProgressScreen()
                .tabItem { Label("Progress", systemImage: "chart.line.uptrend.xyaxis") }
        }
    }
}
