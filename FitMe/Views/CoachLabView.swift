import Observation
import SwiftData
import SwiftUI

/// One line of the Coach lab transcript.
struct CoachLabLine: Identifiable, Equatable {
    enum Kind: Equatable { case user, coach, tool, info, error }
    let id = UUID()
    var kind: Kind
    var text: String
}

/// State of the Coach lab: a small multi-turn chat over the new streaming agent path, with two
/// test tools. The history replays the model's reasoning items, as the real coach will.
@MainActor
@Observable
final class CoachLabModel {
    private(set) var lines: [CoachLabLine] = []
    private(set) var isRunning = false
    private(set) var probeResult: ToolSupportProbe.Result?
    private(set) var isProbing = false
    /// Calls made in this lab session, newest last.
    private(set) var calls: [CoachUsage] = []
    private var history: [JSONValue] = []
    private var task: Task<Void, Never>?

    func send(_ raw: String, model: CoachModel, context: ModelContext) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isRunning else { return }
        lines.append(CoachLabLine(kind: .user, text: text))
        let input = history + [ResponseItem.user(text)]
        let loop = ToolLoop(model: model, instructions: CoachLabTools.instructions,
                            tools: CoachLabTools.tools(context: context))
        isRunning = true
        let before = CoachUsageLog.shared.sinceLaunch.count
        task = Task { [weak self] in
            guard let self else { return }
            var replyIndex: Int?
            do {
                for try await event in loop.run(history: input) {
                    switch event {
                    case .textDelta(let delta):
                        if let i = replyIndex { lines[i].text += delta } else {
                            lines.append(CoachLabLine(kind: .coach, text: delta))
                            replyIndex = lines.count - 1
                        }
                    case .toolCall(let call):
                        lines.append(CoachLabLine(kind: .tool, text: "→ \(call.name)(\(call.arguments))"))
                        replyIndex = nil
                    case .toolResult(_, let name, let output):
                        lines.append(CoachLabLine(kind: .tool, text: "← \(name): \(output)"))
                    case .step:
                        break
                    case .finished(let result):
                        history = input + result.newItems
                        if replyIndex == nil, !result.text.isEmpty {
                            lines.append(CoachLabLine(kind: .coach, text: result.text))
                        }
                        let u = result.usage
                        lines.append(CoachLabLine(kind: .info, text:
                            "\(result.steps) call\(result.steps == 1 ? "" : "s"), \(result.toolCalls.count) tool call\(result.toolCalls.count == 1 ? "" : "s") · in \(u.inputTokens) (cached \(u.cachedTokens)) · out \(u.outputTokens) (reasoning \(u.reasoningTokens))"
                            + (result.hitStepLimit ? " · step limit reached" : "")))
                    }
                }
            } catch is CancellationError {
                lines.append(CoachLabLine(kind: .info, text: "Stopped."))
            } catch {
                lines.append(CoachLabLine(kind: .error, text: (error as? LocalizedError)?.errorDescription ?? "\(error)"))
            }
            calls += CoachUsageLog.shared.sinceLaunch.dropFirst(before)
            isRunning = false
        }
    }

    func stop() { task?.cancel() }

    func reset() {
        task?.cancel()
        history = []
        lines = []
    }

    func probe(account: ChatGPTAccount) async {
        guard !isProbing else { return }
        isProbing = true
        defer { isProbing = false }
        let slug = account.activeModel
        probeResult = await ToolSupportProbe.probe(model: ChatGPTResponses(account: account, mode: "probe", model: slug), slug: slug)
    }
}

/// Developer screen for step 1 of the agent coach: streamed replies, tool calls and token
/// counts per call. Reached from Settings, Developer, when the Coach lab switch is on.
struct CoachLabView: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatGPTAccount.self) private var account
    @State private var lab = CoachLabModel()
    @State private var text = ""

    var body: some View {
        List {
            Section {
                LabeledContent("Model") {
                    Text(account.activeModel).font(Theme.Typography.dataSmall)
                }
                LabeledContent("Tool support") {
                    Text(ToolSupportProbe.cached(for: account.activeModel).label)
                        .font(Theme.Typography.dataSmall)
                        .foregroundStyle(Theme.Palette.mute)
                }
                Button {
                    Task { await lab.probe(account: account) }
                } label: {
                    HStack {
                        Text(lab.isProbing ? "Probing…" : "Probe tool support")
                        Spacer()
                        if lab.isProbing { ProgressView() }
                    }
                }
                .disabled(lab.isProbing || !account.isSignedIn)
                if let result = lab.probeResult {
                    Text("\(result.support.label): \(result.detail)").eyebrow()
                }
            } header: {
                Text("Model").overline()
            }

            Section {
                if lab.lines.isEmpty {
                    Text("Try \"What time is it?\" or \"How many workouts did I do in the last 14 days?\"").eyebrow()
                }
                ForEach(lab.lines) { line in
                    Text(line.text)
                        .font(font(line.kind))
                        .foregroundStyle(color(line.kind))
                        .frame(maxWidth: .infinity, alignment: line.kind == .user ? .trailing : .leading)
                        .textSelection(.enabled)
                }
                if lab.isRunning { ProgressView() }
            } header: {
                Text("Streaming chat with test tools").overline()
            }

            Section {
                HStack {
                    TextField("Ask something", text: $text, axis: .vertical)
                        .lineLimit(1...4)
                        .submitLabel(.send)
                        .onSubmit(send)
                    if lab.isRunning {
                        Button("Stop") { lab.stop() }
                    } else {
                        Button("Send", action: send).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty || !account.isSignedIn)
                    }
                }
                Button("Reset conversation", role: .destructive) { lab.reset() }
                    .disabled(lab.lines.isEmpty)
            }

            if !lab.calls.isEmpty {
                Section {
                    ForEach(lab.calls.reversed(), id: \.id) { call in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("in \(call.inputTokens) · cached \(call.cachedTokens) · out \(call.outputTokens) · reasoning \(call.reasoningTokens)")
                                .font(Theme.Typography.dataSmall)
                            Text("\(call.toolCalls) tool call\(call.toolCalls == 1 ? "" : "s") · first output \(call.firstOutputMs.map { "\($0) ms" } ?? "–") · done \(call.latencyMs) ms")
                                .eyebrow()
                        }
                    }
                } header: {
                    Text("Model calls (tokens)").overline()
                }
            }
        }
        .navigationTitle("Coach lab")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func send() {
        guard !lab.isRunning else { return }
        lab.send(text, model: ChatGPTResponses(account: account, mode: "lab"), context: context)
        text = ""
    }

    private func font(_ kind: CoachLabLine.Kind) -> Font {
        switch kind {
        case .tool, .info: Theme.Typography.dataSmall
        case .user, .coach, .error: Theme.Typography.body
        }
    }

    private func color(_ kind: CoachLabLine.Kind) -> Color {
        switch kind {
        case .user, .coach: Theme.Palette.ink
        case .tool, .info: Theme.Palette.mute
        case .error: Theme.Palette.danger
        }
    }
}
