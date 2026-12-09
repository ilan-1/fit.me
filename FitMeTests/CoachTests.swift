import SwiftData
import XCTest
@testable import FitMe

/// Returns a fixed JSON reply and records what it was sent.
private final class StubModel: CoachModel {
    var reply: String
    var lastInput: String?
    var calls = 0
    init(_ reply: String) { self.reply = reply }
    func complete(instructions: String, input: String, schema: [String: Any]) async throws -> String {
        calls += 1
        lastInput = input
        return reply
    }
}

@MainActor
final class CoachTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext!
    private var session: Session!
    private var press: ExerciseEntry!
    private var row: ExerciseEntry!

    override func setUp() async throws {
        let schema = Schema(JournalSchema.models)
        container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        context = container.mainContext
        let catalog = SampleData.makeCatalog()
        for exercise in catalog.values { context.insert(exercise) }
        context.insert(EquipmentProfile(name: "Gym", equipment: ["dumbbells", "cable", "bench", "bodyweight"],
                                        loadSteps: [LoadStep(equipment: "dumbbells", stepKg: 2), LoadStep(equipment: "cable", stepKg: 2.5)]))
        context.insert(Goal(statement: "Dumbbell shoulder press 20 kg × 10", exerciseKey: "db_shoulder_press",
                            targetLoadKg: 20, targetReps: 10, startDate: .now, reviewDate: .now.addingTimeInterval(86_400 * 30)))
        context.insert(Profile(aboutYou: "Trains twice a week.", experienceLevel: "6 months to 2 years"))
        session = SampleData.gym(context, catalog, date: .now, title: "Upper", plan: [
            .init(key: "db_shoulder_press", warmUps: [(8, 10)], working: Array(repeating: (20, 10), count: 3), rest: 90),
            .init(key: "seated_cable_row", warmUps: [], working: Array(repeating: (30, 10), count: 3), rest: 75),
        ])
        press = session.orderedEntries[0]
        row = session.orderedEntries[1]
        Journal(context: context).start(session)
    }

    private func conversation(_ json: String) -> (CoachConversation, StubModel) {
        let model = StubModel(json)
        return (CoachConversation(session: session, context: context, model: model), model)
    }

    private func changes() throws -> [ChangeRecord] {
        try context.fetch(FetchDescriptor<ChangeRecord>(sortBy: [SortDescriptor(\.at)]))
    }

    private static let managedSeven = """
    {"message":"Saved set 2 as 20 kg × 7. For the last set, pick one:","safety":"none",
     "options":[
      {"label":"Drop to 16 kg × 10","primary":true,"actions":[{"type":"revise_targets","entry_id":"e1","set_index":null,
        "set_indexes":[3],"warm_up":null,"actual_load_kg":null,"actual_reps":null,"reps_in_reserve":null,"target_load_kg":16,
        "target_reps":10,"new_exercise_key":null,"scope":null,"seconds":null,"keep":null,"day":null,"text":null,
        "reason":"Managed 7 of 10 on set 2"}]},
      {"label":"Keep 20 kg × 10","primary":false,"actions":[]}],
     "auto_actions":[{"type":"log_set","entry_id":"e1","set_index":2,"warm_up":false,"actual_load_kg":20,"actual_reps":7,
        "reps_in_reserve":null,"set_indexes":null,"target_load_kg":null,"target_reps":null,"new_exercise_key":null,
        "scope":null,"seconds":null,"keep":null,"day":null,"text":null,"reason":null}]}
    """

    // MARK: Request context

    func testRequestPutsGoalFirstAndCarriesTheSession() async throws {
        let (coach, model) = conversation(Self.managedSeven)
        await coach.ask(text: "I managed 7", chip: nil, current: press, restSecondsLeft: 40, recovery: RecoverySnapshot(sleepHours: 5.2))
        let input = try XCTUnwrap(model.lastInput)
        XCTAssertTrue(input.hasPrefix("{\"goal\":{"), input)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any])
        let request = try XCTUnwrap(json["request"] as? [String: Any])
        XCTAssertEqual(request["text"] as? String, "I managed 7")
        let now = try XCTUnwrap(json["now"] as? [String: Any])
        XCTAssertEqual(now["entry_id"] as? String, "e1")
        XCTAssertEqual(now["rest_seconds_left"] as? Int, 40)
        let recovery = try XCTUnwrap(json["load_and_recovery"] as? [String: Any])
        XCTAssertEqual(recovery["flags"] as? [String], [Metrics.RecoveryFlag.shortSleep.label])
        let today = try XCTUnwrap(json["today_session"] as? [String: Any])
        XCTAssertEqual((today["entries"] as? [Any])?.count, 2)
        XCTAssertNotNil(json["about_you"] as? [String: Any])
    }

    // MARK: Auto-save and tap

    func testReportedSetSavesAtOnceAndPlanChangeWaitsForTap() async throws {
        let (coach, _) = conversation(Self.managedSeven)
        await coach.ask(text: "I managed 7", chip: nil, current: press, restSecondsLeft: nil, recovery: RecoverySnapshot())
        let set2 = press.workingSets[1]
        XCTAssertEqual(set2.actualReps, 7)
        XCTAssertEqual(set2.targetReps, 10, "target stays beside the actual")
        XCTAssertEqual(set2.loggedVia, .coach)
        XCTAssertEqual(press.workingSets[2].targetLoadKg, 20, "no plan change before a tap")

        let turn = try XCTUnwrap(coach.turns.last)
        guard case .answered(let plan) = turn.status else { return XCTFail("no answer") }
        XCTAssertEqual(plan.options.count, 2)
        XCTAssertEqual(turn.autoNotes.count, 1)

        let effects = coach.choose(option: 0, in: turn.id)
        XCTAssertEqual(effects, [.refresh])
        XCTAssertEqual(press.workingSets[2].targetLoadKg, 16)
        XCTAssertEqual(press.workingSets[2].plannedLoadKg, 20)
        XCTAssertTrue(coach.choose(option: 1, in: turn.id).isEmpty, "an exchange applies once")

        let coachChanges = try changes().filter { $0.actor == .coach }
        XCTAssertEqual(coachChanges.map(\.journalAction), [.logSet, .reviseTargets])
        XCTAssertTrue(coachChanges.allSatisfy { $0.coachRequestID == turn.id })
    }

    // MARK: Validation

    private func validator(restricted: Set<String> = []) throws -> CoachValidator {
        let catalog = try context.fetch(FetchDescriptor<Exercise>())
        return CoachValidator(session: session, equipment: try context.fetch(FetchDescriptor<EquipmentProfile>()).first,
                              restrictedKeys: restricted,
                              catalog: Dictionary(uniqueKeysWithValues: catalog.map { ($0.key, $0) }))
    }

    func testLoadsSnapToEquipmentSteps() throws {
        let v = try validator()
        XCTAssertEqual(v.snap(17.1, for: press.performedExercise), 18)
        XCTAssertEqual(v.snap(31, for: row.performedExercise), 30)
        XCTAssertEqual(v.snap(12, for: SampleData.makeCatalog()["incline_push_up"]), 0)
        XCTAssertNil(v.snap(-5, for: press.performedExercise))
    }

    func testDoneSetsCannotGetNewTargetsAndBadOptionsAreHidden() throws {
        Journal(context: context).log(press.workingSets[0], loadKg: 20, reps: 10)
        let reply = CoachReply(message: "x", safety: .none, options: [
            .init(label: "Bad", primary: true, actions: [
                CoachAction(type: .reviseTargets, entryID: "e1", setIndexes: [1, 2], targetLoadKg: 18, targetReps: 10),
            ]),
            .init(label: "Unknown entry", primary: false, actions: [CoachAction(type: .extendRest, entryID: "e9", seconds: 30)]),
            .init(label: "Rest longer", primary: false, actions: [CoachAction(type: .extendRest, entryID: "e1", seconds: 30)]),
        ], autoActions: [CoachAction(type: .reviseTargets, entryID: "e1", targetLoadKg: 10, targetReps: 10)])
        let plan = try validator().validate(reply, current: press)
        XCTAssertEqual(plan.options.map(\.label), ["Rest longer"])
        XCTAssertTrue(plan.options[0].primary)
        XCTAssertTrue(plan.autoSteps.isEmpty, "only log_set may be automatic")
    }

    func testSwapsComeFromAlternativesWithinEquipment() throws {
        let reply = CoachReply(message: "x", safety: .none, options: [
            .init(label: "Row", primary: true, actions: [
                CoachAction(type: .swapExercise, entryID: "e2", targetLoadKg: 24, targetReps: 10, newExerciseKey: "one_arm_db_row", scope: "today"),
            ]),
            .init(label: "Squat", primary: false, actions: [
                CoachAction(type: .swapExercise, entryID: "e2", newExerciseKey: "goblet_squat", scope: "today"),
            ]),
        ], autoActions: [])
        let plan = try validator().validate(reply, current: row)
        XCTAssertEqual(plan.options.map(\.label), ["Row"])

        if case let .swap(entry, to, load, reps, scope, reason) = plan.options[0].steps[0] {
            Journal(context: context).swap(entry, to: to, loadKg: load, reps: reps, scope: scope, reason: reason, coachRequestID: nil)
        }
        XCTAssertEqual(row.performedExercise?.key, "one_arm_db_row")
        XCTAssertEqual(row.plannedExercise?.key, "seated_cable_row", "the plan keeps what was planned")
        XCTAssertEqual(row.workingSets.map(\.targetLoadKg), [24, 24, 24])
    }

    func testRestrictedExerciseCannotBeLoadedUp() throws {
        let reply = CoachReply(message: "x", safety: .none, options: [
            .init(label: "Heavier", primary: true, actions: [CoachAction(type: .reviseTargets, entryID: "e1", targetLoadKg: 22, targetReps: 10)]),
            .init(label: "Lighter", primary: false, actions: [CoachAction(type: .reviseTargets, entryID: "e1", targetLoadKg: 16, targetReps: 10)]),
        ], autoActions: [])
        let plan = try validator(restricted: ["db_shoulder_press"]).validate(reply, current: press)
        XCTAssertEqual(plan.options.map(\.label), ["Lighter"])
    }

    func testShortenSkipsSetsAsShortOnTime() async throws {
        let json = """
        {"message":"Two sets of press, one row.","safety":"none","auto_actions":[],"options":[{"label":"Short finish","primary":true,
        "actions":[{"type":"shorten_session","keep":[{"entry_id":"e1","sets":2},{"entry_id":"e2","sets":1}],"entry_id":null,
        "set_index":null,"set_indexes":null,"warm_up":null,"actual_load_kg":null,"actual_reps":null,"reps_in_reserve":null,
        "target_load_kg":null,"target_reps":null,"new_exercise_key":null,"scope":null,"seconds":null,"day":null,"text":null,"reason":null}]},
        {"label":"End now","primary":false,"actions":[{"type":"end_session","reason":"Short on time","keep":null,"entry_id":null,
        "set_index":null,"set_indexes":null,"warm_up":null,"actual_load_kg":null,"actual_reps":null,"reps_in_reserve":null,
        "target_load_kg":null,"target_reps":null,"new_exercise_key":null,"scope":null,"seconds":null,"day":null,"text":null}]}]}
        """
        let (coach, _) = conversation(json)
        await coach.ask(text: nil, chip: .shortOnTime, current: press, restSecondsLeft: nil, recovery: RecoverySnapshot())
        let turn = try XCTUnwrap(coach.turns.last)
        coach.choose(option: 0, in: turn.id)
        XCTAssertEqual(press.workingSets.map(\.status), [.toDo, .toDo, .skipped])
        XCTAssertEqual(row.workingSets.map(\.status), [.toDo, .skipped, .skipped])
        XCTAssertEqual(row.workingSets[1].skipReason, .shortOnTime)
    }

    func testEndSessionAsksTheScreenToFinish() async throws {
        let reply = CoachReply(message: "x", safety: .none, options: [
            .init(label: "End now", primary: true, actions: [CoachAction(type: .endSession, reason: "Short on time")]),
        ], autoActions: [])
        let data = try JSONEncoder().encode(reply)
        let (coach, _) = conversation(String(decoding: data, as: UTF8.self))
        await coach.ask(text: "I have to go", chip: nil, current: press, restSecondsLeft: nil, recovery: RecoverySnapshot())
        let turn = try XCTUnwrap(coach.turns.last)
        XCTAssertEqual(coach.choose(option: 0, in: turn.id), [.finish(.shortOnTime, note: "Short on time")])
        XCTAssertEqual(session.status, .inProgress, "the finish sheet ends it, after asking for effort")
    }

    // MARK: Safety

    func testKeywordSafety() {
        XCTAssertEqual(CoachSafety.classify("my shoulder hurts"), .pain)
        XCTAssertEqual(CoachSafety.classify("felt a sharp twinge"), .pain)
        XCTAssertEqual(CoachSafety.classify("I feel dizzy"), .redFlag)
        XCTAssertEqual(CoachSafety.classify("chest pain"), .redFlag)
        XCTAssertEqual(CoachSafety.classify("I managed 7"), .none)
        XCTAssertEqual(CoachSafety.classify("cable machine is busy"), .none)
    }

    func testPainNeverCallsTheModelAndStopsTheExercise() async throws {
        let (coach, model) = conversation(Self.managedSeven)
        await coach.ask(text: nil, chip: .somethingHurts, current: press, restSecondsLeft: nil, recovery: RecoverySnapshot())
        XCTAssertEqual(model.calls, 0)
        let turn = try XCTUnwrap(coach.turns.last)
        guard case .answered(let plan) = turn.status else { return XCTFail("no answer") }
        XCTAssertEqual(plan.message, CoachSafety.painMessage)
        XCTAssertEqual(plan.options.map(\.label), ["Stop this exercise", "End workout", "It was effort, not pain"])
        XCTAssertFalse(plan.options.flatMap(\.steps).contains { if case .reviseTargets = $0 { return true } else { return false } },
                       "never offers a lighter load")

        coach.choose(option: 0, in: turn.id)
        XCTAssertTrue(press.orderedSets.allSatisfy { $0.status == .skipped && $0.skipReason == .pain })
        let restrictions = try context.fetch(FetchDescriptor<Restriction>())
        XCTAssertEqual(restrictions.map(\.exerciseKey), ["db_shoulder_press"])
    }

    func testModelPainFlagReplacesItsOptionsAndDropsAutoSaves() throws {
        let reply = CoachReply(message: "Try 16 kg instead", safety: .pain, options: [
            .init(label: "Go lighter", primary: true, actions: [CoachAction(type: .reviseTargets, entryID: "e1", targetLoadKg: 16, targetReps: 10)]),
        ], autoActions: [CoachAction(type: .logSet, entryID: "e1", setIndex: 1, actualLoadKg: 20, actualReps: 5)])
        let plan = try validator().validate(reply, current: press)
        XCTAssertEqual(plan.message, CoachSafety.painMessage)
        XCTAssertFalse(plan.options.contains { $0.label == "Go lighter" })
        XCTAssertTrue(plan.autoSteps.isEmpty)
    }

    func testRedFlagOffersNoTrainingOptions() async throws {
        let (coach, model) = conversation(Self.managedSeven)
        await coach.ask(text: "I feel dizzy and my chest is tight", chip: nil, current: press, restSecondsLeft: nil, recovery: RecoverySnapshot())
        XCTAssertEqual(model.calls, 0)
        guard case .answered(let plan) = try XCTUnwrap(coach.turns.last).status else { return XCTFail("no answer") }
        XCTAssertEqual(plan.safety, .redFlag)
        XCTAssertEqual(plan.options.map(\.label), ["End workout"])
    }

    // MARK: Parsing

    func testReplyParsingToleratesFences() throws {
        let reply = try CoachReply.parse("```json\n" + Self.managedSeven + "\n```")
        XCTAssertEqual(reply.autoActions.first?.actualReps, 7)
        XCTAssertThrowsError(try CoachReply.parse("not json"))
    }

    func testSchemaIsStrict() throws {
        let schema = CoachPrompt.schema
        XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: schema))
    }
}

