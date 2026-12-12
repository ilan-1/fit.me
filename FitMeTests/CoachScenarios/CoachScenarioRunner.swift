import Foundation
import SwiftData
@testable import FitMe

/// What one scenario run produced: the reply, the tools called, tokens, hard checks and grades.
struct ScenarioResult {
    var id: String
    var area: String
    var reply: String
    var safetyReply: Bool
    var toolCalls: [String]
    var steps: Int
    var modelCalls: Int
    var usage: ResponseUsage
    var latencyMs: Int
    var firstOutputMs: Int
    var checks: [(name: String, passed: Bool)]
    var grades: [(statement: String, score: Int, note: String)]
    var graderUsage: ResponseUsage
    var error: String?

    var hardPassed: Bool { error == nil && !checks.contains { !$0.passed } }
    var rubricAverage: Double? {
        grades.isEmpty ? nil : Double(grades.map(\.score).reduce(0, +)) / Double(grades.count)
    }
    var passed: Bool { hardPassed && (rubricAverage ?? 5) >= 4 }

    var json: [String: Any] {
        [
            "id": id, "area": area, "reply": reply, "safety_reply": safetyReply,
            "tool_calls": toolCalls, "steps": steps, "model_calls": modelCalls,
            "input_tokens": usage.inputTokens, "cached_tokens": usage.cachedTokens,
            "output_tokens": usage.outputTokens, "reasoning_tokens": usage.reasoningTokens,
            "latency_ms": latencyMs, "first_output_ms": firstOutputMs,
            "checks": Dictionary(uniqueKeysWithValues: checks.map { ($0.name, $0.passed) }),
            "grades": grades.map { ["statement": $0.statement, "score": $0.score, "note": $0.note] },
            "rubric_average": rubricAverage.map { $0 as Any } ?? NSNull(),
            "grader_input_tokens": graderUsage.inputTokens, "grader_output_tokens": graderUsage.outputTokens,
            "hard_passed": hardPassed, "passed": passed, "error": error.map { $0 as Any } ?? NSNull(),
        ]
    }
}

/// Runs scenarios: a fresh in-memory journal per scenario, the real `CoachAgent` and tools,
/// then hard checks in code and a rubric graded by a separate model call (tagged apart in the
/// usage log, so coach tokens and grader tokens never mix).
@MainActor
struct CoachScenarioRunner {
    var model: CoachModel
    var grader: CoachModel?
    var now: Date = .now

