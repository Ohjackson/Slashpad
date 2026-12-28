import Foundation

enum OllamaError: LocalizedError, Equatable {
    case notRunning
    case modelNotFound(String)
    case timedOut
    case server(String)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .notRunning: return String(localized: "Ollama isn't running")
        case .modelNotFound(let model): return String(localized: "The model \(model) isn't installed")
        case .timedOut: return String(localized: "Ollama took too long to answer")
        case .server(let message): return String(localized: "Ollama error: \(message)")
        case .badResponse: return String(localized: "Couldn't read Ollama's response")
        }
    }
}

/// How requests reach Ollama; tests swap in their own.
protocol OllamaTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, Int)
    /// The status code and the body as it arrives. Ending the iteration cancels the request.
    func stream(for request: URLRequest) async throws -> (Int, AsyncThrowingStream<Data, Error>)
}

struct URLSessionTransport: OllamaTransport {
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:] // 127.0.0.1 never goes through a proxy
        session = URLSession(configuration: configuration)
    }

    func data(for request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw OllamaError.badResponse }
        return (data, http.statusCode)
    }

    func stream(for request: URLRequest) async throws -> (Int, AsyncThrowingStream<Data, Error>) {
        let task = session.dataTask(with: request)
        let (chunks, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        let delegate = ChunkDelegate(chunks: continuation)
        task.delegate = delegate
        continuation.onTermination = { _ in task.cancel() }
        let status = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { response in
                delegate.awaitResponse(response)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        return (status, chunks)
    }
}

private final class ChunkDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var response: CheckedContinuation<Int, Error>?
    private let chunks: AsyncThrowingStream<Data, Error>.Continuation

    init(chunks: AsyncThrowingStream<Data, Error>.Continuation) {
        self.chunks = chunks
    }

    func awaitResponse(_ continuation: CheckedContinuation<Int, Error>) {
        lock.withLock { response = continuation }
    }

    private func takeResponse() -> CheckedContinuation<Int, Error>? {
        lock.withLock {
            defer { response = nil }
            return response
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        takeResponse()?.resume(returning: (response as? HTTPURLResponse)?.statusCode ?? 0)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        chunks.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        takeResponse()?.resume(throwing: error ?? OllamaError.badResponse)
        chunks.finish(throwing: error)
    }
}

struct OllamaModel: Equatable, Sendable, Identifiable {
    var name: String
    var size: Int
    /// nil when `/api/tags` doesn't say; ask `/api/show` then.
    var capabilities: Set<String>?
    var id: String { name }
}

struct OllamaToolCall: Codable, Equatable, Sendable {
    struct Function: Codable, Equatable, Sendable {
        var name: String
        var arguments: JSONValue?
    }
    var function: Function
}

struct OllamaMessage: Codable, Equatable, Sendable {
    var role: String
    var content: String
    var images: [String]?
    var toolCalls: [OllamaToolCall]?
    var toolName: String?

    enum CodingKeys: String, CodingKey {
        case role, content, images
        case toolCalls = "tool_calls"
        case toolName = "tool_name"
    }
}

struct OllamaChatRequest: Sendable {
    var model: String
    var messages: [OllamaMessage]
    var tools: [JSONValue] = []
    /// nil: the model can't think, so the field is left out.
    var think: Bool?
    var contextSize: Int
}

struct OllamaChatChunk: Equatable, Sendable {
    var content = ""
    var toolCalls: [OllamaToolCall] = []
    var done = false
    var promptTokens: Int?
    var responseTokens: Int?
}

/// Ollama's local HTTP API. Nothing is sent anywhere else.
struct OllamaClient: Sendable {
    static let baseURL = URL(string: "http://127.0.0.1:11434")!
    static let keepAlive = "15m"

    var transport: OllamaTransport = URLSessionTransport()

    func models() async throws -> [OllamaModel] {
        let reply = try await json("api/tags", body: nil, timeout: 5)
        guard let list = reply["models"]?.arrayValue else { throw OllamaError.badResponse }
        return list.compactMap { item in
            guard let name = item["name"]?.stringValue else { return nil }
            return OllamaModel(name: name, size: item["size"]?.intValue ?? 0,
                               capabilities: item["capabilities"]?.arrayValue.map { Set($0.compactMap(\.stringValue)) })
        }
    }

    func capabilities(of model: String) async throws -> Set<String> {
        let reply = try await json("api/show", body: ["model": .string(model)], model: model, timeout: 10)
        return Set(reply["capabilities"]?.arrayValue?.compactMap(\.stringValue) ?? [])
    }

    /// The models in memory right now.
    func loadedModels() async throws -> Set<String> {
        let reply = try await json("api/ps", body: nil, timeout: 5)
        return Set(reply["models"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? [])
    }

    /// Loads the model into memory before the first question.
    func warmUp(model: String, contextSize: Int) async throws {
        _ = try await json("api/chat", body: [
            "model": .string(model), "messages": [], "stream": false,
            "keep_alive": .string(Self.keepAlive), "options": ["num_ctx": .int(contextSize)],
        ], model: model, timeout: 300)
    }

    func unload(model: String) async throws {
        _ = try await json("api/chat", body: ["model": .string(model), "messages": [], "stream": false, "keep_alive": 0],
                           model: model, timeout: 30)
    }

    func chat(_ chat: OllamaChatRequest) -> AsyncThrowingStream<OllamaChatChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try Self.chatURLRequest(chat)
                    let (status, chunks) = try await transport.stream(for: request)
                    var lines = LineBuffer()
                    var errorBody = Data()
                    var finished = false
                    for try await data in chunks {
                        guard (200..<300).contains(status) else {
                            errorBody.append(data)
                            continue
                        }
                        for line in lines.append(data) {
                            let chunk = try Self.chunk(from: line, model: chat.model)
                            finished = finished || chunk.done
                            continuation.yield(chunk)
                        }
                    }
                    try Task.checkCancellation()
                    guard (200..<300).contains(status) else {
                        throw Self.error(status: status, body: errorBody, model: chat.model)
                    }
                    if let line = lines.finish() {
                        let chunk = try Self.chunk(from: line, model: chat.model)
                        finished = finished || chunk.done
                        continuation.yield(chunk)
                    }
                    guard finished else { throw OllamaError.badResponse }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.translate(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func chatURLRequest(_ chat: OllamaChatRequest) throws -> URLRequest {
        struct Body: Encodable {
            let model: String
            let messages: [OllamaMessage]
            let tools: [JSONValue]?
            let think: Bool?
            let stream = true
            let keep_alive = OllamaClient.keepAlive
            let options: [String: Int]
        }
        var request = URLRequest(url: baseURL.appendingPathComponent("api/chat"), timeoutInterval: 300)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Body(
            model: chat.model, messages: chat.messages, tools: chat.tools.isEmpty ? nil : chat.tools,
            think: chat.think, options: ["num_ctx": chat.contextSize]))
        return request
    }

    static func chunk(from line: Data, model: String) throws -> OllamaChatChunk {
        struct Wire: Decodable {
            struct Message: Decodable {
                var content: String?
                var tool_calls: [OllamaToolCall]?
            }
            var message: Message?
            var done: Bool?
            var prompt_eval_count: Int?
            var eval_count: Int?
            var error: String?
        }
        guard let wire = try? JSONDecoder().decode(Wire.self, from: line) else { throw OllamaError.badResponse }
        if let error = wire.error { throw self.error(message: error, model: model) }
        return OllamaChatChunk(content: wire.message?.content ?? "", toolCalls: wire.message?.tool_calls ?? [],
                               done: wire.done ?? false, promptTokens: wire.prompt_eval_count, responseTokens: wire.eval_count)
    }

    private func json(_ path: String, body: JSONValue?, model: String = "", timeout: TimeInterval) async throws -> JSONValue {
        var request = URLRequest(url: Self.baseURL.appendingPathComponent(path), timeoutInterval: timeout)
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body.data()
        }
        do {
            let (data, status) = try await transport.data(for: request)
            guard (200..<300).contains(status) else { throw Self.error(status: status, body: data, model: model) }
            guard let reply = JSONValue.parse(data) else { throw OllamaError.badResponse }
            return reply
        } catch {
            throw Self.translate(error)
        }
    }

    private static func error(status: Int, body: Data, model: String) -> OllamaError {
        let message = JSONValue.parse(body)?["error"]?.stringValue
        if status == 404, !model.isEmpty { return .modelNotFound(model) }
        return error(message: message ?? "HTTP \(status)", model: model)
    }

    private static func error(message: String, model: String) -> OllamaError {
        if message.contains("model"), message.contains("not found") { return .modelNotFound(model) }
        return .server(message)
    }

    static func translate(_ error: Error) -> Error {
        if error is OllamaError || error is CancellationError { return error }
        guard let url = error as? URLError else { return OllamaError.server(error.localizedDescription) }
        switch url.code {
        case .cancelled: return CancellationError()
        case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet: return OllamaError.notRunning
        case .timedOut: return OllamaError.timedOut
        default: return OllamaError.server(url.localizedDescription)
        }
    }
}
