import SwiftData
import SwiftUI

/// Settings > What the coach remembers: every fact the coach saved, newest first. Swipe to delete.
struct CoachMemoryView: View {
    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<CoachMemoryFact> { $0.isActive }, sort: \CoachMemoryFact.createdAt, order: .reverse)
    private var facts: [CoachMemoryFact]

    var body: some View {
        List {
            if facts.isEmpty {
                Text("Nothing yet. When you tell the coach something lasting, like an old injury or that you train at home on Fridays, it notes it here.")
                    .foregroundStyle(Theme.Palette.mute)
                    .listRowBackground(Theme.Palette.card)
            }
            ForEach(facts) { fact in
                VStack(alignment: .leading, spacing: 2) {
                    Text(fact.text).font(Theme.Typography.body)
                    Text("\(fact.category.capitalized) · \(fact.createdAt.formatted(date: .abbreviated, time: .omitted))").eyebrow()
                }
                .listRowBackground(Theme.Palette.card)
            }
            .onDelete { offsets in
                for i in offsets {
                    facts[i].isActive = false
                    facts[i].forgottenAt = AppClock.now
                }
                try? context.save()
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.Palette.background)
        .navigationTitle("Coach memory")
        .navigationBarTitleDisplayMode(.inline)
    }
}
