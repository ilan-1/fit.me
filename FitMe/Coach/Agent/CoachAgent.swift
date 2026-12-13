import Foundation
import Observation
import SwiftData

/// What the Coach tab shows and does, whichever coach answers: the agent (models with tools)
/// or the basic coach (`CoachChat`, today's snapshot path).
@MainActor
protocol CoachTabModel: AnyObject, Observable {
    var messages: [CoachChatMessage] { get }
    var isWaiting: Bool { get }
    var error: String? { get }
    /// What the coach is doing right now ("Checking your bench history"), while it works.
    var activity: String? { get }
    var intro: String { get }
    func send(_ raw: String, recovery: RecoverySnapshot) async
    func retry(recovery: RecoverySnapshot) async
    func clear()
    @discardableResult func apply(messageID: UUID, index: Int) -> String?
    func canApply(_ s: CoachChatSuggestion) -> Bool
    /// Proposal cards under a reply (agent coach only).
    func proposals(for message: CoachChatMessage) -> [CoachProposal]
    func applyProposal(_ p: CoachProposal, change: UUID?)
    func dismissProposal(_ p: CoachProposal)
    func undoChange(_ p: CoachProposal, change: UUID)
}

extension CoachTabModel {
    func proposals(for message: CoachChatMessage) -> [CoachProposal] { [] }
    func applyProposal(_ p: CoachProposal, change: UUID?) {}
    func dismissProposal(_ p: CoachProposal) {}
    func undoChange(_ p: CoachProposal, change: UUID) {}
}

extension CoachChat: CoachTabModel {
    var activity: String? { nil }
    var intro: String {
        "Ask about your training, recovery or plan. I can move a session, set a reminder or update what I know about you, and nothing changes until you tap."
    }
    func canApply(_ s: CoachChatSuggestion) -> Bool { validate(s) != nil }
}

/// The agent coach for the Coach tab: one continuous thread saved in SwiftData, replies that
/// stream as they are written, and read tools the model calls on the phone. Pain and red
/// flags are still answered by the app before anything goes to the model.
@MainActor
@Observable
final class CoachAgent: CoachTabModel {
    private(set) var messages: [CoachChatMessage] = []
    private(set) var isWaiting = false
    private(set) var error: String?
    private(set) var activity: String?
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

    private var store: CoachThreadStore { CoachThreadStore(context: context) }
    private var lastTurn: UUID?
    private var lastMode: CoachAgentPrompt.Mode = .chat

    init(context: ModelContext, model: CoachModel, health: CoachHealthSource?, legacyChatURL: URL? = CoachChat.defaultStoreURL) {
        self.context = context
        self.model = model
        self.health = health
        store.migrateLegacyChat(from: legacyChatURL)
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
                out.append(CoachChatMessage(id: item.id, role: .user, text: text, at: item.at))
            } else if let last = out.last, last.role == .coach, !last.isSafety, !item.isSafety, previousTurn == item.turnID {
                out[out.count - 1].text += "\n\n" + text
            } else {
                out.append(CoachChatMessage(id: item.id, role: .coach, text: text, at: item.at, isSafety: item.isSafety,
                                            turnID: item.turnID))
            }
        }
        messages = out
    }

    // MARK: Asking

    func send(_ raw: String, recovery: RecoverySnapshot) async {
        await send(raw, recovery: recovery, mode: .chat)
    }

    /// One turn. `.review` is the weekly review (the Plan tab's button): same thread, its own overlay.
    func send(_ raw: String, recovery: RecoverySnapshot, mode promptMode: CoachAgentPrompt.Mode) async {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isWaiting else { return }
        error = nil
        lastResult = nil
        let turn = UUID()
        lastTurn = turn
        lastMode = promptMode
        // Older turns fold into the running summary first (one small call, every 10 turns or so).
        let memory = CoachMemory(context: context, now: now)
        await memory.foldIfNeeded(model: model)
        let history = store.replay()
        store.append([ResponseItem.user(text)], turnID: turn, mode: promptMode.rawValue, at: now())
        reload()

        // Pain and red flags never wait on the network: the app owns that reply.
        switch CoachSafety.classify(text) {
        case .redFlag, .pain:
            let reply = CoachSafety.classify(text) == .redFlag ? CoachSafety.redFlagMessage : CoachSafety.chatPainMessage
            store.thread().items.first { $0.turnID == turn }?.isSafety = true
            store.append([ResponseItem.assistant(reply)], turnID: turn, isSafety: true, at: now())
            reload()
            return
        case .none:
            break
        }

        isWaiting = true
        activity = nil
        defer { isWaiting = false; activity = nil }
        let mode = applyMode ?? .current
        let nowBlock = CoachAgentPrompt.nowBlock(context: context, now: now(), painReports: painReports(), applyMode: mode,
                                                recovery: recovery.isEmpty ? nil : recovery, mode: promptMode)
        let memoryBlock = memory.block()
        let input = (memoryBlock.map { [$0] } ?? []) + history + [nowBlock, ResponseItem.user(text)]
        let ledger = TurnLedger()
        ledger.add(nowBlock.jsonText)
        if let memoryBlock { ledger.add(memoryBlock.jsonText) }
        var read = CoachReadTools(context: context, health: health, now: now)
        read.ledger = ledger
        let plan = CoachPlanTools(context: context, health: health, now: now, ledger: ledger, turnID: turn, applyMode: mode)
        // Plan tools only when there is something they can change, so other turns don't pay for their schemas.
        let roadmap = CoachRoadmapTools(context: context, health: health, now: now, ledger: ledger, turnID: turn, applyMode: mode)
        let week = CoachWeekTools(context: context, health: health, now: now, ledger: ledger, turnID: turn, applyMode: mode)
        let tools = read.tools + memory.tools + roadmap.tools + week.tools + (plan.hasChangeableSession ? plan.tools : [])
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
                    activity = Self.activityLabel(call.name)
                case .toolResult, .step:
                    break
                case .finished(let result):
                    lastResult = result
                    store.append(result.newItems, turnID: turn, mode: promptMode.rawValue, at: now())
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
        await send(text, recovery: recovery, mode: lastMode)
    }

    func clear() {
        store.clear()
        error = nil
        reload()
    }

    func apply(messageID: UUID, index: Int) -> String? { nil }
    func canApply(_ s: CoachChatSuggestion) -> Bool { false }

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
    }

    func dismissProposal(_ p: CoachProposal) {
        actions.dismiss(p)
        proposalRevision += 1
    }

    func undoChange(_ p: CoachProposal, change: UUID) {
        actions.undo(p, change: change)
        proposalRevision += 1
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
        case "propose_plan_changes": "Preparing changes"
        case "get_goal_roadmap": "Checking your goal roadmap"
        case "propose_roadmap": "Drafting your roadmap"
        case "get_week_review": "Reviewing your week"
        case "propose_week": "Planning your week"
        case "remember": "Noting that down"
        case "forget": "Forgetting that"
        default: "Looking it up"
        }
    }

    // MARK: Choosing the coach

    static let enabledKey = "coach.agent.enabled"

    /// The agent answers when the switch is on (default) and the model passed the tool probe.
    static func isAvailable(for slug: String, defaults: UserDefaults = .standard) -> Bool {
        let on = defaults.object(forKey: enabledKey) as? Bool ?? true
        return on && ToolSupportProbe.cached(for: slug, defaults: defaults) == .supported
    }
}
