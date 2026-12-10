import Foundation
import Security

/// Verifies an OpenID Connect ID token's RS256 signature against OpenAI's published keys.
enum IDTokenVerifier {
    struct JWK: Decodable {
        var kty: String
        var kid: String?
        var n: String?
        var e: String?
    }

    /// Throws unless the token is signed with RS256 by a key in `keys`.
    static func verify(_ idToken: String, keys: [JWK]) throws {
        let parts = idToken.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let headerData = ChatGPTAccount.base64URLDecode(String(parts[0])),
              let header = try? JSONSerialization.jsonObject(with: headerData) as? [String: Any],
              header["alg"] as? String == "RS256",
              let signature = ChatGPTAccount.base64URLDecode(String(parts[2])) else { throw failure }
        let kid = header["kid"] as? String
        let candidates = keys.filter { $0.kty == "RSA" && (kid == nil || $0.kid == kid) }
        let signed = Data("\(parts[0]).\(parts[1])".utf8)
        for jwk in candidates {
            guard let key = publicKey(jwk) else { continue }
            if SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, signed as CFData, signature as CFData, nil) {
                return
            }
        }
        throw failure
    }

    private static let failure = ChatGPTError.signInFailed("ChatGPT's identity couldn't be verified. Please sign in again.")

    /// An RSA public key from a JWK's modulus and exponent (PKCS#1 RSAPublicKey DER).
    static func publicKey(_ jwk: JWK) -> SecKey? {
        guard let nString = jwk.n, let eString = jwk.e,
              let n = ChatGPTAccount.base64URLDecode(nString),
              let e = ChatGPTAccount.base64URLDecode(eString) else { return nil }
        let der = sequence(integer(n) + integer(e))
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits as String: n.count * 8,
        ]
        return SecKeyCreateWithData(der as CFData, attributes as CFDictionary, nil)
    }

    private static func integer(_ bytes: Data) -> Data {
        var b = Data(bytes.drop { $0 == 0 })
        if b.isEmpty { b = Data([0]) }
        if b[b.startIndex] & 0x80 != 0 { b.insert(0, at: 0) }
        return Data([0x02]) + length(b.count) + b
    }

    private static func sequence(_ content: Data) -> Data {
        Data([0x30]) + length(content.count) + content
    }

    private static func length(_ n: Int) -> Data {
        if n < 0x80 { return Data([UInt8(n)]) }
        var bytes: [UInt8] = []
        var v = n
        while v > 0 { bytes.insert(UInt8(v & 0xFF), at: 0); v >>= 8 }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }
}
