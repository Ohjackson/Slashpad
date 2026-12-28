import XCTest
@testable import Slashpad

/// A tiny MCP server: two tools over two pages, one read-only, plus a ping of its own.
private let script = #"""
import json, sys, time

def send(message):
    sys.stdout.write(json.dumps(message, ensure_ascii=False) + "\n")
    sys.stdout.flush()

print("starting up", flush=True)
print("a log line", file=sys.stderr, flush=True)
for line in sys.stdin:
    message = json.loads(line)
    method, ident = message.get("method"), message.get("id")
    if ident is None or method is None:
        continue
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": "p1", "method": "ping"})
        send({"jsonrpc": "2.0", "id": ident, "result": {"serverInfo": {"name": "script", "title": "스크립트"}}})
    elif method == "tools/list":
        if message["params"].get("cursor") == "2":
            send({"jsonrpc": "2.0", "id": ident, "result": {"tools": [{"name": "slow"}]}})
        else:
            send({"jsonrpc": "2.0", "id": ident, "result": {"nextCursor": "2", "tools": [
                {"name": "echo", "description": "Echo", "annotations": {"readOnlyHint": True},
                 "inputSchema": {"type": "object", "properties": {"text": {"type": "string"}}}}]}})
    elif method == "tools/call":
        name = message["params"]["name"]
        if name == "slow":
            continue
        if name == "quit":
            print("bye now", file=sys.stderr, flush=True)
            sys.exit(3)
        send({"jsonrpc": "2.0", "id": ident, "result": {"content": [{"type": "text", "text": message["params"]["arguments"]["text"]}]}})
"""#

private final class MemoryCredentials: CredentialStoring, @unchecked Sendable {
    func load(_ account: String) -> MCPCredentials? { nil }
    func save(_ credentials: MCPCredentials, for account: String) {}
    func delete(_ account: String) {}
}

@MainActor
final class MCPTests: XCTestCase {
    private func command(in folder: URL) throws -> String {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("server.py")
        try Data(script.utf8).write(to: file)
        return "/usr/bin/python3 -I '\(file.path)'"
    }

    func testStdioServerThroughTheManager() async throws {
        let f = Fixture()
        let manager = MCPManager(settings: f.settings, credentials: MemoryCredentials())
        let id = try await manager.add(name: "Script", kind: .local, address: command(in: f.folder))
        defer { manager.shutdown() }
        XCTAssertEqual(manager.servers.first?.status, .connected)
        XCTAssertEqual(manager.servers.first?.toolCount, 2)
        let tools = manager.availableTools
        XCTAssertEqual(tools.map(\.exposedName), ["echo", "slow"])
        XCTAssertEqual(tools.map(\.isReadOnly), [true, false])
        let output = try await manager.call(tools[0], arguments: ["text": "안녕 🌊"])
        XCTAssertEqual(output, ToolOutput(text: "안녕 🌊"))

        manager.setEnabled(false, for: id)
        XCTAssertTrue(manager.availableTools.isEmpty)
        manager.setEnabled(true, for: id)
        manager.remove(id)
        XCTAssertTrue(manager.servers.isEmpty)
    }

    func testStdioTimeoutCancelAndExit() async throws {
        let f = Fixture()
        let connection = MCPStdioConnection(command: try command(in: f.folder))
        try connection.start()
        defer { connection.close() }
        let info = try await connection.initialize()
        XCTAssertEqual(info, MCPServerInfo(name: "script", title: "스크립트"))

        do {
            _ = try await connection.request("tools/call", params: ["name": "slow"], timeout: 0.2)
            XCTFail("expected a time-out")
        } catch {
            XCTAssertEqual(error as? MCPError, .timedOut)
        }

        let call = Task { try await connection.callTool("slow", arguments: [:]) }
        try await Task.sleep(for: .milliseconds(50))
        call.cancel()
        do {
            _ = try await call.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }

        do {
            _ = try await connection.callTool("quit", arguments: [:])
            XCTFail("expected the server to be gone")
        } catch {
            guard case MCPError.closed(let detail) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(detail, "bye now")
        }
    }

    func testClosingEndsTheChildProcess() async throws {
        let f = Fixture()
        let connection = MCPStdioConnection(command: try command(in: f.folder) + "; true")
        try connection.start()
        _ = try await connection.initialize()
        let pid = try XCTUnwrap(connection.processIdentifier)
        connection.close()
        try await eventually("exit") { kill(pid, 0) != 0 }
    }

    func testAFailingCommandIsReported() async throws {
        let f = Fixture()
        let manager = MCPManager(settings: f.settings, credentials: MemoryCredentials())
        try await manager.add(name: "", kind: .local, address: "echo nope >&2; exit 1")
        guard case .failed(let message) = manager.servers.first?.status else { return XCTFail("\(manager.servers)") }
        XCTAssertTrue(message.contains("nope"), message)
        do {
            try await manager.add(name: "x", kind: .remote, address: "http://example.com/mcp")
            XCTFail("plain http to another computer must be refused")
        } catch {
            XCTAssertEqual(error as? MCPError, .invalidURL)
        }
    }

    func testClashingToolNamesGetAServerPrefixAndMapBack() {
        let ids = [UUID(), UUID(), UUID()]
        func tool(_ server: Int, _ serverName: String, _ name: String) -> ToolDescriptor {
            ToolDescriptor(exposedName: name, serverID: ids[server], serverName: serverName, toolName: name,
                           description: "", inputSchema: [:], isReadOnly: false)
        }
        let named = ToolNames.assign([tool(0, "Tasks", "list"), tool(1, "노트", "list"), tool(2, "Tasks", "list"),
                                      tool(0, "Tasks", "add.todo")])
        XCTAssertEqual(named.map(\.exposedName), ["Tasks__list", "s2__list", "Tasks__list_2", "add_todo"])
        XCTAssertEqual(named.map(\.toolName), ["list", "list", "list", "add.todo"])
        XCTAssertEqual(named.map(\.serverID), [ids[0], ids[1], ids[2], ids[0]])
    }

    func testEventStreamReplyAndOAuthAddresses() {
        let body = Data("event: message\r\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"x\"}\r\n\r\ndata: {\"id\":3,\r\ndata: \"result\":{}}\r\n\r\n".utf8)
        XCTAssertEqual(MCPHTTPConnection.eventStreamReply(body, id: 3)?["result"], [:])
        XCTAssertTrue(OAuth.isSecureWebURL(URL(string: "http://127.0.0.1:8080/a")!))
        XCTAssertFalse(OAuth.isSecureWebURL(URL(string: "http://localhost.example.com")!))
        XCTAssertFalse(OAuth.isSecureWebURL(URL(string: "file:///Applications/Calculator.app")!))
    }
}
