import CryptoKit
import Foundation
import Network

/// An OAuth access token and what's needed to renew it.
public struct LinearOAuthToken: Codable, Sendable, Hashable {
    public var accessToken: String
    /// Linear rotates this on every refresh.
    public var refreshToken: String?
    public var expiresAt: Date?
    /// The OAuth application it was issued to (needed to refresh; PKCE apps have no secret).
    public var clientID: String
    public var scope: String

    public init(accessToken: String, refreshToken: String?, expiresAt: Date?, clientID: String, scope: String = "") {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.clientID = clientID
        self.scope = scope
    }

    /// True once it's within five minutes of expiring (and can be renewed).
    public func needsRefresh(now: Date = .now) -> Bool {
        guard refreshToken != nil, let expiresAt else { return false }
        return expiresAt.timeIntervalSince(now) < 300
    }
}

/// Linear's OAuth 2 flow for an app with no server: authorization code + PKCE, so there is no client
/// secret to keep. The browser comes back to a listener on this Mac's loopback interface.
public enum LinearOAuth {
    public static let authorizeEndpoint = URL(string: "https://linear.app/oauth/authorize")!
    public static let tokenEndpoint = URL(string: "https://api.linear.app/oauth/token")!
    public static let revokeEndpoint = URL(string: "https://api.linear.app/oauth/revoke")!

    /// The port the browser is sent back to. Fixed, because Linear only redirects to callback URLs
    /// registered on the OAuth application.
    public static let callbackPort: UInt16 = 47_611
    public static let callbackPath = "/linear/callback"
    /// Register this as the application's callback URL in Linear.
    public static let redirectURI = "http://localhost:\(callbackPort)\(callbackPath)"
    /// Read issues and teams; write to move and assign issues.
    public static let scopes = ["read", "write"]

    // MARK: PKCE

    public struct PKCE: Sendable, Equatable {
        public var verifier: String
        public var challenge: String

        public init(verifier: String) {
            self.verifier = verifier
            challenge = LinearOAuth.challenge(for: verifier)
        }

        public static func random() -> PKCE { PKCE(verifier: LinearOAuth.randomToken(bytes: 48)) }
    }

    /// base64url(SHA-256(verifier)), per RFC 7636.
    public static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func randomToken(bytes: Int) -> String {
        var generator = SystemRandomNumberGenerator()
        return base64URL(Data((0..<bytes).map { _ in UInt8.random(in: .min ... .max, using: &generator) }))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: URLs

    public static func authorizeURL(clientID: String, state: String, challenge: String) -> URL {
        var components = URLComponents(url: authorizeEndpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scopes.joined(separator: ",")),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            // Always ask, so someone in several Linear workspaces can pick which one to connect.
            URLQueryItem(name: "prompt", value: "consent"),
        ]
        return components.url!
    }

    /// Reads the authorization code out of the request the browser made to the callback URL.
    /// `target` is the request's path and query ("/linear/callback?code=…&state=…").
    public static func code(fromCallback target: String, expectedState: String) throws -> String {
        guard let components = URLComponents(string: target), components.path == callbackPath else {
            throw LinearError(.authorization, "Linear came back to an unexpected address.")
        }
        let items = Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { a, _ in a }
        if let error = items["error"] {
            let detail = items["error_description"] ?? error
            throw LinearError(
                .authorization,
                error == "access_denied" ? "Access to Linear wasn't approved." : "Linear refused the sign-in: \(detail)")
        }
        guard items["state"] == expectedState else {
            throw LinearError(.authorization, "The sign-in answer didn't match this request. Try connecting again.")
        }
        guard let code = items["code"], !code.isEmpty else {
            throw LinearError(.authorization, "Linear didn't send an authorization code.")
        }
        return code
    }

    // MARK: Tokens

    static func exchange(code: String, verifier: String, clientID: String, transport: LinearClient.Transport) async throws -> LinearOAuthToken {
        try await token(
            [
                "grant_type": "authorization_code", "code": code, "redirect_uri": redirectURI,
                "client_id": clientID, "code_verifier": verifier,
            ], clientID: clientID, keeping: nil, transport: transport)
    }

