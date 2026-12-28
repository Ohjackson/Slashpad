import Cocoa
import CryptoKit
import Network
import Security

// Remote MCP servers (Streamable HTTP, JSON-RPC over POST) with the OAuth flow the MCP spec
// describes: protected-resource metadata → authorization-server metadata → dynamic client
// registration → authorization code with PKCE, received on a loopback address (RFC 8252).

/// Everything needed to call a server again later. Kept in the Keychain, never in the chat file.
struct MCPCredentials: Codable, Equatable, Sendable {
    var accessToken: String?
    var refreshToken: String?
    var expiresAt: Date?
    var clientID: String?
    var clientSecret: String?
    var tokenEndpoint: String?
    var resource: String?
}

protocol CredentialStoring: Sendable {
    func load(_ account: String) -> MCPCredentials?
    func save(_ credentials: MCPCredentials, for account: String)
    func delete(_ account: String)
}

struct KeychainCredentialStore: CredentialStoring {
    var service = AppPaths.current.keychainService

    func load(_ account: String) -> MCPCredentials? {
        var query = base(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(MCPCredentials.self, from: data)
    }

    func save(_ credentials: MCPCredentials, for account: String) {
        guard let data = try? JSONEncoder().encode(credentials) else { return }
        let query = base(account)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    func delete(_ account: String) {
        SecItemDelete(base(account) as CFDictionary)
    }

    private func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
}

// MARK: - HTTP helpers

enum MCPWeb {
    static func data(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw MCPError.badResponse }
        return (data, http)
    }

    /// A JSON object from a GET, or nil when the server has none there (404 and friends).
    static func getJSON(_ url: URL) async -> JSONValue? {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, http) = try? await data(request), (200..<300).contains(http.statusCode),
              let json = JSONValue.parse(data), json.objectValue != nil else { return nil }
        return json
    }

    static func postJSON(_ url: URL, _ body: JSONValue) async throws -> JSONValue {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body.data()
        return try await object(request)
    }

    static func postForm(_ url: URL, _ fields: [String: String]) async throws -> JSONValue {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = fields.map { "\(formEncode($0.key))=\(formEncode($0.value))" }.joined(separator: "&").data(using: .utf8)
        return try await object(request)
    }

    /// The JSON body; an OAuth error body becomes its description.
    private static func object(_ request: URLRequest) async throws -> JSONValue {
        let (data, http) = try await data(request)
        let json = JSONValue.parse(data)
        guard (200..<300).contains(http.statusCode) else {
            if let error = json?["error"]?.stringValue {
                throw MCPError.oauth(json?["error_description"]?.stringValue ?? error)
            }
            throw MCPError.http(http.statusCode)
        }
        guard let json, json.objectValue != nil else { throw MCPError.badResponse }
        return json
    }

