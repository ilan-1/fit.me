import Foundation
import SwiftData

@MainActor
extension Journal {
    /// Run at launch: moves or drops what earlier versions stored twice or never read again.
    /// Training, plans and the change history are never touched. Safe to run every time.
    func tidyStoredData() {
        // Body weight lives in the measurements only.
        for p in (try? context.fetch(FetchDescriptor<Profile>())) ?? [] {
            guard let kg = p.bodyMassKg else { continue }
            if latestBody(fat: false) == nil { context.insert(BodyMeasurement(date: p.createdAt, weightKg: kg)) }
            p.bodyMassKg = nil
        }
        // A finished onboarding keeps only its date.
        for r in (try? context.fetch(FetchDescriptor<OnboardingRecord>())) ?? [] where r.completedAt != nil && r.answersData != nil {
            r.answersData = nil
        }
        CoachThreadStore(context: context).prune()
        // Files nothing reads any more: the first coach's chat, already part of the conversation, and the token log.
        if let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            for name in ["coach-chat.json", "coach-usage.store", "coach-usage.store-wal", "coach-usage.store-shm"] {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
        try? context.save()
    }
}