    /// Trades the refresh token for a new access token (and a new refresh token).
    public static func refresh(_ token: LinearOAuthToken, transport: LinearClient.Transport) async throws -> LinearOAuthToken {
        guard let refreshToken = token.refreshToken else {
            throw LinearError(.unauthorized, "The Linear sign-in has expired. Connect again in Settings → Linear.")
        }
        return try await self.token(
            ["grant_type": "refresh_token", "refresh_token": refreshToken, "client_id": token.clientID],
            clientID: token.clientID, keeping: token, transport: transport)
    }

    /// Best effort: tells Linear to forget this token when disconnecting.
    public static func revoke(_ token: LinearOAuthToken, transport: LinearClient.Transport = LinearClient.urlSessionTransport) async {
        var request = URLRequest(url: revokeEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token.accessToken)", forHTTPHeaderField: "Authorization")
        request.httpBody = form(["token": token.accessToken, "token_type_hint": "access_token"])
        _ = try? await transport(request)
    }

    private struct TokenResponse: Decodable {
        var access_token: String
        var refresh_token: String?
        var expires_in: Double?
        /// A string for current applications, an array for ones made before December 2023.
        var scope: Scope?

        enum Scope: Decodable {
            case text(String)
            init(from decoder: Decoder) throws {
                let c = try decoder.singleValueContainer()
                if let s = try? c.decode(String.self) { self = .text(s) }
                else { self = .text((try c.decode([String].self)).joined(separator: " ")) }
            }
            var text: String { if case .text(let s) = self { s } else { "" } }
        }
    }

    private struct TokenError: Decodable {
        var error: String?
        var error_description: String?
    }

    private static func token(
        _ fields: [String: String], clientID: String, keeping old: LinearOAuthToken?, transport: LinearClient.Transport
    ) async throws -> LinearOAuthToken {
        var request = URLRequest(url: tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form(fields)
        let (data, http) = try await transport(request)
        guard (200..<300).contains(http.statusCode), let response = try? JSONDecoder().decode(TokenResponse.self, from: data) else {
            let problem = try? JSONDecoder().decode(TokenError.self, from: data)
            let detail = problem?.error_description ?? problem?.error ?? "HTTP \(http.statusCode)"
            // A refresh token Linear no longer honours means signing in again, not a retry.
            let expired = old != nil && (400..<500).contains(http.statusCode)
            throw LinearError(
                expired ? .unauthorized : .authorization,
                expired
                    ? "The Linear sign-in has expired. Connect again in Settings → Linear."
                    : "Linear didn't issue a token: \(detail)")
        }
        return LinearOAuthToken(
            accessToken: response.access_token, refreshToken: response.refresh_token ?? old?.refreshToken,
            expiresAt: response.expires_in.map { Date.now.addingTimeInterval($0) }, clientID: clientID,
            scope: response.scope?.text ?? old?.scope ?? "")
    }

    static func form(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let pairs = fields.sorted { $0.key < $1.key }.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }
        return Data(pairs.joined(separator: "&").utf8)
    }

    // MARK: The whole flow

    /// Signs in: opens Linear's consent page with `open`, waits for the browser to come back to the
    /// loopback listener, and exchanges the code for a token. Cancelling the task stops listening.
    public static func authorize(
        clientID: String, transport: LinearClient.Transport = LinearClient.urlSessionTransport,
        timeout: Duration = .seconds(300), open: @escaping @Sendable (URL) -> Void
    ) async throws -> LinearOAuthToken {
        let clientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientID.isEmpty else {
            throw LinearError(.authorization, "Add the OAuth application's client ID first.")
        }
        let pkce = PKCE.random()
        let state = randomToken(bytes: 24)
        let listener = try LoopbackCallbackListener(port: callbackPort, path: callbackPath)
        let target = try await listener.waitForCallback(timeout: timeout) {
            open(authorizeURL(clientID: clientID, state: state, challenge: pkce.challenge))
        }
        let code = try code(fromCallback: target, expectedState: state)
        return try await exchange(code: code, verifier: pkce.verifier, clientID: clientID, transport: transport)
    }
}

