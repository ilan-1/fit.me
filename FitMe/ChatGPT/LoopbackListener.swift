import Foundation
import Network

/// A one-shot HTTP listener on 127.0.0.1 that receives the Sign in with ChatGPT
/// redirect. OpenAI's personal and open-source flow registers the app on first
/// sign-in and only accepts a loopback redirect, so the app hosts it itself while
/// the sign-in sheet is open.
final class LoopbackListener: @unchecked Sendable {
    static let callbackPath = "/auth/callback"

    private let listener: NWListener
    private let queue = DispatchQueue(label: "me.fit.app.loopback")
    private let lock = NSLock()
    private let expectedState: String
    private var continuation: CheckedContinuation<URLComponents, Error>?
    private var outcome: Result<URLComponents, Error>?

    init(expectedState: String) throws {
        self.expectedState = expectedState
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        // Only the port may vary between sign-ins; the host must be 127.0.0.1, never localhost.
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: params)
    }

    /// Starts listening and returns the redirect URI to send in the authorization request.
    func start() async throws -> String {
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, Error>) in
            let once = Once()
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if once.claim() { ready.resume() }
                case .failed(let error):
                    if once.claim() { ready.resume(throwing: error) } else { self?.finish(.failure(error)) }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
            listener.start(queue: queue)
        }
        let port = listener.port?.rawValue ?? 0
        return "http://127.0.0.1:\(port)\(Self.callbackPath)"
    }

    /// Waits for a redirect carrying the expected state.
    func callback() async throws -> URLComponents {
        try await withCheckedThrowingContinuation { c in
            lock.lock()
            if let outcome {
                lock.unlock()
                c.resume(with: outcome)
            } else {
                continuation = c
                lock.unlock()
            }
        }
    }

    func cancel(_ error: Error = ChatGPTError.cancelled) {
        finish(.failure(error))
        stop()
    }

    func stop() {
        listener.cancel()
    }

    // MARK: Private

    private func finish(_ result: Result<URLComponents, Error>) {
        lock.lock()
        guard outcome == nil else { lock.unlock(); return }
        outcome = result
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(with: result)
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, _, _ in
            guard let self else { connection.cancel(); return }
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let line = request.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
            let parts = line.split(separator: " ")
            guard parts.count >= 2, parts[0] == "GET",
                  let components = URLComponents(string: "http://127.0.0.1" + parts[1]),
                  components.path == Self.callbackPath else {
                self.respond(connection, status: "404 Not Found", body: "Not found")
                return
            }
            let items = components.queryItems ?? []
            let states = items.filter { $0.name == "state" }
            guard states.count == 1, states[0].value == self.expectedState else {
                // An unrelated request must not end the pending sign-in.
                self.respond(connection, status: "400 Bad Request", body: "Invalid sign-in state. Return to Fit.me and try again.")
                return
            }
            self.respond(connection, status: "200 OK", body: """
            <!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width">\
            <title>Return to Fit.me</title><body style="font:17px -apple-system;margin:20vh 24px">\
            <h1 style="font-size:24px">Return to Fit.me</h1><p>Fit.me is finishing your ChatGPT sign-in.</p></body></html>
            """, html: true)
            self.finish(.success(components))
        }
    }

    private func respond(_ connection: NWConnection, status: String, body: String, html: Bool = false) {
        let bytes = Data(body.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: \(html ? "text/html" : "text/plain"); charset=utf-8\r\n" +
            "Content-Length: \(bytes.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + bytes, completion: .contentProcessed { _ in connection.cancel() })
    }
}

/// True for the first caller only, from any thread.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