    static func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

// MARK: - OAuth

enum OAuth {
    /// Signs in through the browser. Servers that need no sign-in get empty credentials.
    static func connect(endpoint: URL) async throws -> MCPCredentials {
        guard let challenge = try await authChallenge(endpoint) else { return MCPCredentials() }
        let origin = Self.origin(of: endpoint)

        // 1. Which authorization server protects this endpoint.
        var resourceMeta: JSONValue?
        var candidates: [URL] = []
        if let hinted = challenge { candidates.append(hinted) }
        let path = endpoint.path == "/" ? "" : endpoint.path
        candidates.append(origin.appendingPathComponent(".well-known/oauth-protected-resource" + path))
        candidates.append(origin.appendingPathComponent(".well-known/oauth-protected-resource"))
        for url in candidates {
            if let meta = await MCPWeb.getJSON(url) { resourceMeta = meta; break }
        }
        let issuer = resourceMeta?["authorization_servers"]?.arrayValue?.first?.stringValue.flatMap(URL.init(string:)) ?? origin
        let resource = resourceMeta?["resource"]?.stringValue ?? endpoint.absoluteString

        // 2. Its endpoints.
        let meta = await authorizationServerMetadata(issuer)
        let issuerOrigin = Self.origin(of: issuer)
        guard let authorizeURL = URL(string: meta?["authorization_endpoint"]?.stringValue ?? issuerOrigin.appendingPathComponent("authorize").absoluteString),
              let tokenURL = URL(string: meta?["token_endpoint"]?.stringValue ?? issuerOrigin.appendingPathComponent("token").absoluteString) else {
            throw MCPError.discovery(String(localized: "Couldn't find the server's sign-in details"))
        }
        if let methods = meta?["code_challenge_methods_supported"]?.arrayValue, !methods.contains("S256") {
            throw MCPError.discovery(String(localized: "This server doesn't support PKCE (S256) sign-in"))
        }
        let registrationURL = meta?["registration_endpoint"]?.stringValue.flatMap(URL.init(string:))
            ?? (meta == nil ? issuerOrigin.appendingPathComponent("register") : nil)
        guard let registrationURL else {
            throw MCPError.discovery(String(localized: "This server doesn't let apps register themselves, so Slashpad can't connect"))
        }
        // The server picks these addresses, and the first one is opened: only web pages, never files or other apps.
        guard [authorizeURL, tokenURL, registrationURL].allSatisfy(isSecureWebURL) else {
            throw MCPError.discovery(String(localized: "The server's sign-in address isn't a secure web address (https)"))
        }
        let scopes = resourceMeta?["scopes_supported"]?.arrayValue ?? meta?["scopes_supported"]?.arrayValue
        let scope = scopes?.compactMap(\.stringValue).joined(separator: " ")

        // 3. Receive the browser's redirect on 127.0.0.1, then register for that address.
        let receiver = LoopbackReceiver()
        defer { receiver.stop() }
        let port = try await receiver.start()
        let redirectURI = "http://127.0.0.1:\(port)/callback"
        let registration = try await MCPWeb.postJSON(registrationURL, [
            "client_name": "Slashpad",
            "redirect_uris": [.string(redirectURI)],
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"],
            "token_endpoint_auth_method": "none",
        ])
        guard let clientID = registration["client_id"]?.stringValue else { throw MCPError.oauth(String(localized: "no client_id")) }
        let clientSecret = registration["client_secret"]?.stringValue

        // 4. Browser sign-in with PKCE.
        let verifier = randomToken()
        let state = randomToken()
        var components = URLComponents(url: authorizeURL, resolvingAgainstBaseURL: false)
        var items = components?.queryItems ?? []
        items += [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "code_challenge", value: base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "resource", value: resource),
        ]
        if let scope, !scope.isEmpty { items.append(URLQueryItem(name: "scope", value: scope)) }
        components?.queryItems = items
        guard let url = components?.url else { throw MCPError.discovery(String(localized: "Couldn't build the sign-in URL")) }
        _ = await MainActor.run { NSWorkspace.shared.open(url) }

