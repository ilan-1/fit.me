import Foundation
import Observation
import SwiftData

/// What the workout screen must do after an option is applied.
enum CoachEffect: Equatable {
    /// Ask for effort and finish, skipping what's left with this reason.
    case finish(SkipReason, note: String)
    case extendRest(seconds: Int)
    /// Targets or sets changed; refresh the load and reps inputs.
    case refresh
}

/// One Ask coach exchange during a workout.
struct CoachTurn: Identifiable {
    enum Status {
        case waiting
        case answered(CoachPlan)
        case failed(String)
    }

    let id = UUID()
    var userText: String
    var chip: CoachChip?
    var status: Status = .waiting
    /// Notes on what was saved without a tap ("Saved set 2: 20 kg × 7").
    var autoNotes: [String] = []
    var appliedOption: Int?
}

/// Runs Ask coach for one workout: builds the request, calls the model, validates
/// the reply, saves reported sets at once and applies an option only on tap.
@MainActor
@Observable
final class CoachConversation {
    private(set) var turns: [CoachTurn] = []
    var isWaiting: Bool { if case .waiting = turns.last?.status { return true } else { return false } }

    let session: Session
    private let context: ModelContext
    private let model: CoachModel
    var now: () -> Date = { AppClock.now }

    init(session: Session, context: ModelContext, model: CoachModel) {
        self.session = session
        self.context = context
        self.model = model
    }

    private var journal: Journal { Journal(context: context, now: now) }

    /// Send a quick action or typed text.
    func ask(text: String?, chip: CoachChip?, current: ExerciseEntry?, restSecondsLeft: Int?, recovery: RecoverySnapshot) async {
        let typed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !typed.isEmpty || chip != nil, !isWaiting else { return }
        turns.append(CoachTurn(userText: typed.isEmpty ? chip?.label ?? "" : typed, chip: chip))
        let index = turns.count - 1

        // Pain and red flags never wait on the network: the app owns that reply.
        let keyword: CoachSafety.Level = chip == .somethingHurts ? .pain : CoachSafety.classify(typed)
        if keyword != .none {
            turns[index].status = .answered(CoachValidator.safetyPlan(keyword, current: current, session: session))
            return
        }

        let history = turns.dropLast().compactMap { t -> CoachContext.Turn? in
            guard case .answered(let plan) = t.status else { return nil }
            return .init(user: t.userText, coach: plan.message)
        }
        let builder = CoachContextBuilder(journal: journal, session: session, current: current,
                                          restSecondsLeft: restSecondsLeft, recovery: recovery, now: now())
        let request = builder.build(text: typed.isEmpty ? nil : typed, chip: chip, conversation: history)
        do {
            let raw = try await model.complete(instructions: CoachPrompt.instructions + CoachTone.current.promptLine, input: request.json(),
                                               schema: CoachPrompt.schema)
            let reply = try CoachReply.parse(raw)
            // The user may have moved on while the coach was answering: validate against the journal as it is now.
            let plan = validator().validate(reply, current: current)
            let requestID = turns[index].id
            var notes: [String] = []
            for step in plan.autoSteps {
                if let note = apply(step, requestID: requestID).note { notes.append(note) }
            }
            try? context.save()
            turns[index].autoNotes = notes
            turns[index].status = .answered(plan)
        } catch {
            turns[index].status = .failed(error.localizedDescription)
        }
    }

    /// The user tapped an option. Returns what the workout screen should do next.
    @discardableResult
    func choose(option: Int, in turnID: UUID) -> [CoachEffect] {
        guard let i = turns.firstIndex(where: { $0.id == turnID }), turns[i].appliedOption == nil,
              case .answered(let plan) = turns[i].status, plan.options.indices.contains(option) else { return [] }
        turns[i].appliedOption = option
        let effects = plan.options[option].steps.compactMap { apply($0, requestID: turnID).effect }
        try? context.save()
        return effects.isEmpty ? [] : effects
    }

    // MARK: Applying

    private func validator() -> CoachValidator {
        let catalog = (try? context.fetch(FetchDescriptor<Exercise>())) ?? []
        let restrictions = ((try? context.fetch(FetchDescriptor<Restriction>())) ?? []).filter(\.isActive)
        return CoachValidator(
            session: session,
            equipment: try? context.fetch(FetchDescriptor<EquipmentProfile>()).first,
            restrictedKeys: Set(restrictions.map(\.exerciseKey)),
            catalog: Dictionary(catalog.map { ($0.key, $0) }) { a, _ in a },
            now: now()
        )
    }

    private func apply(_ step: CoachStep, requestID: UUID) -> (effect: CoachEffect?, note: String?) {
        let j = journal
        switch step {
        case let .logSet(set, load, reps, rir):
            let label = "\(set.entry?.exerciseName ?? "") set \(set.label)"
            if set.status == .toDo {
                j.log(set, loadKg: load, reps: reps, repsInReserve: rir, via: .coach, coachRequestID: requestID)
            } else {
                j.edit(set, loadKg: load, reps: reps, repsInReserve: rir ?? set.repsInReserve, reason: "Told the coach")
            }
            return (.refresh, "Saved \(label): \(Load.set(load, reps))")
        case let .reviseTargets(_, sets, load, reps, reason):
            j.reviseTargets(sets, loadKg: load, reps: reps, actor: .coach, reason: reason, coachRequestID: requestID)
            return (.refresh, nil)
        case let .swap(entry, exercise, load, reps, scope, reason):
            j.swap(entry, to: exercise, loadKg: load, reps: reps, scope: scope, reason: reason, coachRequestID: requestID)
            return (.refresh, nil)
        case let .undoSwap(entry):
            j.undoSwap(entry, coachRequestID: requestID)
            return (.refresh, nil)
        case let .extendRest(entry, seconds):
            j.extendRest(entry, by: seconds, coachRequestID: requestID)
            return (.extendRest(seconds: seconds), nil)
        case let .shorten(keeps, reason):
            j.shorten(keeps, reason: reason, coachRequestID: requestID)
            return (.refresh, nil)
        case let .endSession(reason, skip):
            return (.finish(skip, note: reason), nil)
        case let .stopExercise(entry, reason):
            j.stopExercise(entry, reason: reason, coachRequestID: requestID)
            return (.refresh, nil)
        case let .setReminder(day, text):
            j.addReminder(day: day, text: text, session: session, coachRequestID: requestID)
            return (nil, nil)
        }
    }
}
