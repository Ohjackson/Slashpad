import Foundation
import Observation

struct MCPServerConfig: Codable, Identifiable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// Streamable HTTP at a URL.
        case remote
        /// A command run on this Mac.
        case local
    }

    var id = UUID()
    var name: String
    var kind: Kind
    /// The URL, or the command line.
    var address: String
    /// Whether its tools are offered to the model.
    var isEnabled = true
}

enum MCPServerStatus: Equatable, Sendable {
    case disconnected, connecting, connected
    case needsSignIn
    case failed(String)
}

struct MCPServerState: Identifiable, Equatable, Sendable {
    var config: MCPServerConfig
    var status: MCPServerStatus
    var toolCount: Int
    var id: UUID { config.id }
}

/// Every configured MCP server and its connection.
@MainActor
@Observable
final class MCPManager: ToolProviding {
    private var statuses: [UUID: MCPServerStatus] = [:]
    private var serverTools: [UUID: [MCPTool]] = [:]
    @ObservationIgnored private var connections: [UUID: MCPConnection] = [:]
    /// Tells a connection attempt whether it is still the latest one for its server.
    @ObservationIgnored private var attempts: [UUID: UUID] = [:]
    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let credentials: CredentialStoring

    init(settings: Settings, credentials: CredentialStoring = KeychainCredentialStore()) {
        self.settings = settings
        self.credentials = credentials
    }

    var servers: [MCPServerState] {
        settings.mcpServers.map {
            MCPServerState(config: $0, status: statuses[$0.id] ?? .disconnected, toolCount: serverTools[$0.id]?.count ?? 0)
        }
    }

    /// The tools of the servers that are connected and switched on.
    var availableTools: [ToolDescriptor] {
        ToolNames.assign(settings.mcpServers.filter { $0.isEnabled && statuses[$0.id] == .connected }.flatMap { server in
            (serverTools[server.id] ?? []).map { tool in
                ToolDescriptor(exposedName: tool.name, serverID: server.id, serverName: server.name, toolName: tool.name,
                               description: tool.description, inputSchema: tool.inputSchema, isReadOnly: tool.isReadOnly)
            }
        })
    }

    func call(_ tool: ToolDescriptor, arguments: JSONValue) async throws -> ToolOutput {
        guard let connection = connections[tool.serverID], statuses[tool.serverID] == .connected else {
            throw MCPError.closed("")
        }
        do {
            return try await connection.callTool(tool.toolName, arguments: arguments)
        } catch MCPError.unauthorized {
            statuses[tool.serverID] = .needsSignIn
            throw MCPError.unauthorized
        }
    }

    /// At launch: connects the saved servers without ever opening the browser.
    func connectAll() async {
        let tasks = settings.mcpServers.map { server in Task { await connect(server.id, interactive: false) } }
        for task in tasks { await task.value }
    }

    /// Saves a server the user typed in and connects to it, signing in through the browser if asked to.
    /// The server stays in the list when connecting fails; its status says why.
    @discardableResult
    func add(name: String, kind: MCPServerConfig.Kind, address: String) async throws -> UUID {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        var name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .remote:
            guard let url = URL(string: address), OAuth.isSecureWebURL(url) else { throw MCPError.invalidURL }
            if name.isEmpty { name = url.host ?? address }
        case .local:
            guard !address.isEmpty else { throw MCPError.closed("") }
            if name.isEmpty { name = String(address.split(separator: " ").first ?? "MCP") }
        }
        let server = MCPServerConfig(name: name, kind: kind, address: address)
        settings.mcpServers.append(server)
        await connect(server.id, interactive: true)
        return server.id
    }

    /// Connects or reconnects. `interactive` allows the browser sign-in.
    func connect(_ id: UUID, interactive: Bool) async {
        guard let server = settings.mcpServers.first(where: { $0.id == id }) else { return }
        drop(id)
        let attempt = UUID()
        attempts[id] = attempt
        statuses[id] = .connecting
        var opened: MCPConnection?
        do {
            let (connection, tools) = try await open(server, interactive: interactive) { opened = $0 }
            guard attempts[id] == attempt else { return connection.close() }
            connections[id] = connection
            serverTools[id] = tools
            statuses[id] = .connected
        } catch {
            opened?.close()
            guard attempts[id] == attempt else { return }
            if error as? MCPError == .unauthorized {
                statuses[id] = .needsSignIn
            } else {
                statuses[id] = .failed(error.localizedDescription)
            }
        }
    }

    /// Ends the connection and keeps the server and its sign-in.
    func disconnect(_ id: UUID) {
        attempts[id] = nil
        drop(id)
        statuses[id] = .disconnected
    }

    func remove(_ id: UUID) {
        disconnect(id)
        statuses[id] = nil
        credentials.delete(id.uuidString)
        settings.mcpServers.removeAll { $0.id == id }
        settings.allowedTools = settings.allowedTools.filter { $0.serverID != id }
    }

    func setEnabled(_ enabled: Bool, for id: UUID) {
        guard let index = settings.mcpServers.firstIndex(where: { $0.id == id }) else { return }
        settings.mcpServers[index].isEnabled = enabled
    }

    /// Ends every connection and local server process; call while the app quits.
    func shutdown() {
        settings.mcpServers.forEach { disconnect($0.id) }
    }

    private func open(_ server: MCPServerConfig, interactive: Bool,
                      created: (MCPConnection) -> Void) async throws -> (MCPConnection, [MCPTool]) {
        switch server.kind {
        case .local:
            let connection = MCPStdioConnection(command: server.address)
            connections[server.id] = connection // so that quitting mid-connect ends the process too
            created(connection)
            connection.onClose = { [weak self, weak connection] error in
                guard let self, let connection, self.connections[server.id] === connection else { return }
                self.drop(server.id)
                self.statuses[server.id] = .failed(error.localizedDescription)
            }
            try connection.start()
            _ = try await connection.initialize()
            return (connection, try await connection.listTools())
        case .remote:
            guard let url = URL(string: server.address), OAuth.isSecureWebURL(url) else { throw MCPError.invalidURL }
            let account = server.id.uuidString
            var stored = credentials.load(account) ?? MCPCredentials()
            var signedIn = false
            while true {
                let connection = MCPHTTPConnection(endpoint: url, credentials: stored)
                connection.onCredentialsChange = { [credentials] in credentials.save($0, for: account) }
                created(connection)
                do {
                    _ = try await connection.initialize()
                    return (connection, try await connection.listTools())
                } catch MCPError.unauthorized where interactive && !signedIn {
                    signedIn = true
                    stored = try await OAuth.connect(endpoint: url)
                    credentials.save(stored, for: account)
                }
            }
        }
    }

    private func drop(_ id: UUID) {
        connections.removeValue(forKey: id)?.close()
        serverTools[id] = nil
    }
}
