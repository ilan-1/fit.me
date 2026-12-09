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
        // Until onboarding is built, start from a sample user.
        SampleData.seedIfNeeded(container.mainContext)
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

struct RootView: View {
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
