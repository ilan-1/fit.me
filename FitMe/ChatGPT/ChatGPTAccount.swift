import AuthenticationServices
import CryptoKit
import Foundation
import Observation
import UIKit

/// A model the signed-in ChatGPT account can use.
struct ChatGPTModel: Codable, Hashable, Identifiable {
    var slug: String
    var displayName: String
    var id: String { slug }
}

/// Sign in with ChatGPT. The user authorizes Fit.me in the browser and the coach
/// then runs on their ChatGPT plan. There is no API key: OpenAI registers the app
/// on first sign-in (personal and open-source flow) and issues tokens that the
/// app keeps in the Keychain and refreshes on its own.
///
/// Flow per OpenAI's docs: OIDC authorization code with PKCE (S256), a loopback
/// redirect on 127.0.0.1, then `store: false`, `stream: true` Responses calls.
@MainActor
@Observable
final class ChatGPTAccount {
    enum State: Equatable {
        case signedOut
        case signingIn
        case signedIn
    }

    struct Credentials: Codable, Equatable {
        var clientID: String
        var accessToken: String
        var refreshToken: String?
        var expiresAt: Date
        var scopes: [String]
        var subject: String
        var email: String?
        var name: String?
    }

    nonisolated static let issuer = "https://auth.openai.com"
    nonisolated static let resource = "https://api.openai.com/v1"
    nonisolated static let scopes = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    nonisolated static let appName = "Fit.me"
    /// The model the coach uses until the user picks another, when the account offers it.
    nonisolated static let preferredDefaultModel = "gpt-6.2-sol"

    private static let credentialsAccount = "credentials"
    /// Kept apart from the credentials so a failed code exchange never registers the app twice.
    private static let clientIDAccount = "client_id"
    private static let modelKey = "coach.model"

    private(set) var state: State = .signedOut
    private(set) var credentials: Credentials?
    private(set) var models: [ChatGPTModel] = []
    var lastError: String?

    /// The slug the user picked in Settings, or nil for the default.
    var selectedModel: String? {
        didSet { UserDefaults.standard.set(selectedModel, forKey: Self.modelKey) }
    }

    /// The model requests use: the user's pick, else the preferred default, else the first listed.
    var activeModel: String {
        if let selectedModel { return selectedModel }
        if models.isEmpty || models.contains(where: { $0.slug == Self.preferredDefaultModel }) {
            return Self.preferredDefaultModel
        }
        return models[0].slug
    }

    var isSignedIn: Bool { credentials != nil }
    var hasPlanUsage: Bool { credentials?.scopes.contains("chatgpt.tokens.use.direct") ?? false }

    private var refreshTask: Task<Credentials, Error>?
    private var authSession: ASWebAuthenticationSession?
    private let anchor = PresentationAnchor()
    let urlSession: URLSession

    init(urlSession: URLSession = .shared) {
        self.urlSession = urlSession
        selectedModel = UserDefaults.standard.string(forKey: Self.modelKey)
        if let data = Keychain.read(Self.credentialsAccount),
           let saved = try? JSONDecoder().decode(Credentials.self, from: data) {
            credentials = saved
            state = .signedIn
        }
    }

    // MARK: Sign in

    func signIn() async {
        guard state != .signingIn else { return }
        state = .signingIn
        lastError = nil
        do {
            let creds = try await authorize()
            save(creds)
            state = .signedIn
            await loadModels()
        } catch {
            state = credentials == nil ? .signedOut : .signedIn
            if (error as? ChatGPTError) != .cancelled {
                lastError = error.localizedDescription
            }
        }
    }

    func signOut() async {
        let token = credentials?.refreshToken
        let clientID = credentials?.clientID
        Keychain.delete(Self.credentialsAccount)
        credentials = nil
        models = []
        state = .signedOut
        // Best effort: revoke the renewable session so it disappears from ChatGPT Settings.
        if let token, let clientID, let endpoint = try? await discovery().revocationEndpoint {
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.form(["token": token, "token_type_hint": "refresh_token", "client_id": clientID])
            _ = try? await urlSession.data(for: request)
        }
    }

