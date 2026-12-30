import Foundation
import SwiftData

/// Changes the coach makes outside a workout: routines, the weekly schedule, equipment, body weight and
/// pain blocks. The record keeps what
/// was there before, so each can be undone.
@MainActor
extension Journal {
    func applySetupChange(_ c: ProposedChange, proposalID: UUID) -> ChangeRecord? {
        func saved(_ action: JournalAction, before: [String: String], after: [String: String] = [:]) -> ChangeRecord {
            insertRecord(action, actor: .coach, targets: [c.sessionID], session: nil, before: before, after: after,
                         scope: .todayAndFuture, why: c.reason, proposalID: proposalID)
        }
        switch c.op {
        case .saveRoutine:
            guard let new = c.routine else { return nil }
            let old = fetchRoutine(c.sessionID)
            let before = old.map { ["routine": JournalJSON.text(RoutineCopy($0))] } ?? [:]
            // The one it changes was deleted since the card was made.
            if old == nil && !c.from.isEmpty { return nil }
            let routine = old ?? Routine(id: c.sessionID, name: new.name, items: new.items, madeBy: "coach", createdAt: now())
            if old == nil { context.insert(routine) }
            routine.name = new.name
            routine.items = new.items
            routine.plannedMinutes = new.minutes
            routine.savedAt = now()
            return saved(.saveRoutine, before: before, after: ["name": new.name, "exercises": String(new.items.count)])
        case .deleteRoutine:
            guard let routine = fetchRoutine(c.sessionID) else { return nil }
            let before = ["name": routine.name, "routine": JournalJSON.text(RoutineCopy(routine))]
            context.delete(routine)
            return saved(.deleteRoutine, before: before)
        case .updateSetup:
            guard let new = c.setup else { return nil }
            var before: [String: String] = [:]
            if new.clearsPain != nil {
                guard let block = painBlocks().first(where: { $0.id == c.sessionID }) else { return nil }
                block.clearedDate = now()
            } else if new.weightKg != nil || new.bodyFatPercent != nil {
                context.insert(BodyMeasurement(id: c.sessionID, date: now(), weightKg: new.weightKg, bodyFatPercent: new.bodyFatPercent))
            } else {
                guard let old = current(new) else { return nil }
                set(new)
                before = ["setup": JournalJSON.text(old)]
            }
            return saved(.changeSetup, before: before, after: ["setup": JournalJSON.text(new)])
        default:
            return nil
        }
    }

    /// What is there now for the fields a change sets. Nil when there is nothing to change.
    private func current(_ new: SetupChange) -> SetupChange? {
        if new.equipment != nil { return equipmentProfile().map { SetupChange(equipment: $0.equipment) } }
        return schedule().map { s in
            SetupChange(gymDays: new.gymDays == nil ? nil : s.preferredDays,
                        sessionLengthMin: new.sessionLengthMin == nil ? nil : s.sessionLengthMin,
                        otherSports: new.otherSports == nil ? nil : s.otherSports)
        }
    }

    func undoSetupChange(_ change: ChangeRecord) -> Bool {
        if change.journalAction == .changeSetup {
            if let old = JournalJSON.value(SetupChange.self, change.before["setup"]) {
                set(old)
                return true
            }
            guard let id = change.targetIDs.first else { return false }
            if let m = try? context.fetch(FetchDescriptor<BodyMeasurement>(predicate: #Predicate { $0.id == id })).first {
                context.delete(m)
                return true
            }
            guard let block = try? context.fetch(FetchDescriptor<Restriction>(predicate: #Predicate { $0.id == id })).first else { return false }
            block.clearedDate = nil
            return true
        }
        guard let id = change.targetIDs.first else { return false }
        let routine = fetchRoutine(id)
        guard let old = JournalJSON.value(RoutineCopy.self, change.before["routine"]) else {
            // It was new.
            guard let routine else { return false }
            context.delete(routine)
            return true
        }
        let target = routine ?? Routine(id: id, name: old.name, items: old.items, madeBy: old.madeBy, createdAt: old.createdAt)
        if routine == nil {
            context.insert(target)
            target.timesUsed = old.timesUsed
            target.lastUsedAt = old.lastUsedAt
        }
        target.name = old.name
        target.items = old.items
        target.plannedMinutes = old.minutes
        target.savedAt = old.savedAt
        return true
    }

    private func set(_ change: SetupChange) {
        if let gear = change.equipment { equipmentProfile()?.equipment = gear }
        guard let s = schedule() else { return }
        s.changeTarget(in: now()) {
            if let days = change.gymDays { s.preferredDays = days }
            if let sports = change.otherSports { s.otherSports = sports }
        }
        if let minutes = change.sessionLengthMin { s.sessionLengthMin = minutes }
    }

    func equipmentProfile() -> EquipmentProfile? {
        try? context.fetch(FetchDescriptor<EquipmentProfile>()).first
    }

    /// Exercises the coach holds back because they hurt, until the user or the coach clears them.
    func painBlocks() -> [Restriction] {
        ((try? context.fetch(FetchDescriptor<Restriction>(sortBy: [SortDescriptor(\.startDate)]))) ?? []).filter(\.isActive)
    }

    /// The user says an exercise no longer hurts (Settings).
    func clearPain(_ block: Restriction) {
        guard block.isActive else { return }
        block.clearedDate = now()
        record(.changeSetup, actor: .user, targets: [block.id], session: nil,
               after: ["setup": JournalJSON.text(SetupChange(clearsPain: block.exerciseKey))], scope: .todayAndFuture)
    }

    func fetchRoutine(_ id: UUID) -> Routine? {
        try? context.fetch(FetchDescriptor<Routine>(predicate: #Predicate { $0.id == id })).first
    }
}

extension RoutineCopy {
    init(_ r: Routine) {
        self.init(name: r.name, minutes: r.plannedMinutes, items: r.items, madeBy: r.madeByRaw,
                  createdAt: r.createdAt, timesUsed: r.timesUsed, lastUsedAt: r.lastUsedAt, savedAt: r.savedAt)
    }
}

/// Values kept as JSON text in a change record.
enum JournalJSON {
    static func text(_ value: some Encodable) -> String {
        (try? JSONEncoder().encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    static func value<T: Decodable>(_ type: T.Type, _ text: String?) -> T? {
        text.flatMap { try? JSONDecoder().decode(type, from: Data($0.utf8)) }
    }
}
