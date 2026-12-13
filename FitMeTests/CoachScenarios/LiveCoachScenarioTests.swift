import XCTest
@testable import FitMe

/// Coach scenarios against the real model, signed in on the simulator. Skipped unless
/// FITME_LIVE=1 (`TEST_RUNNER_FITME_LIVE=1`). FITME_SCENARIO=<prefix,prefix> runs a subset.
/// Writes step-NN-scenarios.json and .md to FITME_REPORT_DIR (or the temporary folder) and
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
        // FITME_SCENARIO: comma-separated id prefixes.
        let prefixes = env["FITME_SCENARIO"].map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
        let dir = URL(fileURLWithPath: env["FITME_REPORT_DIR"] ?? NSTemporaryDirectory())
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let step = Int(env["FITME_STEP"] ?? "") ?? 7
        let name = String(format: "step-%02d-scenarios", step)

        var results: [ScenarioResult] = []
        var stoppedForLimit = false
        for s in CoachScenarioCatalog.all where prefixes == nil || prefixes!.contains(where: { s.id.hasPrefix($0) }) {
            let r = await runner.run(s)
            results.append(r)
            print("FITME-SCENARIO \(r.id) passed=\(r.passed) rubric=\(r.rubricAverage ?? -1) in=\(r.usage.inputTokens) out=\(r.usage.outputTokens)")
            // Written after every scenario, so a crash or a stop keeps what ran.
            try Self.writeReport(results, dir: dir, name: name, step: step, model: account.activeModel)
            if let e = r.error, Self.isUsageLimit(e) {
                stoppedForLimit = true
                print("FITME-SCENARIO stopped: ChatGPT usage limit reached after \(r.id)")
                break
            }
        }
        let data = try Self.writeReport(results, dir: dir, name: name, step: step, model: account.activeModel)
        print("FITME-REPORT-BEGIN\n\(String(decoding: data, as: UTF8.self))\nFITME-REPORT-END")
        if stoppedForLimit { XCTFail("Stopped early: the ChatGPT account reached its usage limit. Rerun the rest later.") }

        for r in results {
            for c in r.checks where !c.passed { XCTFail("\(r.id): \(c.name)") }
            if let e = r.error { XCTFail("\(r.id): \(e)") }
            if let avg = r.rubricAverage { XCTAssertGreaterThanOrEqual(avg, 4, "\(r.id) rubric") }
        }
    }

    nonisolated static func isUsageLimit(_ error: String) -> Bool {
        let e = error.lowercased()
        return e.contains("usage_limit") || e.contains("usage limit")
    }

    @discardableResult
    static func writeReport(_ results: [ScenarioResult], dir: URL, name: String, step: Int, model: String) throws -> Data {
        let payload: [String: Any] = ["step": step, "model": model, "prompt_version": CoachAgentPrompt.version,
                                      "scenarios": results.map(\.json)]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: dir.appendingPathComponent(name + ".json"))
        let md = CoachScenarioRunner.markdown(step: step, model: model, results: results)
        try md.write(to: dir.appendingPathComponent(name + ".md"), atomically: true, encoding: .utf8)
        return data
    }
}