    private func authorize() async throws -> Credentials {
        let state = Self.randomValue()
        let nonce = Self.randomValue()
        let verifier = Self.randomValue()
        let provider = try await discovery()
        let savedClientID = Keychain.read(Self.clientIDAccount).flatMap { String(data: $0, encoding: .utf8) }

        let listener = try LoopbackListener(expectedState: state)
        defer { listener.stop() }
        let redirectURI = try await listener.start()

        var components = URLComponents(url: provider.authorizationEndpoint, resolvingAgainstBaseURL: false)!
        var items: [URLQueryItem] = [
            .init(name: "client_id", value: savedClientID ?? "dynamic_agent_client"),
            .init(name: "response_type", value: "code"),
            .init(name: "redirect_uri", value: redirectURI),
            .init(name: "scope", value: Self.scopes),
            .init(name: "resource", value: Self.resource),
            .init(name: "state", value: state),
            .init(name: "nonce", value: nonce),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "code_challenge", value: Self.challenge(for: verifier)),
        ]
        if savedClientID == nil { items.append(.init(name: "agent_name_hint", value: Self.appName)) }
        if let email = credentials?.email { items.append(.init(name: "login_hint", value: email)) }
        components.queryItems = items
        guard let url = components.url else { throw ChatGPTError.signInFailed("Bad sign-in address.") }

