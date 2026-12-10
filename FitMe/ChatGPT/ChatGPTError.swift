import Foundation

/// Errors from sign-in and model calls, with wording fit to show the user.
enum ChatGPTError: LocalizedError, Equatable {
    case notSignedIn
    case cancelled
    case signInFailed(String)
    case expired
    case usageLimit
    case notEligible
    case unsupported(String)
    case server(code: String?, message: String)
    case network
    case incomplete
    case badReply

    var errorDescription: String? {
        switch self {
        case .notSignedIn: "Sign in with ChatGPT in Settings to use the coach."
        case .cancelled: "Sign-in was cancelled."
        case .signInFailed(let why): "ChatGPT sign-in didn't finish. \(why)"
        case .expired: "Your ChatGPT connection has expired. Sign in again in Settings."
        case .usageLimit: "Your ChatGPT usage limit for apps has been reached. Check ChatGPT Settings, Usage."
        case .notEligible: "Using your ChatGPT plan in apps isn't available for this account."
        case .unsupported(let what): "ChatGPT doesn't support \(what) for this connection."
        case .server(_, let message): message
        case .network: "Couldn't reach ChatGPT. Check your connection and try again."
        case .incomplete: "The coach stopped before finishing. Try again."
        case .badReply: "The coach sent a reply Fit.me couldn't read. Try again."
        }
    }

    /// Maps an OpenAI error body (`{"error": {...}}` or `{"error": "code"}`) to a case.
    static func from(json: Any?, status: Int) -> ChatGPTError {
        var code: String?
        var message: String?
        if let obj = json as? [String: Any] {
            if let e = obj["error"] as? [String: Any] {
                code = (e["code"] as? String) ?? (e["type"] as? String)
                message = e["message"] as? String
            } else if let e = obj["error"] as? String {
                code = e
                message = obj["error_description"] as? String
            } else if let e = obj["code"] as? String {
                code = e
                message = obj["message"] as? String
            }
        }
        switch code {
        case "invalid_grant", "invalid_token": return .expired
        case "subscription_sharing_usage_limit_exceeded": return .usageLimit
        case "subscription_sharing_user_not_eligible", "subscription_sharing_v2_user_not_eligible": return .notEligible
        case "subscription_sharing_unsupported_capability": return .unsupported(message ?? "this request")
        default: break
        }
        if status == 401 { return .expired }
        if status == 429 { return .usageLimit }
        return .server(code: code, message: message ?? "ChatGPT returned an error (\(status)). Try again.")
    }
}
