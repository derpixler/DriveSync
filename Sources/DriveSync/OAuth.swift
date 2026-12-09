import AppKit
import CryptoKit
import Foundation
import Network

struct Tokens: Codable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    /// Granted scopes (space-separated); nil for tokens from older versions.
    var scope: String?

    var canWrite: Bool {
        scope?.split(separator: " ").contains(Substring(OAuth.scope)) == true
    }
}

enum OAuthError: LocalizedError {
    case notSignedIn
    case authorizationDenied(String)
    case stateMismatch
    case timeout
    case tokenEndpoint(String)

    var errorDescription: String? {
        switch self {
        case .notSignedIn: return "Nicht bei Google angemeldet."
        case .authorizationDenied(let e): return "Google-Anmeldung abgelehnt: \(e)"
        case .stateMismatch: return "Antwort der Google-Anmeldung passt nicht zur Anfrage."
        case .timeout: return "Google-Anmeldung nicht innerhalb von 5 Minuten abgeschlossen."
        case .tokenEndpoint(let e): return "Google-Token-Fehler: \(e)"
        }
    }
}

/// OAuth 2.0 for installed apps: loopback redirect + PKCE.
final class OAuth {
    static let scope = "https://www.googleapis.com/auth/drive"
    private let config: AppConfig

    init(config: AppConfig) { self.config = config }

    static func loadTokens() -> Tokens? { JSONStore.load(Tokens.self, from: Paths.tokens) }
    static func signOut() { try? FileManager.default.removeItem(at: Paths.tokens) }

    func signIn() async throws {
        let verifier = Self.randomURLSafe(byteCount: 32)
        let challenge = Self.base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
        let state = Self.randomURLSafe(byteCount: 16)

        let receiver = LoopbackReceiver()
        let port = try await receiver.start()
        defer { receiver.stop() }
        let redirect = "http://127.0.0.1:\(port)"

        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            .init(name: "client_id", value: config.clientId),
            .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: Self.scope),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state),
            .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: "consent"),
        ]
        NSWorkspace.shared.open(components.url!)

        let params = try await receiver.waitForRequest(timeout: 300)
        if let error = params["error"] { throw OAuthError.authorizationDenied(error) }
        guard params["state"] == state else { throw OAuthError.stateMismatch }
        guard let code = params["code"] else { throw OAuthError.authorizationDenied("kein Code erhalten") }

        let json = try await tokenRequest([
            "code": code,
            "client_id": config.clientId,
            "client_secret": config.clientSecret,
            "redirect_uri": redirect,
            "grant_type": "authorization_code",
            "code_verifier": verifier,
        ])
        guard let access = json["access_token"] as? String,
              let refresh = json["refresh_token"] as? String else {
            throw OAuthError.tokenEndpoint("Antwort ohne Access- oder Refresh-Token")
        }
        let tokens = Tokens(accessToken: access, refreshToken: refresh,
                            expiresAt: Date().addingTimeInterval((json["expires_in"] as? Double) ?? 3600),
                            scope: json["scope"] as? String)
        try JSONStore.save(tokens, to: Paths.tokens, isPrivate: true)
        Log.write("Bei Google angemeldet.")
    }

    func validAccessToken() async throws -> String {
        guard var tokens = Self.loadTokens() else { throw OAuthError.notSignedIn }
        if tokens.expiresAt > Date().addingTimeInterval(60) { return tokens.accessToken }

        let json = try await tokenRequest([
            "client_id": config.clientId,
            "client_secret": config.clientSecret,
            "refresh_token": tokens.refreshToken,
            "grant_type": "refresh_token",
        ])
        guard let access = json["access_token"] as? String else {
            throw OAuthError.tokenEndpoint("Antwort ohne Access-Token")
        }
        tokens.accessToken = access
        tokens.expiresAt = Date().addingTimeInterval((json["expires_in"] as? Double) ?? 3600)
        if let refresh = json["refresh_token"] as? String { tokens.refreshToken = refresh }
        if let scope = json["scope"] as? String { tokens.scope = scope }
        try JSONStore.save(tokens, to: Paths.tokens, isPrivate: true)
        return access
    }

    private func tokenRequest(_ params: [String: String]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(Self.formEncode(params).utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            let error = json["error"] as? String ?? ""
            if error == "invalid_grant" {
                throw OAuthError.tokenEndpoint("Anmeldung abgelaufen oder widerrufen – bitte neu anmelden.")
            }
            throw OAuthError.tokenEndpoint(json["error_description"] as? String ?? error)
        }
        return json
    }

    private static func formEncode(_ params: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return params
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&")
    }

    private static func randomURLSafe(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return base64url(Data(bytes))
    }

    private static func base64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Minimal HTTP listener on 127.0.0.1 that captures the OAuth redirect.
final class LoopbackReceiver {
    private let queue = DispatchQueue(label: "DriveSync.oauth.loopback")
    private var listener: NWListener?
    private var continuation: CheckedContinuation<[String: String], Error>?
    private var pending: Result<[String: String], Error>?

    func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: params)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }

        return try await withCheckedThrowingContinuation { cont in
            var resumed = false
            listener.stateUpdateHandler = { state in
                guard !resumed else { return }
                switch state {
                case .ready:
                    resumed = true
                    cont.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error):
                    resumed = true
                    cont.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    func waitForRequest(timeout: TimeInterval) async throws -> [String: String] {
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.deliver(.failure(OAuthError.timeout))
        }
        return try await withCheckedThrowingContinuation { cont in
            queue.async {
                if let pending = self.pending {
                    cont.resume(with: pending)
                } else {
                    self.continuation = cont
                }
            }
        }
    }

    func stop() { listener?.cancel() }

    // Runs on `queue`.
    private func deliver(_ result: Result<[String: String], Error>) {
        if let cont = continuation {
            continuation = nil
            cont.resume(with: result)
        } else if pending == nil {
            pending = result
        }
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, _ in
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let parts = (request.components(separatedBy: "\r\n").first ?? "").split(separator: " ")
            var params: [String: String] = [:]
            if parts.count >= 2, let comps = URLComponents(string: "http://localhost" + parts[1]) {
                for item in comps.queryItems ?? [] { params[item.name] = item.value ?? "" }
            }

            guard params["code"] != nil || params["error"] != nil else {
                // e.g. /favicon.ico
                Self.respond(connection, status: "404 Not Found", body: "")
                return
            }
            let message = params["error"] == nil
                ? "Anmeldung abgeschlossen. Du kannst dieses Fenster schließen."
                : "Anmeldung abgebrochen."
            Self.respond(connection, status: "200 OK", body: """
                <html><head><meta charset="utf-8"></head>
                <body style="font-family:-apple-system;padding:40px"><h2>DriveSync</h2><p>\(message)</p></body></html>
                """)
            self?.deliver(.success(params))
        }
    }

    private static func respond(_ connection: NWConnection, status: String, body: String) {
        let bodyData = Data(body.utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\n"
            + "Content-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(header.utf8) + bodyData, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