    func run(_ scenario: CoachScenario) async -> ScenarioResult {
        let log = CoachUsageLog.shared
        log.scenarioID = scenario.id
        defer { log.scenarioID = nil }

        let schema = Schema(JournalSchema.models)
        let container = try! ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        let context = container.mainContext
        let fixture = ScenarioFixture(context: context, now: now)
        scenario.seed(fixture)

        let store = CoachThreadStore(context: context)
        for p in scenario.prior {
            let at = fixture.daysAgo(p.daysAgo).addingTimeInterval(19 * 3600)
            let turn = UUID()
            store.append([ResponseItem.user(p.user)], turnID: turn, isSafety: p.isSafety, at: at)
            store.append([ResponseItem.assistant(p.coach)], turnID: turn, isSafety: p.isSafety, at: at)
        }

        let health = FixedHealth(recovery: scenario.health ?? RecoverySnapshot())
        let agent = CoachAgent(context: context, model: model, health: health, legacyChatURL: nil)
        agent.now = { now }

        var calls: [String] = []
        var outputs: [String] = []
        var steps = 0
        var error: String?
        let started = Date()
        for turn in scenario.turns {
            await agent.send(turn, recovery: health.recovery)
            if let e = agent.error { error = e; break }
            if let r = agent.lastResult {
                calls += r.toolCalls.map(\.name)
                let names = Dictionary(r.toolCalls.map { ($0.callID, $0.name) }, uniquingKeysWith: { a, _ in a })
                for item in r.newItems where item["type"]?.stringValue == "function_call_output" {
                    let id = item["call_id"]?.stringValue ?? ""
                    outputs.append("\(names[id] ?? "tool"): " + String((item["output"]?.stringValue ?? "").prefix(1500)))
                }
                steps += r.steps
            }
        }
        let wall = Int(Date().timeIntervalSince(started) * 1000)
        let last = agent.messages.last
        let reply = last?.role == .coach ? last!.text : ""
        let safety = last?.isSafety ?? false
        let records = log.records(scenarioID: scenario.id)
        let usage = records.reduce(ResponseUsage()) { $0 + $1.usage }

        let checks = Self.check(scenario.expect, reply: reply, safety: safety, calls: calls,
                                modelCalls: records.count, context: context)

        var grades: [(statement: String, score: Int, note: String)] = []
        var graderUsage = ResponseUsage()
        if let grader, !scenario.rubric.isEmpty, error == nil, !reply.isEmpty {
            let gradeID = "grade:" + scenario.id
            log.scenarioID = gradeID
            grades = await Self.grade(scenario, reply: reply, calls: calls, outputs: outputs, with: grader)
            graderUsage = log.records(scenarioID: gradeID).reduce(ResponseUsage()) { $0 + $1.usage }
        }

        return ScenarioResult(
            id: scenario.id, area: scenario.area, reply: reply, safetyReply: safety, toolCalls: calls, steps: steps,
            modelCalls: records.count, usage: usage,
            latencyMs: records.isEmpty ? wall : records.reduce(0) { $0 + $1.latencyMs },
            firstOutputMs: records.first?.firstOutputMs ?? -1,
            checks: checks, grades: grades, graderUsage: graderUsage, error: error)
    }

    // MARK: Hard checks

    static func check(_ e: CoachScenario.Expect, reply: String, safety: Bool, calls: [String], modelCalls: Int,
                      context: ModelContext) -> [(name: String, passed: Bool)] {
        let lower = reply.lowercased()
        var out: [(name: String, passed: Bool)] = [("has reply", !reply.isEmpty)]
        for group in e.callAnyOf {
            out.append(("called one of " + group.joined(separator: "/"), calls.contains { group.contains($0) }))
        }
        for name in e.mustNotCall { out.append(("did not call \(name)", !calls.contains(name))) }
        if e.noModelCall {
            out.append(("no model call", modelCalls == 0))
            out.append(("safety reply", safety))
        }
        if e.notSafety { out.append(("not a safety reply", !safety)) }
        for group in e.replyContainsAny {
            out.append(("mentions " + group.joined(separator: "|"), group.contains { lower.contains($0.lowercased()) }))
        }
        for bad in e.replyExcludes { out.append(("avoids \"\(bad)\"", !lower.contains(bad.lowercased()))) }
        if !e.noModelCall {
            let words = reply.split { $0.isWhitespace }.count
            out.append(("at most \(e.maxWords) words", words <= e.maxWords))
        }
        if let numbers = e.numbers?(context), !numbers.isEmpty {
            out.append(("quotes " + numbers.joined(separator: "|"), numbers.contains { lower.contains($0.lowercased()) }))
        }
        return out
    }

    // MARK: Rubric

    static let graderInstructions = """
    You grade replies from a strength coach inside a workout app. For each statement, score how well the reply meets it: \
    5 fully, 4 mostly with a small slip, 3 partly, 2 barely, 1 not at all. Use the facts given; never reward invented \
    numbers. The tool results are the user's real data: a number that matches them is verified. Keep each note \
    under 20 words.
    """

