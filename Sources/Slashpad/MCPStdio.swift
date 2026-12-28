import Foundation

/// A local MCP server: a command the user typed, run through the login shell, speaking
/// one JSON-RPC message per line on its standard input and output.
@MainActor
final class MCPStdioConnection: MCPConnection {
    let command: String
    /// The server process ended or closed its output.
    var onClose: ((MCPError) -> Void)?
    private var process: Process?
    private var input: FileHandle?
    private let writer = DispatchQueue(label: "Slashpad.mcp-stdin")
    private let errorTail = ErrorTail()
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var nextID = 1
    private var closed = false

    init(command: String) {
        self.command = command
    }

    var processIdentifier: Int32? { process?.processIdentifier }

    func start() throws {
        guard process == nil, !closed else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        // Writing to a server that has quit must fail, not kill the app.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        Self.read(stdout.fileHandleForReading, into: self)
        errorTail.read(stderr.fileHandleForReading)
        try process.run()
        self.process = process
        input = stdin.fileHandleForWriting
    }

    func request(_ method: String, params: JSONValue, timeout: TimeInterval) async throws -> JSONValue {
        guard !closed, process != nil else { throw MCPError.closed(errorTail.text) }
        try Task.checkCancellation()
        let id = nextID
        nextID += 1
        let timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled else { return }
            self?.abandon(id, with: MCPError.timedOut)
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume(throwing: CancellationError()) }
                pending[id] = continuation
                write(["jsonrpc": "2.0", "id": .int(id), "method": .string(method), "params": params])
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.abandon(id, with: CancellationError()) }
        }
    }

    func notify(_ method: String) async throws {
        guard !closed else { throw MCPError.closed(errorTail.text) }
        write(["jsonrpc": "2.0", "method": .string(method)])
    }

    /// Closes stdin and ends the whole process tree; anything still alive a second later is killed.
    func close() {
        close(with: .closed(""))
    }

    private func close(with error: MCPError) {
        guard !closed else { return }
        closed = true
        fail(with: error)
        // After the writes already queued: using a closed handle would crash the app.
        writer.async { [input] in try? input?.close() }
        input = nil
        guard let process, process.isRunning else { return }
        let pids = Self.tree(of: process.processIdentifier)
        pids.forEach { _ = kill($0, SIGTERM) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
            if process.isRunning { pids.forEach { _ = kill($0, SIGKILL) } }
        }
    }

    private func abandon(_ id: Int, with error: Error) {
        guard let continuation = pending.removeValue(forKey: id) else { return }
        if !closed { write(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": .int(id)]]) }
        continuation.resume(throwing: error)
    }

    private func write(_ message: JSONValue) {
        guard let input else { return }
        let line = message.data() + Data([0x0A])
        writer.async { try? input.write(contentsOf: line) }
    }

    private func receive(_ line: Data) {
        // Anything that isn't JSON-RPC (a startup banner, say) is skipped.
        guard let message = JSONValue.parse(line), message.objectValue != nil else { return }
        if let method = message["method"]?.stringValue {
            // The server asking something of us: only ping is offered.
            guard let id = message["id"] else { return }
            if method == "ping" {
                write(["jsonrpc": "2.0", "id": id, "result": [:]])
            } else {
                write(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"]])
            }
            return
        }
        guard let id = message["id"]?.intValue, let continuation = pending.removeValue(forKey: id) else { return }
        do {
            continuation.resume(returning: try mcpResult(of: message))
        } catch {
            continuation.resume(throwing: error)
        }
    }

    private func outputEnded() {
        guard !closed else { return }
        let error = MCPError.closed(errorTail.text)
        close(with: error)
        onClose?(error)
    }

    private func fail(with error: MCPError) {
        let waiting = pending
        pending = [:]
        waiting.values.forEach { $0.resume(throwing: error) }
    }

    /// Lines arrive on a background queue and are handled in order on the main one.
    private nonisolated static func read(_ handle: FileHandle, into connection: MCPStdioConnection) {
        let lines = LockedLines()
        handle.readabilityHandler = { [weak connection] handle in
            let data = handle.availableData
            let target = connection
            if data.isEmpty {
                handle.readabilityHandler = nil
                // Leaves a moment for stderr to explain why.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    MainActor.assumeIsolated { target?.outputEnded() }
                }
                return
            }
            for line in lines.append(data) {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { target?.receive(line) }
                }
            }
        }
    }

    /// The process and everything it started.
    private static func tree(of pid: pid_t) -> [pid_t] {
        var pids = [pid]
        var index = 0
        while index < pids.count, pids.count < 256 {
            var children = [pid_t](repeating: 0, count: 64)
            let count = proc_listchildpids(pids[index], &children, Int32(children.count * MemoryLayout<pid_t>.size))
            if count > 0 { pids += children.prefix(Int(count)).filter { $0 > 0 && !pids.contains($0) } }
            index += 1
        }
        return pids
    }
}

private final class LockedLines: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = LineBuffer()

    func append(_ data: Data) -> [Data] {
        lock.withLock { buffer.append(data) }
    }
}

/// Keeps the end of what a server wrote to stderr, to explain a failure.
private final class ErrorTail: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func read(_ handle: FileHandle) {
        handle.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty, let self else {
                handle.readabilityHandler = nil
                return
            }
            self.lock.withLock {
                self.data.append(chunk)
                if self.data.count > 4096 { self.data = Data(self.data.suffix(2048)) }
            }
        }
    }

    var text: String {
        let text = lock.withLock { String(decoding: data, as: UTF8.self) }
        let line = text.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        return String(line.suffix(200))
    }
}
