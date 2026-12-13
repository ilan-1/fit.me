import SwiftData
import XCTest
@testable import FitMe

/// The app's own pain and red-flag check (the in-workout Ask coach tests retired with it in step 8).
final class CoachSafetyTests: XCTestCase {
    func testKeywordSafety() {
        XCTAssertEqual(CoachSafety.classify("my shoulder hurts"), .pain)
        XCTAssertEqual(CoachSafety.classify("felt a sharp twinge"), .pain)
        XCTAssertEqual(CoachSafety.classify("I feel dizzy"), .redFlag)
        XCTAssertEqual(CoachSafety.classify("chest pain"), .redFlag)
        XCTAssertEqual(CoachSafety.classify("I managed 7"), .none)
        XCTAssertEqual(CoachSafety.classify("cable machine is busy"), .none)
        XCTAssertEqual(CoachSafety.classify("Something hurts."), .pain)
        XCTAssertEqual(CoachSafety.classify("Got 6, nothing left"), .none)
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