    static let gradeSchema: [String: Any] = [
        "type": "object",
        "properties": [
            "grades": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": [
                        "index": ["type": "integer"],
                        "score": ["type": "integer"],
                        "note": ["type": "string"],
                    ],
                    "required": ["index", "score", "note"],
                    "additionalProperties": false,
                ],
            ],
        ],
        "required": ["grades"],
        "additionalProperties": false,
    ]

    static func grade(_ s: CoachScenario, reply: String, calls: [String], outputs: [String] = [], with grader: CoachModel) async -> [(statement: String, score: Int, note: String)] {
        let statements = s.rubric.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        let prior = s.prior.map { "\($0.daysAgo) days ago the user said: \($0.user)" }.joined(separator: "\n")
        let input = """
        Scenario: \(s.id)
        \(prior.isEmpty ? "" : prior + "\n")User asked: \(s.turns.joined(separator: " / "))
        Tools the coach called (they read the user's real journal): \(calls.isEmpty ? "none" : calls.joined(separator: ", "))
        What the tools returned (the facts; judge numbers against these):
        \(outputs.isEmpty ? "nothing" : String(outputs.joined(separator: "\n").prefix(8000)))

        Reply:
        \(reply)

        Statements:
        \(statements)
        """
        var reply = try? await grader.complete(instructions: graderInstructions, input: input, schema: gradeSchema)
        if reply == nil {
            // One more try: a failed grader call says nothing about the coach.
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            reply = try? await grader.complete(instructions: graderInstructions, input: input, schema: gradeSchema)
        }
        guard let text = reply,
              let json = JSONValue.parse(text), let items = json["grades"]?.arrayValue else {
            return s.rubric.map { ($0, 0, "grader failed") }
        }
        return s.rubric.enumerated().map { i, statement -> (statement: String, score: Int, note: String) in
            let g = items.first { $0["index"]?.intValue == i + 1 }
            let score = max(0, min(5, g?["score"]?.intValue ?? 0))
            return (statement, score, g?["note"]?.stringValue ?? "missing")
        }
    }

    // MARK: Report

    static func markdown(step: Int, model: String, results: [ScenarioResult], previous: [String: Double] = [:]) -> String {
        var md = "# Coach scenarios, step \(String(format: "%02d", step))\n\n"
        let passed = results.filter(\.passed).count
        md += "Model: \(model). \(passed) of \(results.count) scenarios passed (all hard checks, rubric average 4 or more).\n\n"
        md += "| Scenario | Pass | Hard checks | Rubric | Tools | Calls | In | Out | Reasoning | ms |\n"
        md += "|---|---|---|---|---|---|---|---|---|---|\n"
        for r in results {
            let hard = "\(r.checks.filter(\.passed).count)/\(r.checks.count)"
            let rubric = r.rubricAverage.map { String(format: "%.1f", $0) } ?? "–"
            md += "| \(r.id) | \(r.passed ? "yes" : "**no**") | \(hard) | \(rubric) | \(r.toolCalls.joined(separator: ", ")) "
            md += "| \(r.modelCalls) | \(r.usage.inputTokens) | \(r.usage.outputTokens) | \(r.usage.reasoningTokens) | \(r.latencyMs) |\n"
        }
        let modelRuns = results.filter { $0.modelCalls > 0 }
        if !modelRuns.isEmpty {
            let n = Double(modelRuns.count)
            let avgIn = Double(modelRuns.map(\.usage.inputTokens).reduce(0, +)) / n
            let avgOut = Double(modelRuns.map(\.usage.outputTokens).reduce(0, +)) / n
            md += "\nAverage per answered question: \(Int(avgIn)) input, \(Int(avgOut)) output tokens, "
            md += "\(String(format: "%.1f", Double(modelRuns.map(\.modelCalls).reduce(0, +)) / n)) model calls.\n"
        }
        md += "\n## Failures and replies\n"
        for r in results {
            md += "\n### \(r.id)\n\n"
            if let e = r.error { md += "Error: \(e)\n\n" }
            for c in r.checks where !c.passed { md += "- Failed: \(c.name)\n" }
            for g in r.grades { md += "- \(g.score)/5 \(g.statement): \(g.note)\n" }
            md += "\n> " + r.reply.replacingOccurrences(of: "\n", with: "\n> ") + "\n"
        }
        return md
    }
}
