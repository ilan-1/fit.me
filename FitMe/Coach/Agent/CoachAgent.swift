import Foundation
import Observation
import SwiftData

/// One message of the conversation, as the Coach tab and the workout screen show it.
struct CoachChatMessage: Identifiable, Equatable {
    enum Role { case user, coach }

    var id = UUID()
    var role: Role
    var text: String
    var at: Date
    var isSafety = false
    /// The turn this reply ends, so its proposal cards show under it.
    var turnID: UUID?
    /// The workout this message was sent during, for the workout's own segment.
    var sessionID: UUID?
    /// The exercise on screen when it was sent, so the reply shows under that exercise only.
    var entryID: UUID?
}

/// A set the coach saved in a turn, as the workout card shows it with Undo.
struct LoggedSetRow: Identifiable {
    let record: ChangeRecord
    let text: String
    let undone: Bool
    var id: UUID { record.id }
}

/// What the workout shows from the coach under one exercise.
struct WorkoutExchange {
    let question: CoachChatMessage
    let reply: CoachChatMessage?
    /// Nothing was asked since, here or elsewhere: waiting and errors belong to this question.
    let isLatest: Bool
    let proposals: [CoachProposal]
    /// The user applied the proposal: one line per change replaces the conversation.
    let isSettled: Bool
    let applied: [ProposedChange]
}

/// The agent coach for the Coach tab: one continuous thread saved in SwiftData, replies that
/// stream as they are written, and read tools the model calls on the phone. Pain and red
/// flags are still answered by the app before anything goes to the model.
@MainActor
@Observable
final class CoachAgent {
    private(set) var messages: [CoachChatMessage] = []
    private(set) var isWaiting = false
    private(set) var error: String?
    private(set) var activity: String?
    private(set) var steps: [String] = []
    /// The last turn's loop result (tool calls, tokens); nil after a safety reply or an error.
    private(set) var lastResult: ToolLoopResult?
    let intro = "Ask about your training, progress, recovery or consistency. I look things up in your journal and Apple Health before I answer."

    private let context: ModelContext
    private let model: CoachModel
    private let health: CoachHealthSource?
    var now: () -> Date = { AppClock.now }
    var maxSteps = 8
    /// Ask first or apply at once; nil reads the Settings switch each turn.
    var applyMode: CoachApplyMode?
    /// Bumped when a proposal changes, so cards redraw.
    private(set) var proposalRevision = 0
    /// Bumped after each turn and each apply or undo, so the workout screen refreshes its inputs.
    private(set) var changeTick = 0
    /// The coach offered to end the workout in this turn (workout_control end_session).
    private(set) var finishOffer: (turn: UUID, reason: String)?
    /// The last pain report during a workout: the screen offers to stop that exercise.
    private(set) var painTurn: UUID?

    private var store: CoachThreadStore { CoachThreadStore(context: context) }
    private var lastTurn: UUID?
    private var lastMode: CoachAgentPrompt.Mode = .chat
    private var lastWorkout: WorkoutLink?

    init(context: ModelContext, model: CoachModel, health: CoachHealthSource?) {
        self.context = context
        self.model = model
        self.health = health
        reload()
    }

    // MARK: Display

    /// Rebuilds the visible messages from the saved thread: user and coach text only.
    func reload() {
        var out: [CoachChatMessage] = []
        var previousTurn: UUID?
        for item in store.items() {
            guard let text = item.text, !text.isEmpty else { continue }
            defer { previousTurn = item.turnID }
            if item.kind == .user {
                out.append(CoachChatMessage(id: item.id, role: .user, text: text, at: item.at, sessionID: item.sessionID,
                                            entryID: item.entryID))
            } else if let last = out.last, last.role == .coach, !last.isSafety, !item.isSafety, previousTurn == item.turnID {
                out[out.count - 1].text += "\n\n" + text
            } else {
                out.append(CoachChatMessage(id: item.id, role: .coach, text: text, at: item.at, isSafety: item.isSafety,
                                            turnID: item.turnID, sessionID: item.sessionID, entryID: item.entryID))
            }
        }
        messages = out
    }

    // MARK: Asking

    func send(_ raw: String, recovery: RecoverySnapshot) async {
        await send(raw, recovery: recovery, mode: .chat)
    }