        let callback = try await receiver.waitForCallback(timeout: 300)
        let query = Dictionary((callback.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        if let error = query["error"] { throw MCPError.oauth(query["error_description"] ?? error) }
        guard query["state"] == state, let code = query["code"] else { throw MCPError.oauth(String(localized: "unexpected response")) }

        // 5. Code → tokens.
        var fields = [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": redirectURI,
            "code_verifier": verifier,
            "client_id": clientID,
            "resource": resource,
        ]
        if let clientSecret { fields["client_secret"] = clientSecret }
        let tokens = try await MCPWeb.postForm(tokenURL, fields)
        var credentials = MCPCredentials(clientID: clientID, clientSecret: clientSecret,
                                         tokenEndpoint: tokenURL.absoluteString, resource: resource)
        try apply(tokens, to: &credentials)
        return credentials
    }

    static func refresh(_ credentials: MCPCredentials) async throws -> MCPCredentials {
        guard let refreshToken = credentials.refreshToken, let clientID = credentials.clientID,
              let endpoint = credentials.tokenEndpoint.flatMap(URL.init(string:)) else { throw MCPError.unauthorized }
        var fields = ["grant_type": "refresh_token", "refresh_token": refreshToken, "client_id": clientID]
        if let resource = credentials.resource { fields["resource"] = resource }
        if let secret = credentials.clientSecret { fields["client_secret"] = secret }
        let tokens: JSONValue
        do {
            tokens = try await MCPWeb.postForm(endpoint, fields)
        } catch MCPError.oauth {
            throw MCPError.unauthorized // refresh token revoked or expired
        }
        var updated = credentials
        try apply(tokens, to: &updated)
        return updated
    }

    private static func apply(_ tokens: JSONValue, to credentials: inout MCPCredentials) throws {
        guard let access = tokens["access_token"]?.stringValue else { throw MCPError.oauth(String(localized: "no access_token")) }
        credentials.accessToken = access
        if let refresh = tokens["refresh_token"]?.stringValue { credentials.refreshToken = refresh }
        credentials.expiresAt = tokens["expires_in"]?.intValue.map { Date().addingTimeInterval(TimeInterval($0)) }
    }

    /// nil: the server answers without sign-in. Otherwise the resource-metadata URL from the 401, if any.
    private static func authChallenge(_ endpoint: URL) async throws -> URL?? {
        var request = URLRequest(url: endpoint, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        let probe: JSONValue = ["jsonrpc": "2.0", "id": 0, "method": "initialize", "params": [
            "protocolVersion": .string(mcpProtocolVersion),
            "capabilities": [:],
            "clientInfo": ["name": "Slashpad", "version": "dev"],
        ]]
        request.httpBody = probe.data()
        let (_, http) = try await MCPWeb.data(request)
        if (200..<300).contains(http.statusCode) { return nil }
        guard http.statusCode == 401 || http.statusCode == 403 else { throw MCPError.http(http.statusCode) }
        let header = http.value(forHTTPHeaderField: "WWW-Authenticate") ?? ""
        return .some(parameter("resource_metadata", in: header).flatMap(URL.init(string:)))
    }

    private static func authorizationServerMetadata(_ issuer: URL) async -> JSONValue? {
        let origin = Self.origin(of: issuer)
        let path = issuer.path == "/" ? "" : issuer.path
        var candidates = [
            origin.appendingPathComponent(".well-known/oauth-authorization-server" + path),
            origin.appendingPathComponent(".well-known/openid-configuration" + path),
        ]
        if !path.isEmpty { candidates.append(issuer.appendingPathComponent(".well-known/openid-configuration")) }
        for url in candidates {
            if let meta = await MCPWeb.getJSON(url) { return meta }
        }
        return nil
    }

    /// https, or plain http to this Mac.
    static func isSecureWebURL(_ url: URL) -> Bool {
        guard let host = url.host, !host.isEmpty else { return false }
        switch url.scheme?.lowercased() {
        case "https": return true
        case "http": return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
        default: return false
        }
    }

    static func origin(of url: URL) -> URL {
        var components = URLComponents()
        components.scheme = url.scheme
        components.host = url.host
        components.port = url.port
        return components.url ?? url
    }

    /// `key="value"` from a WWW-Authenticate header.
    static func parameter(_ key: String, in header: String) -> String? {
        guard let range = header.range(of: key + "=\"") else { return nil }
        let rest = header[range.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<end])
    }

    static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URL(Data(bytes))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// A one-shot HTTP listener on 127.0.0.1 that catches the browser's redirect back from sign-in.
/// All state is touched only on `queue`.
final class LoopbackReceiver: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Slashpad.oauth-loopback")
    private var listener: NWListener?
    private var continuation: CheckedContinuation<URLComponents, Error>?
    private var result: Result<URLComponents, Error>?
    private var startResumed = false

    func start() async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
        return try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [self] state in
                guard !startResumed else { return }
                switch state {
                case .ready:
                    startResumed = true
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error):
                    startResumed = true
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    func waitForCallback(timeout: TimeInterval) async throws -> URLComponents {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    if let result = self.result {
                        continuation.resume(with: result)
                    } else {
                        self.continuation = continuation
                    }
                }
                queue.asyncAfter(deadline: .now() + timeout) { self.deliver(.failure(MCPError.signInTimedOut)) }
            }
        } onCancel: {
            queue.async { self.deliver(.failure(CancellationError())) }
        }
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
        }
    }

    private func deliver(_ value: Result<URLComponents, Error>) {
        guard result == nil else { return }
        result = value
        continuation?.resume(with: value)
        continuation = nil
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, _, _ in
            guard let self else { return }
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let target = request.split(separator: "\r\n").first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            let components = URLComponents(string: "http://127.0.0.1" + target)
            let isCallback = components?.path == "/callback"
            let body = isCallback
                ? "<!doctype html><meta charset=utf-8><title>Slashpad</title><body style=\"font:15px -apple-system;padding:40px\">" + String(localized: "Connected. You can close this window and go back to Slashpad.") + "</body>"
                : "Not found"
            let response = "HTTP/1.1 \(isCallback ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            if isCallback, let components { self.deliver(.success(components)) }
        }
    }
}

