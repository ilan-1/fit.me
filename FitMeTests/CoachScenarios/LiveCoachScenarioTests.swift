import XCTest
@testable import FitMe

/// Coach scenarios against the real model, signed in on the simulator. Skipped unless
/// FITME_LIVE=1 (`TEST_RUNNER_FITME_LIVE=1`). FITME_SCENARIO=<id prefix> runs a subset.
/// Writes step-02-scenarios.json and .md to FITME_REPORT_DIR (or the temporary folder) and
/// prints the JSON between FITME-REPORT markers.
@MainActor
final class LiveCoachScenarioTests: XCTestCase {
    func testScenarios() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["FITME_LIVE"] == "1", "Live scenarios run only with FITME_LIVE=1.")
        let account = ChatGPTAccount()
        try XCTSkipUnless(account.isSignedIn, "Sign in with ChatGPT in the simulator app first.")
        CoachUsageLog.shared = CoachUsageLog(inMemory: true)

        let runner = CoachScenarioRunner(model: ChatGPTResponses(account: account, mode: "scenario"),
                                         grader: ChatGPTResponses(account: account, mode: "grader"))
        let filter = env["FITME_SCENARIO"]
        var results: [ScenarioResult] = []
        for s in CoachScenarioCatalog.all where filter == nil || s.id.hasPrefix(filter!) {
            let r = await runner.run(s)
            results.append(r)
            print("FITME-SCENARIO \(r.id) passed=\(r.passed) rubric=\(r.rubricAverage ?? -1) in=\(r.usage.inputTokens) out=\(r.usage.outputTokens)")
        }

        let dir = URL(fileURLWithPath: env["FITME_REPORT_DIR"] ?? NSTemporaryDirectory())
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let step = Int(env["FITME_STEP"] ?? "") ?? 5
        let name = String(format: "step-%02d-scenarios", step)
        let payload: [String: Any] = ["step": step, "model": account.activeModel, "prompt_version": CoachAgentPrompt.version,
                                      "scenarios": results.map(\.json)]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: dir.appendingPathComponent(name + ".json"))
        let md = CoachScenarioRunner.markdown(step: step, model: account.activeModel, results: results)
        try md.write(to: dir.appendingPathComponent(name + ".md"), atomically: true, encoding: .utf8)
        print("FITME-REPORT-BEGIN\n\(String(decoding: data, as: UTF8.self))\nFITME-REPORT-END")

        for r in results {
            for c in r.checks where !c.passed { XCTFail("\(r.id): \(c.name)") }
            if let e = r.error { XCTFail("\(r.id): \(e)") }
            if let avg = r.rubricAverage { XCTAssertGreaterThanOrEqual(avg, 4, "\(r.id) rubric") }
        }
    }
}