    /// One turn. `.review` is the weekly review (the Plan tab's button) and `.workout` a message
    /// from the workout screen (with its link): same thread, each with its own overlay.
    func send(_ raw: String, recovery: RecoverySnapshot, mode promptMode: CoachAgentPrompt.Mode,
              workout: WorkoutLink? = nil) async {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isWaiting else { return }
        error = nil
        lastResult = nil
        let turn = UUID()
        lastTurn = turn
        lastMode = promptMode
        lastWorkout = workout
        let sessionID = promptMode == .workout ? workout?.sessionID : nil
        // Kept from the start: the user may swipe to another exercise while the coach answers.
        let entryID = promptMode == .workout ? workout?.currentEntryID : nil
        defer { changeTick += 1 }
        // Older turns fold into the running summary first (one small call, every 10 turns or so).
        let memory = CoachMemory(context: context, now: now)
        await memory.foldIfNeeded(model: model)
        let history = store.replay()
        store.append([ResponseItem.user(text)], turnID: turn, mode: promptMode.rawValue, at: now(),
                     sessionID: sessionID, entryID: entryID)
        reload()

        // Pain and red flags never wait on the network: the app owns that reply.
        switch CoachSafety.classify(text) {
        case .redFlag, .pain:
            let reply = CoachSafety.classify(text) == .redFlag ? CoachSafety.redFlagMessage : CoachSafety.chatPainMessage
            store.thread().items.first { $0.turnID == turn }?.isSafety = true
            store.append([ResponseItem.assistant(reply)], turnID: turn, mode: promptMode.rawValue, isSafety: true, at: now(),
                         sessionID: sessionID, entryID: entryID)
            if promptMode == .workout, CoachSafety.classify(text) == .pain { painTurn = turn }
            reload()
            return
        case .none:
            break
        }

        isWaiting = true
        activity = nil
        steps = []
        defer { isWaiting = false; activity = nil }
        let mode = applyMode ?? .current
        let ledger = TurnLedger()
        var workoutTools: CoachWorkoutTools?
        if promptMode == .workout, let workout {
            var w = CoachWorkoutTools(context: context, now: now, ledger: ledger, turnID: turn, link: workout)
            w.onFinishOffered = { [weak self] reason in self?.finishOffer = (turn, reason) }
            workoutTools = w
        }
        let nowBlock = CoachAgentPrompt.nowBlock(context: context, now: now(), painReports: painReports(), applyMode: mode,
                                                recovery: recovery.isEmpty ? nil : recovery, mode: promptMode,
                                                workout: workoutTools?.describe())
        let memoryBlock = memory.block()
        let input = (memoryBlock.map { [$0] } ?? []) + history + [nowBlock, ResponseItem.user(text)]
        ledger.add(nowBlock.jsonText)
        if let memoryBlock { ledger.add(memoryBlock.jsonText) }
        var read = CoachReadTools(context: context, health: health, now: now)
        read.ledger = ledger
        let plan = CoachPlanTools(context: context, health: health, now: now, ledger: ledger, turnID: turn, applyMode: mode)
        let roadmap = CoachRoadmapTools(context: context, health: health, now: now, ledger: ledger, turnID: turn, applyMode: mode)
        let week = CoachWeekTools(context: context, health: health, now: now, ledger: ledger, turnID: turn, applyMode: mode)
        let setup = CoachSetupTools(context: context, health: health, now: now, ledger: ledger, turnID: turn, applyMode: mode)
        let tools: [AgentTool]
        if let w = workoutTools {
            // Mid-workout: what the session needs, not the roadmap or week planning.
            tools = read.tools + memory.tools + plan.tools + w.tools
        } else {
            tools = read.tools + memory.tools + roadmap.tools + week.tools + plan.tools + setup.tools
        }
        var loop = ToolLoop(model: model, instructions: CoachAgentPrompt.instructions(mode: promptMode), tools: tools)
        loop.maxSteps = maxSteps

        let streamID = UUID()
        do {
            for try await event in loop.run(history: input) {
                switch event {
                case .textDelta(let delta):
                    activity = nil
                    if let i = messages.lastIndex(where: { $0.id == streamID }) {
                        messages[i].text += delta
                    } else {
                        messages.append(CoachChatMessage(id: streamID, role: .coach, text: delta, at: now()))
                    }
                case .toolCall(let call):
                    let label = Self.activityLabel(call.name)
                    activity = label
                    if steps.last != label { steps.append(label) }
                case .toolResult, .step:
                    break
                case .finished(let result):
                    lastResult = result
                    store.append(result.newItems, turnID: turn, mode: promptMode.rawValue, at: now(),
                                 sessionID: sessionID, entryID: entryID)
                    store.prune()
                }
            }
        } catch is CancellationError {
            error = "Stopped."
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "The coach couldn't answer. Check your connection and try again."
        }
        reload()
    }

    func retry(recovery: RecoverySnapshot) async {
        guard let turn = lastTurn, let last = messages.last, last.role == .user else { return }
        let text = last.text
        store.remove(turnID: turn)
        reload()
        await send(text, recovery: recovery, mode: lastMode, workout: lastWorkout)
    }

    func clear() {
        store.clear()
        error = nil
        reload()
    }

    // MARK: Proposals

    private var actions: ProposalActions { ProposalActions(context: context, now: now) }

    func proposals(for message: CoachChatMessage) -> [CoachProposal] {
        _ = proposalRevision
        guard message.role == .coach, let turn = message.turnID else { return [] }
        return actions.proposals(turn: turn)
    }

    func applyProposal(_ p: CoachProposal, change: UUID?) {
        actions.apply(p, ids: change.map { [$0] })
        proposalRevision += 1
        changeTick += 1
    }

    func dismissProposal(_ p: CoachProposal) {
        actions.dismiss(p)
        proposalRevision += 1
    }

    func undoChange(_ p: CoachProposal, change: UUID) {
        actions.undo(p, change: change)
        proposalRevision += 1
        changeTick += 1
    }

    // MARK: Workout

