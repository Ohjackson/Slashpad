import Foundation

enum MCPError: LocalizedError, Equatable {
    case invalidURL
    case unauthorized
    case http(Int)
    case rpc(String)
    case badResponse
    case discovery(String)
    case oauth(String)
    case timedOut
    case signInTimedOut
    case closed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return String(localized: "Enter a server URL that starts with https://")
        case .unauthorized: return String(localized: "Your sign-in expired. Reconnect in Settings")
        case .http(let code): return String(localized: "The server responded with an error (\(code))")
        case .rpc(let message): return message
        case .badResponse: return String(localized: "Couldn't read the server's response")
        case .discovery(let message): return message
        case .oauth(let message): return String(localized: "Sign-in failed: \(message)")
        case .timedOut: return String(localized: "The server took too long to answer")
        case .signInTimedOut: return String(localized: "Sign-in timed out. Please connect again")
        case .closed(let detail):
            return detail.isEmpty ? String(localized: "The server stopped") : String(localized: "The server stopped: \(detail)")
        }
    }
}

struct MCPServerInfo: Equatable, Sendable {
    var name: String?
    var title: String?
}

struct MCPTool: Equatable, Sendable {
    var name: String
    var description: String
    var inputSchema: JSONValue
    var isReadOnly: Bool
}

let mcpProtocolVersion = "2025-06-18"

/// One MCP server, over whatever carries its JSON-RPC.
@MainActor
protocol MCPConnection: AnyObject {
    /// Sends a request and returns its `result`.
    func request(_ method: String, params: JSONValue, timeout: TimeInterval) async throws -> JSONValue
    func notify(_ method: String) async throws
    /// Safe to call more than once; also used while the app is quitting.
    func close()
}

extension MCPConnection {
    func initialize(timeout: TimeInterval = 30) async throws -> MCPServerInfo {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let result = try await request("initialize", params: [
            "protocolVersion": .string(mcpProtocolVersion),
            "capabilities": [:],
            "clientInfo": ["name": "Slashpad", "version": .string(version)],
        ], timeout: timeout)
        try await notify("notifications/initialized")
        let info = result["serverInfo"]
        return MCPServerInfo(name: info?["name"]?.stringValue,
                             title: info?["title"]?.stringValue ?? info?["name"]?.stringValue)
    }

    func listTools() async throws -> [MCPTool] {
        var tools: [MCPTool] = []
        var cursor: String?
        // A server that never stops paging is cut off.
        for _ in 0..<50 {
            let result = try await request("tools/list", params: cursor.map { ["cursor": .string($0)] } ?? [:], timeout: 30)
            tools += (result["tools"]?.arrayValue ?? []).compactMap { tool in
                guard let name = tool["name"]?.stringValue else { return nil }
                return MCPTool(name: name, description: tool["description"]?.stringValue ?? "",
                               inputSchema: tool["inputSchema"] ?? [:],
                               isReadOnly: tool["annotations"]?["readOnlyHint"]?.boolValue == true)
            }
            cursor = result["nextCursor"]?.stringValue
            if cursor == nil { break }
        }
        return tools
    }

    func callTool(_ name: String, arguments: JSONValue) async throws -> ToolOutput {
        let result = try await request("tools/call", params: [
            "name": .string(name), "arguments": arguments.objectValue == nil ? [:] : arguments,
        ], timeout: 120)
        var text = (result["content"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
        if text.isEmpty, let structured = result["structuredContent"] { text = structured.prettyText }
        return ToolOutput(text: text, isError: result["isError"]?.boolValue ?? false)
    }
}

/// The `result` of a JSON-RPC reply, or its error.
func mcpResult(of reply: JSONValue) throws -> JSONValue {
    if let error = reply["error"] {
        throw MCPError.rpc(error["message"]?.stringValue ?? String(localized: "The server refused the request"))
    }
    guard let result = reply["result"] else { throw MCPError.badResponse }
    return result
}