/// A one-shot HTTP listener on the loopback interface: answers the browser's request to the callback
/// path with a small "you can close this" page and reports the request target.
final class LoopbackCallbackListener: @unchecked Sendable {
    private let listener: NWListener
    private let path: String
    private let queue = DispatchQueue(label: "cc.alexb.domestique.linear-oauth")
    // Touched only on `queue`.
    private var continuation: CheckedContinuation<String, Error>?
    private var finished = false

    init(port: UInt16, path: String) throws {
        let parameters = NWParameters.tcp
        parameters.acceptLocalOnly = true
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true
        guard let port = NWEndpoint.Port(rawValue: port) else {
            throw LinearError(.authorization, "Invalid callback port.")
        }
        do {
            listener = try NWListener(using: parameters, on: port)
        } catch {
            throw LinearError(.authorization, "Couldn't listen for Linear's answer on port \(port): \(error.localizedDescription)")
        }
        self.path = path
    }

    /// Starts listening, runs `onReady` (which opens the browser), and returns the callback's request target.
    func waitForCallback(timeout: Duration, onReady: @escaping @Sendable () -> Void) async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                queue.async {
                    self.continuation = continuation
                    // The listener holds these handlers and they hold `self`; `finish` clears them.
                    self.listener.stateUpdateHandler = { state in
                        switch state {
                        case .ready:
                            onReady()
                        case .failed(let error):
                            self.finish(.failure(LinearError(
                                .authorization,
                                "Couldn't listen for Linear's answer (is another sign-in in progress?): \(error.localizedDescription)")))
                        default:
                            break
                        }
                    }
                    self.listener.newConnectionHandler = { connection in self.serve(connection) }
                    self.listener.start(queue: self.queue)
                    self.queue.asyncAfter(deadline: .now() + .milliseconds(Int(timeout.components.seconds * 1000))) {
                        self.finish(.failure(LinearError(.authorization, "Timed out waiting for Linear. Try connecting again.")))
                    }
                }
            }
        } onCancel: {
            queue.async { self.finish(.failure(CancellationError())) }
        }
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, _, _ in
            guard let self else { return connection.cancel() }
            // "GET /linear/callback?code=…&state=… HTTP/1.1"
            let line = data.flatMap { String(data: $0, encoding: .utf8) }?.split(separator: "\r\n").first ?? ""
            let parts = line.split(separator: " ")
            let target = parts.count >= 2 ? String(parts[1]) : ""
            guard parts.first == "GET", URLComponents(string: target)?.path == self.path else {
                // Anything else a browser asks for on its own (favicon…).
                return self.respond(connection, status: "404 Not Found", body: "")
            }
            let denied = URLComponents(string: target)?.queryItems?.contains { $0.name == "error" } ?? false
            self.respond(connection, status: "200 OK", body: Self.page(succeeded: !denied))
            self.finish(.success(target))
        }
    }

    private func respond(_ connection: NWConnection, status: String, body: String) {
        let payload = Data(body.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + payload, completion: .contentProcessed { _ in connection.cancel() })
    }

    private func finish(_ result: Result<String, Error>) {
        guard !finished else { return }
        finished = true
        // Leave a moment for the page to reach the browser before the listener goes away.
        queue.asyncAfter(deadline: .now() + .milliseconds(300)) { [listener] in
            listener.cancel()
            listener.stateUpdateHandler = nil
            listener.newConnectionHandler = nil
        }
        continuation?.resume(with: result)
        continuation = nil
    }

    private static func page(succeeded: Bool) -> String {
        let title = succeeded ? "Linear is connected" : "Linear wasn't connected"
        let detail = succeeded ? "You can close this tab and go back to Domestique." : "Go back to Domestique to try again."
        return """
            <!doctype html><html><head><meta charset="utf-8"><title>Domestique</title>
            <meta name="color-scheme" content="light dark">
            <style>
              body { font: 15px -apple-system, system-ui, sans-serif; display: grid; place-items: center; height: 100vh; margin: 0; }
              main { text-align: center; }
              h1 { font-size: 20px; font-weight: 600; margin: 0 0 6px; }
              p { margin: 0; opacity: 0.6; }
            </style></head>
            <body><main><h1>\(title)</h1><p>\(detail)</p></main></body></html>
            """
    }
}