    /// The last question asked on this exercise and its reply. Nil when there is nothing to show:
    /// never asked here, or its changes were all applied and then undone.
    func workoutExchange(session: UUID, entry: UUID) -> WorkoutExchange? {
        guard let i = messages.lastIndex(where: { $0.role == .user && $0.sessionID == session && $0.entryID == entry }) else { return nil }
        let isLatest = !messages[(i + 1)...].contains { $0.role == .user }
        let next = messages.indices.contains(i + 1) ? messages[i + 1] : nil
        // A reply still streaming has no turn yet; the card shows it once it is whole.
        let reply = next.flatMap { $0.role == .coach && $0.turnID != nil ? $0 : nil }
        let proposals = reply.map { self.proposals(for: $0) } ?? []
        let changes = proposals.flatMap(\.changes)
        let settled = changes.contains { $0.recordID != nil } && !changes.contains(where: \.isPending)
        let exchange = WorkoutExchange(question: messages[i], reply: reply, isLatest: isLatest, proposals: proposals, isSettled: settled,
                                       // This exercise's own swap has its line on the card already.
                                       applied: changes.filter { $0.isApplied && !($0.op == .swapExercise && $0.entryID == entry) })
        if settled, exchange.applied.isEmpty, let turn = reply?.turnID,
           loggedSets(turn: turn).isEmpty, finishOffer?.turn != turn, painTurn != turn { return nil }
        return exchange
    }

    /// Sets the coach saved in a turn (log_sets), each with whether it was undone since.
    func loggedSets(turn: UUID) -> [LoggedSetRow] {
        _ = proposalRevision
        let t: UUID? = turn
        let d = FetchDescriptor<ChangeRecord>(predicate: #Predicate { $0.coachRequestID == t }, sortBy: [SortDescriptor(\.at)])
        let records = ((try? context.fetch(d)) ?? []).filter { r in r.journalAction.map { [.logSet, .editSet].contains($0) } ?? false }
        guard !records.isEmpty else { return [] }
        let ids = Set(records.map(\.id))
        let reverts = ((try? context.fetch(FetchDescriptor<ChangeRecord>())) ?? []).compactMap(\.reverts).filter { ids.contains($0) }
        return records.map { r in
            LoggedSetRow(record: r, text: Self.loggedText(r, context: context), undone: reverts.contains(r.id))
        }
    }

    func undoLogged(_ record: ChangeRecord) {
        Journal(context: context, now: now).undo(record)
        try? context.save()
        proposalRevision += 1
        changeTick += 1
    }

    func clearFinishOffer() { finishOffer = nil }
    func clearPain() { painTurn = nil }

    /// "Saved Bench press set 2: 60 kg × 6, RIR 0".
    static func loggedText(_ r: ChangeRecord, context: ModelContext) -> String {
        let id = r.targetIDs.first
        let set = id.flatMap { sid in try? context.fetch(FetchDescriptor<WorkoutSet>(predicate: #Predicate { $0.id == sid })).first }
        guard let set else { return "Saved a set" }
        var s = "Saved \(set.entry?.exerciseName ?? "") set \(set.label): \(set.actualText)"
        if let rir = r.after["repsInReserve"] ?? set.repsInReserve.map(String.init) { s += ", RIR \(rir)" }
        return s
    }

    /// The user's own pain or symptom messages from the last 14 days.
    func painReports() -> [(Date, String)] {
        let since = now().addingTimeInterval(-14 * 86_400)
        return store.items()
            .filter { $0.isSafety && $0.kind == .user && $0.at >= since }
            .compactMap { item in item.text.map { (item.at, $0) } }
            .suffix(3)
    }

    static func activityLabel(_ tool: String) -> String {
        switch tool {
        case "get_profile": "Reading your goal and profile"
        case "get_calendar": "Checking your calendar"
        case "get_session": "Opening a session"
        case "get_exercise_history": "Looking at your exercise history"
        case "compute_progress": "Working out your progress"
        case "get_recovery": "Checking recovery in Apple Health"
        case "get_health_workouts": "Checking Apple Health workouts"
        case "search_exercises": "Searching exercises"
        case "get_changes": "Checking recent changes"
        case "get_consistency": "Looking at your consistency"
        case "load_skill": "Reading up"
        case "get_next_targets": "Working out your next targets"
        case "change_workouts": "Preparing changes"
        case "get_goal_roadmap": "Checking your goal roadmap"
        case "propose_roadmap": "Drafting your roadmap"
        case "get_week_review": "Reviewing your week"
        case "plan_workouts": "Planning your workouts"
        case "save_routine": "Updating your routines"
        case "update_setup": "Updating your schedule"
        case "remember": "Noting that down"
        case "forget": "Forgetting that"
        case "log_sets": "Saving your set"
        case "workout_control": "Adjusting your workout"
        default: "Looking it up"
        }
    }

    // MARK: Choosing the coach

    /// The coach needs a model that passed the tool probe.
    static func isAvailable(for slug: String, defaults: UserDefaults = .standard) -> Bool {
        ToolSupportProbe.cached(for: slug, defaults: defaults) == .supported
    }
}
