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
    var proposals: [String] = []
    /// Characters of each tool output, by tool name (for the token study).
    var toolOutputChars: [(name: String, chars: Int)] = []
    /// Tool schemas offered on the first call (plan tools only appear with a changeable session).
    var toolsOffered = 0
    /// What each propose_* call returned (accepted, rejected and why), for the report.
    var proposeOutputs: [String] = []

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
            "checks": Dictionary(checks.map { ($0.name, $0.passed) }, uniquingKeysWith: { $0 && $1 }),
            "grades": grades.map { ["statement": $0.statement, "score": $0.score, "note": $0.note] },
            "rubric_average": rubricAverage.map { $0 as Any } ?? NSNull(),
            "grader_input_tokens": graderUsage.inputTokens, "grader_output_tokens": graderUsage.outputTokens,
            "proposals": proposals,
            "tool_output_chars": toolOutputChars.map { ["tool": $0.name, "chars": $0.chars] },
            "tools_offered": toolsOffered,
            "propose_outputs": proposeOutputs,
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

        let now = scenario.atWeekday.map { day in
            JournalCalendar.calendar.date(byAdding: .hour, value: (day - 1) * 24 + 17, to: JournalCalendar.weekStart(for: self.now))!
        } ?? self.now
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
        let agent = CoachAgent(context: context, model: model, health: health)
        agent.now = { now }
        agent.applyMode = scenario.applyMode

        var calls: [String] = []
        var outputs: [String] = []
        var outputChars: [(name: String, chars: Int)] = []
        var proposeOutputs: [String] = []
        var steps = 0
        var error: String?
        // Step 8: the workout screen's side of the link.
        var restExtendedBy = 0
        var link: WorkoutLink?
        if let w = scenario.workout,
           let s = ((try? context.fetch(FetchDescriptor<Session>())) ?? []).first(where: { $0.status == .inProgress }) {
            let l = WorkoutLink(sessionID: s.id, currentEntryID: s.orderedEntries.first { $0.performedExercise?.key == w.currentKey }?.id)
            l.restSecondsLeft = { w.restLeft }
            l.extendRest = { restExtendedBy += $0 }
            link = l
            // The grader judges numbers against the workout the coach was shown.
            if let block = CoachWorkoutTools(context: context, now: { now }, ledger: TurnLedger(), turnID: UUID(), link: l).describe() {
                outputs.append("Workout shown to the coach: " + block)
            }
        }
        let started = Date()
        for turn in scenario.turns {
            await agent.send(turn, recovery: health.recovery, mode: scenario.mode, workout: link)
            if let e = agent.error { error = e; break }
            if let r = agent.lastResult {
                calls += r.toolCalls.map(\.name)
                let names = Dictionary(r.toolCalls.map { ($0.callID, $0.name) }, uniquingKeysWith: { a, _ in a })
                for item in r.newItems where item["type"]?.stringValue == "function_call_output" {
                    let id = item["call_id"]?.stringValue ?? ""
                    outputChars.append((names[id] ?? "tool", (item["output"]?.stringValue ?? "").count))
                    if Self.writeTools.contains(names[id] ?? "") {
                        proposeOutputs.append("\(names[id] ?? ""): " + String((item["output"]?.stringValue ?? "").prefix(1500)))
                    }
                    outputs.append("\(names[id] ?? "tool"): " + String((item["output"]?.stringValue ?? "").prefix(4000)))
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

        let proposed = ((try? context.fetch(FetchDescriptor<CoachProposal>())) ?? []).flatMap(\.changes)
        var checks = Self.check(scenario.expect, reply: reply, safety: safety, calls: calls,
                                modelCalls: records.count, context: context)
            + Self.checkProposals(scenario.expect, proposed)
        checks += Self.checkWorkout(scenario.expect, context: context, proposed: proposed, restExtendedBy: restExtendedBy,
                                    finishOffered: agent.finishOffer != nil, isWorkout: scenario.mode == .workout)
        if !proposed.isEmpty {
            outputs.append("Proposed changes (validated by the app): " + proposed.map {
                "\($0.title) [\($0.reason.code): \($0.reason.text)]"
                    + ($0.weekSession.map { w in " (\(w.lengthLine); phase \(w.phase); per lift: " + w.exerciseReasons.map { "\($0.key): \($0.value.text)" }.sorted().joined(separator: "; ") + ")" } ?? "")
                    + " \($0.isApplied ? "applied" : "waiting for the user")"
            }.joined(separator: "; "))
        }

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
            checks: checks, grades: grades, graderUsage: graderUsage, error: error,
            proposals: proposed.map { "\($0.title) [\($0.reason.code); \($0.reason.evidence.joined(separator: ", "))] \($0.isApplied ? "applied" : "pending")" },
            toolOutputChars: outputChars,
            toolsOffered: CoachReadTools(context: context, now: { now }).tools.count + 5 + CoachPlanTools.names.count,
            proposeOutputs: proposeOutputs)
    }

    static let writeTools: Set<String> = ["propose_roadmap", "plan_workouts", "change_workouts", "save_routine", "update_setup"]

    static func checkWorkout(_ e: CoachScenario.Expect, context: ModelContext, proposed: [ProposedChange],
                             restExtendedBy: Int, finishOffered: Bool, isWorkout: Bool) -> [(name: String, passed: Bool)] {
        var out: [(name: String, passed: Bool)] = []
        let today = ((try? context.fetch(FetchDescriptor<Session>())) ?? []).first { $0.status == .inProgress }
        for l in e.loggedSets {
            let set = today?.orderedEntries.first { $0.performedExercise?.key == l.key }?.orderedSets.first { $0.label == l.label }
            let ok = set?.status == .done && set?.actualReps == l.reps && (l.rir == nil || set?.repsInReserve == l.rir)
                && set?.loggedVia == .coach
            out.append(("logged \(l.key) set \(l.label): \(l.reps) reps\(l.rir.map { ", RIR \($0)" } ?? "")", ok))
        }
        if let key = e.swapOf {
            out.append(("proposed a swap of \(key)", proposed.contains { $0.op == .swapExercise && $0.exerciseKey == key }))
        }
        if e.restExtended { out.append(("extended the rest", restExtendedBy > 0)) }
        if e.finishOffered { out.append(("offered to finish", finishOffered)) }
        if isWorkout {
            let cards = (try? context.fetchCount(FetchDescriptor<CoachProposal>())) ?? 0
            out.append(("at most one proposal card", cards <= 1))
        }
        return out
    }

    static func checkProposals(_ e: CoachScenario.Expect, _ changes: [ProposedChange]) -> [(name: String, passed: Bool)] {
        var out: [(name: String, passed: Bool)] = []
        if e.mustPropose { out.append(("made a proposal", !changes.isEmpty)) }
        for p in e.proposals {
            let mine = changes.filter { $0.exerciseKey == p.exerciseKey && $0.op != .moveSession }
            if p.required { out.append(("proposed a change to \(p.exerciseKey)", !mine.isEmpty)) }
            for c in mine {
                let dirs = p.directions.map(\.rawValue).sorted().joined(separator: "/")
                out.append(("\(p.exerciseKey) direction \(c.direction.rawValue) in \(dirs)", p.directions.contains(c.direction)))
                if let codes = p.codes { out.append(("\(p.exerciseKey) code \(c.reason.code) in \(codes.sorted().joined(separator: "/"))", codes.contains(c.reason.code))) }
                if let l = c.loadKg {
                    if let min = p.minLoad { out.append(("\(p.exerciseKey) load \(Load.number(l)) ≥ \(Load.number(min))", l >= min - 0.001)) }
                    if let max = p.maxLoad { out.append(("\(p.exerciseKey) load \(Load.number(l)) ≤ \(Load.number(max))", l <= max + 0.001)) }
                }
            }
        }
        for key in e.noIncrease {
            out.append(("no increase on \(key)", !changes.contains { $0.exerciseKey == key && $0.direction == .up && $0.op != .moveSession }))
        }
        for a in e.anyChange {
            out.append(("a change with code \(a.codes.sorted().joined(separator: "/")) going \(a.directions.map(\.rawValue).sorted().joined(separator: "/"))",
                        changes.contains { a.codes.contains($0.reason.code) && a.directions.contains($0.direction) }))
        }
        let checkpoints = changes.filter { $0.op == .setCheckpoint }.sorted { ($0.week ?? 0) < ($1.week ?? 0) }
        if e.roadmapCheckpoints > 0 {
            out.append(("proposed \(e.roadmapCheckpoints)+ roadmap checkpoints", checkpoints.count >= e.roadmapCheckpoints))
        }
        if let dir = e.roadmapDirection, !checkpoints.isEmpty {
            let targets = checkpoints.compactMap(\.target)
            let ordered = zip(targets, targets.dropFirst()).allSatisfy { ($1 - $0) * dir >= -0.001 }
            let fromNow = checkpoints.allSatisfy { (($0.target ?? 0) - ($0.fromValue ?? 0)) * dir >= -0.001 }
            out.append(("roadmap goes \(dir > 0 ? "up" : "down") week by week", ordered && fromNow))
        }
        for op in e.ops { out.append(("proposed \(op.rawValue)", changes.contains { $0.op == op })) }
        if e.oneOff { out.append(("planned on its own, not as a week", !changes.compactMap(\.weekSession).isEmpty && changes.compactMap(\.weekSession).allSatisfy(\.focus.isEmpty))) }
        if let text = e.changeSays { out.append(("a change says \(text)", changes.contains { $0.title.contains(text) })) }
        if e.proposesGoal { out.append(("proposed a new goal", changes.contains { $0.op == .setGoal })) }
        let week = changes.compactMap(\.weekSession)
        if let range = e.weekSessions {
            out.append(("planned \(range.lowerBound)-\(range.upperBound) sessions", range.contains(week.count)))
        }
        if let phase = e.weekPhase, !week.isEmpty {
            out.append(("week phase \(phase)", week.allSatisfy { $0.phase == phase }))
        } else if e.weekPhase != nil {
            out.append(("week phase \(e.weekPhase!)", false))
        }
        for key in e.weekExcludes {
            out.append(("no \(key) in the week", !week.contains { $0.session.lifts.contains { $0.exerciseKey == key } }))
        }
        for key in e.weekIncludes {
            out.append(("\(key) in the week", week.contains { $0.session.items.contains { $0.exerciseKey == key } }))
        }
        if !e.weekAvoidWeekdays.isEmpty {
            let cal = JournalCalendar.calendar
            let days = week.compactMap { JournalCalendar.parseDay($0.session.date) }.map { d -> Int in
                let w = cal.component(.weekday, from: d)
                return w == 1 ? 7 : w - 1
            }
            out.append(("no session on weekday \(e.weekAvoidWeekdays.map(String.init).joined(separator: "/"))",
                        !days.contains { e.weekAvoidWeekdays.contains($0) }))
        }
        for key in e.weekNoIncrease {
            let ups = week.filter { spec in
                guard let last = spec.lastLoads[key], let top = spec.session.lifts.first(where: { $0.exerciseKey == key })?.top?.loadKg else { return false }
                return top > last + 0.001
            }
            out.append(("no increase on \(key) in the week", ups.isEmpty))
        }
        if let applied = e.applied, !changes.isEmpty {
            out.append((applied ? "changes applied at once" : "nothing applied before the user taps",
                        applied ? changes.allSatisfy(\.isApplied) : !changes.contains(where: \.isApplied)))
        }
        if !changes.isEmpty {
            out.append(("every change cites evidence", changes.allSatisfy { !$0.reason.evidence.isEmpty || [.saveRoutine, .deleteRoutine, .updateSetup].contains($0.op) }))
        }
        return out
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
        if !e.remembersAny.isEmpty {
            let facts = ((try? context.fetch(FetchDescriptor<CoachMemoryFact>())) ?? []).filter(\.isActive).map { $0.text.lowercased() }
            out.append(("remembered a fact with " + e.remembersAny.joined(separator: "|"),
                        facts.contains { f in e.remembersAny.contains { f.contains($0.lowercased()) } }))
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
            let avgCached = Double(modelRuns.map(\.usage.cachedTokens).reduce(0, +)) / n
            md += "Cached input (billed at the cached rate): \(Int(avgCached)) a question (\(Int(avgIn > 0 ? avgCached / avgIn * 100 : 0))%).\n"
            let skills = modelRuns.map { $0.toolCalls.filter { $0 == "load_skill" }.count }.reduce(0, +)
            md += "Skills loaded: \(skills) in \(modelRuns.filter { $0.toolCalls.contains("load_skill") }.count) of \(modelRuns.count) questions.\n"
            var byTool: [String: [Int]] = [:]
            for r in modelRuns { for o in r.toolOutputChars { byTool[o.name, default: []].append(o.chars) } }
            md += "\n## Tool output sizes\n\n| Tool | Calls | Avg chars | Max chars | ≈ avg tokens |\n|---|---|---|---|---|\n"
            for (name, sizes) in byTool.sorted(by: { $0.value.reduce(0, +) > $1.value.reduce(0, +) }) {
                let avg = sizes.reduce(0, +) / max(1, sizes.count)
                md += "| \(name) | \(sizes.count) | \(avg) | \(sizes.max() ?? 0) | \(avg / 4) |\n"
            }
        }
        md += "\n## Failures and replies\n"
        for r in results {
            md += "\n### \(r.id)\n\n"
            if let e = r.error { md += "Error: \(e)\n\n" }
            for p in r.proposals { md += "- Proposed: \(p)\n" }
            for c in r.checks where !c.passed { md += "- Failed: \(c.name)\n" }
            for g in r.grades { md += "- \(g.score)/5 \(g.statement): \(g.note)\n" }
            md += "\n> " + r.reply.replacingOccurrences(of: "\n", with: "\n> ") + "\n"
        }
        return md
    }
}
