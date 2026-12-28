import XCTest
@testable import Slashpad

/// Stands in for Ollama: each `/api/chat` takes the next scripted reply, cut into the given chunks.
final class FakeOllama: OllamaTransport, @unchecked Sendable {
    struct Reply {
        var chunks: [Data]
        var status = 200
        /// Leaves the stream open after the last chunk, as a model still writing would.
        var hangs = false
    }

    private let lock = NSLock()
    private var replies: [Reply] = []
    private var requests: [JSONValue] = []
    var capabilities: [String] = ["completion", "tools", "thinking"]
    var isDown = false
    /// Holds back `/api/show` and warm-ups, like a model still loading.
    var delay: Duration?

    var chatRequests: [JSONValue] { lock.withLock { requests } }

    func add(_ reply: Reply) {
        lock.withLock { replies.append(reply) }
    }

    func say(_ text: String, tokens: (Int, Int) = (10, 5)) {
        add(Reply(chunks: [Self.line(content: text), Self.done(tokens)]))
    }

    func ask(_ tool: String, _ arguments: JSONValue = [:]) {
        add(Reply(chunks: [Self.line(content: "", calls: [["function": ["name": .string(tool), "arguments": arguments]]]), Self.done((10, 5))]))
    }

    static func line(content: String, calls: [JSONValue] = []) -> Data {
        var message: [String: JSONValue] = ["role": "assistant", "content": .string(content)]
        if !calls.isEmpty { message["tool_calls"] = .array(calls) }
        return JSONValue.object(["message": .object(message), "done": false]).data() + Data("\n".utf8)
    }

    static func done(_ tokens: (Int, Int)) -> Data {
        JSONValue.object(["done": true, "prompt_eval_count": .int(tokens.0), "eval_count": .int(tokens.1)]).data() + Data("\n".utf8)
    }

    func data(for request: URLRequest) async throws -> (Data, Int) {
        if let delay, ["/api/show", "/api/chat"].contains(request.url!.path) { try await Task.sleep(for: delay) }
        if isDown { throw URLError(.cannotConnectToHost) }
        let reply: JSONValue
        switch request.url!.path {
        case "/api/tags":
            reply = ["models": [["name": "test-model", "size": 1, "capabilities": .array(capabilities.map { .string($0) })]]]
        case "/api/show":
            reply = ["capabilities": .array(capabilities.map { .string($0) })]
        case "/api/ps":
            reply = ["models": []]
        default:
            reply = ["done": true]
        }
        return (reply.data(), 200)
    }

    func stream(for request: URLRequest) async throws -> (Int, AsyncThrowingStream<Data, Error>) {
        if isDown { throw URLError(.cannotConnectToHost) }
        let reply: Reply = lock.withLock {
            requests.append(JSONValue.parse(request.httpBody ?? Data()) ?? .null)
            return replies.isEmpty ? Reply(chunks: [Self.done((1, 1))]) : replies.removeFirst()
        }
        let (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        reply.chunks.forEach { continuation.yield($0) }
        if !reply.hangs { continuation.finish() }
        return (reply.status, stream)
    }
}

@MainActor
final class FakeTools: ToolProviding {
    let server = UUID()
    private(set) var calls: [(String, JSONValue)] = []
    var output = ToolOutput(text: "result")
    var readOnly: Set<String> = ["look"]

    var availableTools: [ToolDescriptor] {
        ["look", "change"].map {
            ToolDescriptor(exposedName: $0, serverID: server, serverName: "Fake", toolName: $0, description: $0,
                           inputSchema: ["type": "object"], isReadOnly: readOnly.contains($0))
        }
    }

    func call(_ tool: ToolDescriptor, arguments: JSONValue) async throws -> ToolOutput {
        calls.append((tool.toolName, arguments))
        return output
    }
}

/// A chat engine on a temporary folder and its own preferences.
@MainActor
final class Fixture {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("slashpad-tests-\(UUID().uuidString)")
    let ollama = FakeOllama()
    let tools = FakeTools()
    let settings: Settings
    let store: ChatStore
    let models: ModelCenter
    let engine: ChatEngine

    var url: URL { folder.appendingPathComponent("conversations.json") }

    init(client: OllamaClient? = nil) {
        // A path as the suite name keeps the preferences file inside the temporary folder.
        settings = Settings(defaults: UserDefaults(suiteName: folder.appendingPathComponent("preferences").path)!)
        settings.preferredModel = "test-model"
        store = ChatStore(url: folder.appendingPathComponent("conversations.json"), settings: settings)
        models = ModelCenter(client: client ?? OllamaClient(transport: ollama))
        engine = ChatEngine(store: store, models: models, settings: settings, tools: tools)
    }

    deinit {
        // Queued writes must land before their folder goes.
        let store = store
        if Thread.isMainThread { MainActor.assumeIsolated { store.flush() } }
        try? FileManager.default.removeItem(at: folder)
    }

    var id: UUID { store.selectedID }
    var messages: [Message] { store.selected.messages }
}

@MainActor
func eventually(_ what: String = "condition", timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line,
                _ condition: () -> Bool) async throws {
    let end = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() > end { XCTFail("Timed out waiting for \(what)", file: file, line: line); throw CancellationError() }
        try await Task.sleep(for: .milliseconds(10))
    }
}