// MARK: - JSON-RPC over HTTP

@MainActor
final class MCPHTTPConnection: MCPConnection {
    let endpoint: URL
    private(set) var credentials: MCPCredentials
    var onCredentialsChange: ((MCPCredentials) -> Void)?
    private var sessionID: String?
    private var refreshTask: Task<Void, Error>?
    private var nextID = 1
    private var closed = false

    init(endpoint: URL, credentials: MCPCredentials) {
        self.endpoint = endpoint
        self.credentials = credentials
    }

    func request(_ method: String, params: JSONValue, timeout: TimeInterval) async throws -> JSONValue {
        if method == "initialize" { sessionID = nil }
        let id = nextID
        nextID += 1
        let message: JSONValue = ["jsonrpc": "2.0", "id": .int(id), "method": .string(method), "params": params]
        guard let result = try await send(message, id: id, timeout: timeout) else { throw MCPError.badResponse }
        return result
    }

    func notify(_ method: String) async throws {
        _ = try await send(["jsonrpc": "2.0", "method": .string(method)], id: nil, timeout: 20)
    }

    func close() {
        closed = true
        refreshTask?.cancel()
    }

    /// Posts one message. Returns the `result` for requests, nil for notifications.
    private func send(_ message: JSONValue, id: Int?, timeout: TimeInterval, retried: Bool = false) async throws -> JSONValue? {
        if closed { throw MCPError.closed("") }
        if !retried, let expiry = credentials.expiresAt, expiry < Date().addingTimeInterval(30), credentials.refreshToken != nil {
            try await refreshCredentials()
        }
        var request = URLRequest(url: endpoint, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(mcpProtocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
        let token = credentials.accessToken
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let sessionID { request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id") }
        request.httpBody = message.data()

        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await MCPWeb.data(request)
        } catch let error as URLError where error.code == .timedOut {
            throw MCPError.timedOut
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
        if http.statusCode == 401 {
            guard !retried, credentials.refreshToken != nil else { throw MCPError.unauthorized }
            // Another call may have refreshed it while this one was on its way.
            if credentials.accessToken == token { try await refreshCredentials() }
            return try await send(message, id: id, timeout: timeout, retried: true)
        }
        guard (200..<300).contains(http.statusCode) else { throw MCPError.http(http.statusCode) }
        if let session = http.value(forHTTPHeaderField: "Mcp-Session-Id") { sessionID = session }
        guard let id else { return nil }

        let reply: JSONValue?
        if http.value(forHTTPHeaderField: "Content-Type")?.contains("text/event-stream") == true {
            reply = Self.eventStreamReply(data, id: id)
        } else {
            reply = JSONValue.parse(data)
        }
        guard let reply else { throw MCPError.badResponse }
        return try mcpResult(of: reply)
    }

    /// Refreshes once for all the calls waiting on it: a refresh token may work only once.
    private func refreshCredentials() async throws {
        if let refreshTask { return try await refreshTask.value }
        let task = Task { @MainActor in
            defer { refreshTask = nil }
            credentials = try await OAuth.refresh(credentials)
            onCredentialsChange?(credentials)
        }
        refreshTask = task
        try await task.value
    }

    /// The JSON-RPC response with `id` among an SSE body's `data:` events.
    nonisolated static func eventStreamReply(_ data: Data, id: Int) -> JSONValue? {
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        for event in text.components(separatedBy: "\n\n") {
            let payload = event.split(separator: "\n")
                .filter { $0.hasPrefix("data:") }
                .map { $0.dropFirst(5).trimmingCharacters(in: .whitespaces) }
                .joined(separator: "\n")
            guard let json = JSONValue.parse(Data(payload.utf8)), json["id"]?.intValue == id else { continue }
            return json
        }
        return nil
    }
}