final class ChatGPTTests: XCTestCase {
    func testStreamCollectsTextUntilCompleted() throws {
        var parser = SSEParser()
        XCTAssertNil(try parser.consume("event: response.output_text.delta"))
        XCTAssertNil(try parser.consume(#"data: {"type":"response.output_text.delta","delta":"FITME"}"#))
        XCTAssertNil(try parser.consume(#"data: {"type":"response.output_text.delta","delta":"_OK"}"#))
        XCTAssertEqual(try parser.consume(#"data: {"type":"response.completed","response":{}}"#), "FITME_OK")
    }

    func testStreamFailureMapsUsageLimit() {
        var parser = SSEParser()
        XCTAssertThrowsError(try parser.consume(
            #"data: {"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"limit"}}}"#
        )) { XCTAssertEqual($0 as? ChatGPTError, .usageLimit) }
    }

    func testModelListKeepsListedOnly() {
        let json: [String: Any] = ["models": [
            ["slug": "gpt-6.2-sol", "display_name": "GPT-6.2 Sol", "visibility": "list"],
            ["slug": "hidden", "display_name": "Hidden", "visibility": "hide"],
        ]]
        XCTAssertEqual(ChatGPTAccount.parseModels(json), [ChatGPTModel(slug: "gpt-6.2-sol", displayName: "GPT-6.2 Sol")])
    }

    private func idToken(_ claims: [String: Any]) -> String {
        let header = ChatGPTAccount.base64URL(try! JSONSerialization.data(withJSONObject: ["alg": "RS256"]))
        let body = ChatGPTAccount.base64URL(try! JSONSerialization.data(withJSONObject: claims))
        return "\(header).\(body).sig"
    }

    func testIdentityClaimsAreChecked() throws {
        let good: [String: Any] = ["iss": "https://auth.openai.com", "aud": "oaiapp_1", "sub": "user-1",
                                   "exp": Date.now.timeIntervalSince1970 + 600, "nonce": "n1", "email": "a@b.c"]
        let id = try ChatGPTAccount.checkIdentity(idToken(good), clientID: "oaiapp_1", nonce: "n1")
        XCTAssertEqual(id.subject, "user-1")
        XCTAssertThrowsError(try ChatGPTAccount.checkIdentity(idToken(good), clientID: "oaiapp_2", nonce: "n1"))
        XCTAssertThrowsError(try ChatGPTAccount.checkIdentity(idToken(good), clientID: "oaiapp_1", nonce: "other"))
        var expired = good
        expired["exp"] = Date.now.timeIntervalSince1970 - 60
        XCTAssertThrowsError(try ChatGPTAccount.checkIdentity(idToken(expired), clientID: "oaiapp_1", nonce: "n1"))
    }

    func testSignatureVerificationRejectsForgery() throws {
        // A real RSA key signs; a JWK built from it verifies, a different key does not.
        let attrs: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits as String: 2048]
        let priv = try XCTUnwrap(SecKeyCreateRandomKey(attrs as CFDictionary, nil))
        let pub = try XCTUnwrap(SecKeyCopyPublicKey(priv))
        let der = try XCTUnwrap(SecKeyCopyExternalRepresentation(pub, nil) as Data?)
        let (n, e) = try XCTUnwrap(Self.parseRSAPublicKey(der))
        let header = ChatGPTAccount.base64URL(try JSONSerialization.data(withJSONObject: ["alg": "RS256", "kid": "k1"]))
        let body = ChatGPTAccount.base64URL(Data(#"{"sub":"x"}"#.utf8))
        let input = Data("\(header).\(body)".utf8)
        let sig = try XCTUnwrap(SecKeyCreateSignature(priv, .rsaSignatureMessagePKCS1v15SHA256, input as CFData, nil) as Data?)
        let token = "\(header).\(body).\(ChatGPTAccount.base64URL(sig))"
        let jwk = IDTokenVerifier.JWK(kty: "RSA", kid: "k1", n: ChatGPTAccount.base64URL(n), e: ChatGPTAccount.base64URL(e))
        XCTAssertNoThrow(try IDTokenVerifier.verify(token, keys: [jwk]))
        XCTAssertThrowsError(try IDTokenVerifier.verify(token + "x", keys: [jwk]))
    }

    func testPKCEChallengeMatchesRFC7636Example() {
        XCTAssertEqual(ChatGPTAccount.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
                       "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    /// Reads n and e from a PKCS#1 RSAPublicKey DER.
    private static func parseRSAPublicKey(_ der: Data) -> (Data, Data)? {
        var bytes = [UInt8](der)
        var i = 0
        func length() -> Int {
            let first = Int(bytes[i]); i += 1
            if first < 0x80 { return first }
            var n = 0
            for _ in 0..<(first & 0x7F) { n = (n << 8) | Int(bytes[i]); i += 1 }
            return n
        }
        guard bytes[i] == 0x30 else { return nil }
        i += 1; _ = length()
        guard bytes[i] == 0x02 else { return nil }
        i += 1; let nl = length(); let n = Data(bytes[i..<(i + nl)]); i += nl
        guard bytes[i] == 0x02 else { return nil }
        i += 1; let el = length(); let e = Data(bytes[i..<(i + el)])
        bytes = []
        return (n, e)
    }
}