        // The browser sheet never sees this scheme: the redirect goes to the loopback
        // listener, which then closes the sheet. The handler only runs if the user closes it.
        let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "fitme-signin") { _, _ in
            listener.cancel()
        }
        session.presentationContextProvider = anchor
        session.prefersEphemeralWebBrowserSession = false
        authSession = session
        guard session.start() else { throw ChatGPTError.signInFailed("The sign-in page couldn't open.") }
        defer {
            session.cancel()
            authSession = nil
        }

        let callback = try await listener.callback()
        let query = Dictionary((callback.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { first, _ in first }
        if let error = query["error"] {
            throw error == "access_denied" ? ChatGPTError.cancelled : ChatGPTError.signInFailed(query["error_description"] ?? error)
        }
        guard let code = query["code"], !code.isEmpty else { throw ChatGPTError.signInFailed("No authorization code came back.") }
        let clientID = query["client_id"] ?? savedClientID
        guard let clientID, clientID != "dynamic_agent_client",
              clientID.range(of: "^[A-Za-z0-9_-]{1,200}$", options: .regularExpression) != nil else {
            throw ChatGPTError.signInFailed("ChatGPT didn't finish registering Fit.me.")
        }
        // Keep the issued client before the one-time code exchange, so a retry reuses it.
        Keychain.write(Data(clientID.utf8), for: Self.clientIDAccount)

        let data = try await tokenRequest([
            "grant_type": "authorization_code",
            "client_id": clientID,
            "code": code,
            "code_verifier": verifier,
            "redirect_uri": redirectURI,
            "resource": Self.resource,
        ], endpoint: provider.tokenEndpoint)
        guard let idToken = data["id_token"] as? String else {
            throw ChatGPTError.signInFailed("ChatGPT didn't return an identity.")
        }
        try await verifySignature(idToken, provider: provider)
        let identity = try Self.checkIdentity(idToken, clientID: clientID, nonce: nonce)
        if let previous = credentials, previous.subject != identity.subject {
            throw ChatGPTError.signInFailed("That's a different ChatGPT account. Sign out first to switch.")
        }
        return try Self.credentials(from: data, clientID: clientID, identity: identity, previous: nil)
    }

    // MARK: Tokens

    /// A fresh access token, refreshed a minute before it expires. Concurrent callers share one refresh.
    func accessToken() async throws -> String {
        guard let creds = credentials else { throw ChatGPTError.notSignedIn }
        if creds.expiresAt.timeIntervalSinceNow > 60 { return creds.accessToken }
        if let refreshTask { return try await refreshTask.value.accessToken }
        let task = Task { try await self.refresh(creds) }
        refreshTask = task
        defer { refreshTask = nil }
        do {
            let fresh = try await task.value
            save(fresh)
            return fresh.accessToken
        } catch let error as ChatGPTError where error == .expired {
            Keychain.delete(Self.credentialsAccount)
            credentials = nil
            state = .signedOut
            throw error
        }
    }

    /// Call after a 401 so the next request refreshes.
    func markAccessTokenStale() {
        guard var creds = credentials else { return }
        creds.expiresAt = .distantPast
        credentials = creds
    }

    private func refresh(_ creds: Credentials) async throws -> Credentials {
        guard let refreshToken = creds.refreshToken else { throw ChatGPTError.expired }
        let provider = try await discovery()
        var data = try await tokenRequest([
            "grant_type": "refresh_token",
            "client_id": creds.clientID,
            "refresh_token": refreshToken,
            "resource": Self.resource,
        ], endpoint: provider.tokenEndpoint)
        // OAuth may omit scope on refresh when it is unchanged.
        if data["scope"] == nil { data["scope"] = creds.scopes.joined(separator: " ") }
        var identity = Identity(subject: creds.subject, email: creds.email, name: creds.name)
        if let idToken = data["id_token"] as? String {
            try await verifySignature(idToken, provider: provider)
            identity = try Self.checkIdentity(idToken, clientID: creds.clientID, nonce: nil)
            guard identity.subject == creds.subject else { throw ChatGPTError.expired }
        }
        return try Self.credentials(from: data, clientID: creds.clientID, identity: identity, previous: creds)
    }

    private func save(_ creds: Credentials) {
        credentials = creds
        if let data = try? JSONEncoder().encode(creds) {
            Keychain.write(data, for: Self.credentialsAccount)
        }
    }

    // MARK: Models

    /// Loads the models this account can use, for the Settings picker.
    func loadModels() async {
        do {
            let token = try await accessToken()
            var request = URLRequest(url: URL(string: "\(Self.resource)/models")!)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await urlSession.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let json = try? JSONSerialization.jsonObject(with: data)
            guard status == 200 else { throw ChatGPTError.from(json: json, status: status) }
            models = Self.parseModels(json)
            if let selectedModel, !models.isEmpty, !models.contains(where: { $0.slug == selectedModel }) {
                self.selectedModel = nil
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// `{"models": [{"slug", "display_name", "visibility"}]}`, keeping listed models only.
    nonisolated static func parseModels(_ json: Any?) -> [ChatGPTModel] {
        guard let list = (json as? [String: Any])?["models"] as? [[String: Any]] else { return [] }
        return list.compactMap { m in
            guard (m["visibility"] as? String) == "list",
                  let slug = m["slug"] as? String, !slug.isEmpty else { return nil }
            return ChatGPTModel(slug: slug, displayName: (m["display_name"] as? String) ?? slug)
        }
    }

    // MARK: OpenID configuration

    struct Discovery {
        var authorizationEndpoint: URL
        var tokenEndpoint: URL
        var revocationEndpoint: URL?
        var jwksURI: URL
    }

    private var discovered: Discovery?

    private func discovery() async throws -> Discovery {
        if let discovered { return discovered }
        let url = URL(string: "\(Self.issuer)/.well-known/openid-configuration")!
        let data: Data
        do { (data, _) = try await urlSession.data(from: url) } catch { throw ChatGPTError.network }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["issuer"] as? String == Self.issuer,
              let auth = Self.sameOrigin(json["authorization_endpoint"]),
              let token = Self.sameOrigin(json["token_endpoint"]),
              let jwks = Self.sameOrigin(json["jwks_uri"]) else {
            throw ChatGPTError.signInFailed("ChatGPT's sign-in settings couldn't be checked.")
        }
        let d = Discovery(authorizationEndpoint: auth, tokenEndpoint: token,
                          revocationEndpoint: Self.sameOrigin(json["revocation_endpoint"]), jwksURI: jwks)
        discovered = d
        return d
    }

    private static func sameOrigin(_ value: Any?) -> URL? {
        guard let s = value as? String, let url = URL(string: s), url.scheme == "https",
              url.host == URL(string: issuer)!.host else { return nil }
        return url
    }

    /// Checks the ID token's RS256 signature against OpenAI's published keys,
    /// fetching them again once if the signing key is new.
    private func verifySignature(_ idToken: String, provider: Discovery) async throws {
        if let keys = jwks, (try? IDTokenVerifier.verify(idToken, keys: keys)) != nil { return }
        let data: Data
        do { (data, _) = try await urlSession.data(from: provider.jwksURI) } catch { throw ChatGPTError.network }
        struct KeySet: Decodable { var keys: [IDTokenVerifier.JWK] }
        guard let set = try? JSONDecoder().decode(KeySet.self, from: data) else {
            throw ChatGPTError.signInFailed("ChatGPT's signing keys couldn't be read.")
        }
        jwks = set.keys
        try IDTokenVerifier.verify(idToken, keys: set.keys)
    }

    private var jwks: [IDTokenVerifier.JWK]?

    private func tokenRequest(_ fields: [String: String], endpoint: URL) async throws -> [String: Any] {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Self.form(fields)
        let data: Data
        let response: URLResponse
        do { (data, response) = try await urlSession.data(for: request) } catch { throw ChatGPTError.network }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = try? JSONSerialization.jsonObject(with: data)
        guard status == 200, let obj = json as? [String: Any] else { throw ChatGPTError.from(json: json, status: status) }
        return obj
    }

    // MARK: Helpers

    struct Identity: Equatable {
        var subject: String
        var email: String?
        var name: String?
    }

    /// Checks the ID token's claims: issuer, audience, expiry and nonce. The signature
    /// is checked separately against OpenAI's published keys.
    nonisolated static func checkIdentity(_ idToken: String, clientID: String, nonce: String?, now: Date = .now) throws -> Identity {
        let parts = idToken.split(separator: ".")
        guard parts.count == 3, let payload = base64URLDecode(String(parts[1])),
              let claims = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
            throw ChatGPTError.signInFailed("ChatGPT's identity couldn't be read.")
        }
        let audience: [String] = (claims["aud"] as? [String]) ?? [(claims["aud"] as? String) ?? ""]
        let exp = (claims["exp"] as? Double) ?? 0
        guard claims["iss"] as? String == issuer,
              audience.contains(clientID),
              audience.count == 1 || claims["azp"] as? String == clientID,
              Date(timeIntervalSince1970: exp + 5) > now,
              let sub = claims["sub"] as? String, !sub.isEmpty,
              nonce == nil || claims["nonce"] as? String == nonce else {
            throw ChatGPTError.signInFailed("ChatGPT's identity couldn't be verified. Please sign in again.")
        }
        return Identity(subject: sub, email: claims["email"] as? String, name: claims["name"] as? String)
    }

    nonisolated static func credentials(from data: [String: Any], clientID: String, identity: Identity,
                                        previous: Credentials?, now: Date = .now) throws -> Credentials {
        let scopes = ((data["scope"] as? String) ?? "").split(separator: " ").map(String.init)
        guard let access = data["access_token"] as? String, !access.isEmpty,
              (data["token_type"] as? String)?.lowercased() == "bearer",
              let expiresIn = (data["expires_in"] as? Double), expiresIn > 0 else {
            throw ChatGPTError.signInFailed("ChatGPT returned incomplete credentials.")
        }
        let refresh = (data["refresh_token"] as? String) ?? previous?.refreshToken
        if scopes.contains("offline_access") && refresh == nil {
            throw ChatGPTError.signInFailed("ChatGPT returned incomplete credentials.")
        }
        return Credentials(clientID: clientID, accessToken: access, refreshToken: refresh,
                           expiresAt: now.addingTimeInterval(expiresIn), scopes: scopes,
                           subject: identity.subject, email: identity.email, name: identity.name)
    }

    nonisolated static func randomValue() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URL(Data(bytes))
    }

    nonisolated static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    nonisolated static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    nonisolated static func base64URLDecode(_ s: String) -> Data? {
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        return Data(base64Encoded: b)
    }

    nonisolated static func form(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return Data(fields.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&").utf8)
    }
}

/// Presents the sign-in sheet over the app's key window.
private final class PresentationAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
}
