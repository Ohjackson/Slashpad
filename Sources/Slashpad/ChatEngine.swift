import Foundation
import Observation

struct ContextUsage: Equatable, Sendable {
    enum Level: Sendable { case normal, warning, critical }

    var used: Int
    var limit: Int
    /// A rough count of what the tool definitions take.
    var toolEstimate: Int

    var fraction: Double { limit > 0 ? min(1, Double(used) / Double(limit)) : 0 }
    var level: Level { fraction >= 0.95 ? .critical : fraction >= 0.8 ? .warning : .normal }
}

struct ToolApproval: Identifiable, Equatable, Sendable {
    /// The tool call's id.
    var id: UUID
    var conversationID: UUID
    var serverName: String
    var toolName: String
    var arguments: JSONValue
}

enum ApprovalDecision: Sendable {
    case allow, alwaysAllow, deny
}

/// Runs the conversations: one request per conversation at a time, whatever windows are open.
@MainActor
@Observable
final class ChatEngine {
    static let maxToolRounds = 8

    private final class Run {
        var task: Task<Void, Never>?
        var messageID: UUID?
        /// The model this run is waiting on.
        var model: String?
        var buffer = ""
        var flushTask: Task<Void, Never>?
        var lastFlush = ContinuousClock.now - .seconds(1)
        var approval: CheckedContinuation<ApprovalDecision?, Never>?
        let start = ContinuousClock.now
        /// Time spent waiting for the user to approve tools.
        var paused: Duration = .zero

        var elapsed: TimeInterval { (ContinuousClock.now - start - paused) / .seconds(1) }
    }

    private var runs: [UUID: Run] = [:]
    private(set) var pendingApprovals: [UUID: ToolApproval] = [:]
    /// Why the last request of a conversation failed.
    private(set) var failures: [UUID: OllamaError] = [:]
    /// Conversations being summarized to continue elsewhere.
    private(set) var summarizing: Set<UUID> = []
    /// Failures that came from summarizing, so that retrying summarizes again.
    @ObservationIgnored private var failedSummaries: Set<UUID> = []

    @ObservationIgnored let store: ChatStore
    @ObservationIgnored let models: ModelCenter
    @ObservationIgnored let settings: Settings
    @ObservationIgnored var tools: ToolProviding?
    /// Streamed text reaches the screen at most this often (20 times a second).
    @ObservationIgnored var flushInterval: Duration = .milliseconds(50)
    @ObservationIgnored var now: () -> Date = { Date() }

    private var client: OllamaClient { models.client }

    init(store: ChatStore, models: ModelCenter, settings: Settings, tools: ToolProviding? = nil) {
        self.store = store
        self.models = models
        self.settings = settings
        self.tools = tools
        store.onDelete = { [weak self] id in
            self?.stop(id)
            self?.failures[id] = nil
        }
    }

    func isGenerating(_ id: UUID) -> Bool {
        runs[id] != nil
    }

    /// Seconds spent on the answer being written, or nil when there is none.
    func elapsed(_ id: UUID) -> TimeInterval? {
        runs[id]?.elapsed
    }

    /// Sends a question. False when there's nothing to send or an answer is still being written.
    @discardableResult
    func send(_ text: String, images: [Data] = [], in id: UUID) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !images.isEmpty, runs[id] == nil, let conversation = store[id] else { return false }
        failures[id] = nil
        failedSummaries.remove(id)
        store.update(id) {
            if conversation.messages.isEmpty { $0.model = models.resolve($0.model) }
            if $0.title.isEmpty { $0.title = Conversation.title(from: text) }
            $0.messages.append(Message(role: .user, content: text, images: images))
            $0.updatedAt = Date()
        }
        store.save()
        start(id)
        return true
    }

    /// Asks again after a failure, without adding the question a second time. Tools that
    /// already ran are not run again: the model continues from their results.
    @discardableResult
    func retry(_ id: UUID) -> Bool {
        guard runs[id] == nil, failures[id] != nil, store[id] != nil else { return false }
        failures[id] = nil
        if failedSummaries.remove(id) != nil {
            Task { await continueInNewConversation(from: id) }
            return true
        }
        store.update(id) { conversation in
            while conversation.messages.last?.role == .assistant, conversation.messages.last?.state == .failed {
                conversation.messages.removeLast()
            }
        }
        guard let last = store[id]?.messages.last, last.role != .assistant else { return false }
        start(id)
        return true
    }

    private func start(_ id: UUID) {
        let run = Run()
        runs[id] = run
        run.task = Task { await generate(id, run) }
    }

    /// Ends every request, keeping what has arrived; used when the app quits.
    func stopAll() {
        Array(runs.keys).forEach(stop)
    }

    /// Ends the request and keeps what has arrived so far.
    func stop(_ id: UUID) {
        guard let run = runs[id] else { return }
        flush(id, run)
        store.update(id) { conversation in
            var unanswered: [ToolCall] = []
            for index in conversation.messages.indices {
                if conversation.messages[index].state == .streaming { conversation.messages[index].state = .stopped }
                for call in conversation.messages[index].toolCalls.indices
                where [.pending, .awaitingApproval, .running].contains(conversation.messages[index].toolCalls[call].state) {
                    conversation.messages[index].toolCalls[call].state = .failed
                    conversation.messages[index].toolCalls[call].result = String(localized: "Stopped")
                    unanswered.append(conversation.messages[index].toolCalls[call])
                }
            }
            // The model expects an answer for every call it made.
            conversation.messages += unanswered.map {
                Message(role: .tool, content: String(localized: "Stopped"), toolName: $0.name, serverName: $0.serverName)
            }
            if let last = conversation.messages.last, last.role == .assistant, last.content.isEmpty, last.toolCalls.isEmpty {
                conversation.messages.removeLast()
            }
        }
        finish(id, run)
        run.task?.cancel()
        let waiting = run.approval
        run.approval = nil
        waiting?.resume(returning: nil)
    }

    func respond(to approval: ToolApproval, with decision: ApprovalDecision) {
        let id = approval.conversationID
        guard pendingApprovals[id]?.id == approval.id, let run = runs[id], let waiting = run.approval else { return }
        run.approval = nil
        pendingApprovals[id] = nil
        waiting.resume(returning: decision)
    }

    func contextUsage(for id: UUID) -> ContextUsage {
        let conversation = store[id]
        var estimate = 0
        if let conversation, models.supports("tools", conversation.model), let tools = tools?.availableTools, !tools.isEmpty {
            estimate = JSONValue.array(tools.map(\.ollamaValue)).data().count / 4
        }
        return ContextUsage(used: conversation?.tokenCount ?? 0, limit: settings.contextSize, toolEstimate: estimate)
    }

    /// Summarizes a conversation and starts a new one that carries the summary.
    /// On failure the original stays as it was and `failures` says why.
    func continueInNewConversation(from id: UUID) async {
        guard runs[id] == nil, let conversation = store[id], !conversation.isEmpty else { return }
        failures[id] = nil
        failedSummaries.remove(id)
        let run = Run()
        runs[id] = run
        summarizing.insert(id)
        let task = Task { await summarize(conversation, run) }
        run.task = task
        await task.value
    }

    /// Waits for the current request, if any.
    func waitUntilIdle(_ id: UUID) async {
        while let task = runs[id]?.task { await task.value }
    }

    // MARK: - Generating

    private func generate(_ id: UUID, _ run: Run) async {
        // Stopped before it began.
        guard runs[id] === run else { return }
        guard let model = store[id]?.model else { return finish(id, run) }
        run.model = model
        models.beginRequest(model)
        do {
            let capabilities = try await models.capabilities(of: model)
            try check(id, run)
            var round = 0
            while true {
                // After the last round the model gets no tools, so it has to answer.
                let offered = capabilities.contains("tools") && round < Self.maxToolRounds ? tools?.availableTools ?? [] : []
                let calls = try await ask(id, run, model: model, offered: offered,
                                          think: capabilities.contains("thinking") ? false : nil)
                if calls.isEmpty || offered.isEmpty { break }
                round += 1
                for call in calls {
                    try await perform(call, offered: offered, in: id, run)
                }
                store.save()
            }
            store.update(id) { conversation in
                guard let index = conversation.messages.firstIndex(where: { $0.id == run.messageID }) else { return }
                conversation.messages[index].model = model
                conversation.messages[index].duration = run.elapsed
            }
        } catch {
            guard runs[id] === run else { return }
            flush(id, run)
            let failure = error as? OllamaError ?? .server(error.localizedDescription)
            if !(error is CancellationError) {
                failures[id] = failure
                models.markFailed(model, failure)
            }
            store.update(id) { conversation in
                guard let index = conversation.messages.firstIndex(where: { $0.id == run.messageID }),
                      conversation.messages[index].state == .streaming else { return }
                if conversation.messages[index].content.isEmpty {
                    conversation.messages.remove(at: index)
                } else {
                    conversation.messages[index].state = .failed
                }
            }
        }
        finish(id, run)
    }

    /// One request to the model. Returns the tools it wants to run.
    private func ask(_ id: UUID, _ run: Run, model: String, offered: [ToolDescriptor], think: Bool?) async throws -> [ToolCall] {
        try check(id, run)
        guard let conversation = store[id] else { throw CancellationError() }
        let request = OllamaChatRequest(model: model, messages: history(of: conversation, offersTools: !offered.isEmpty),
                                        tools: offered.map(\.ollamaValue), think: think, contextSize: settings.contextSize)
        let message = Message(role: .assistant, content: "", state: .streaming)
        run.messageID = message.id
        store.update(id) { $0.messages.append(message) }

        var wanted: [OllamaToolCall] = []
        var tokens = 0
        for try await chunk in client.chat(request) {
            try check(id, run)
            models.markLoaded(model)
            wanted += chunk.toolCalls
            if chunk.done { tokens = (chunk.promptTokens ?? 0) + (chunk.responseTokens ?? 0) }
            if !chunk.content.isEmpty {
                run.buffer += chunk.content
                scheduleFlush(id, run)
            }
        }
        try check(id, run)
        flush(id, run)

        // A tool request with no tools on offer is not run.
        let calls = offered.isEmpty ? [] : wanted.map { call -> ToolCall in
            let tool = offered.first { $0.exposedName == call.function.name }
            return ToolCall(name: call.function.name, toolName: tool?.toolName ?? call.function.name,
                            serverName: tool?.serverName ?? "", serverID: tool?.serverID,
                            arguments: call.function.arguments ?? [:])
        }
        store.update(id) {
            guard let index = $0.messages.firstIndex(where: { $0.id == message.id }) else { return }
            $0.messages[index].toolCalls = calls
            $0.messages[index].state = .complete
            if $0.messages[index].content.isEmpty, calls.isEmpty {
                $0.messages[index].content = String(localized: "No answer")
            }
            if tokens > 0 { $0.tokenCount = tokens }
            $0.updatedAt = Date()
        }
        store.save()
        return calls
    }

    private func perform(_ call: ToolCall, offered: [ToolDescriptor], in id: UUID, _ run: Run) async throws {
        try check(id, run)
        guard let tool = offered.first(where: { $0.exposedName == call.name }) else {
            return record(call, "Unknown tool: \(call.name)", .failed, in: id)
        }
        if ToolPolicy.needsApproval(tool, allowed: settings.allowedTools) {
            setState(.awaitingApproval, of: call.id, in: id)
            let asked = ContinuousClock.now
            let decision: ApprovalDecision? = await withCheckedContinuation { continuation in
                run.approval = continuation
                pendingApprovals[id] = ToolApproval(id: call.id, conversationID: id, serverName: tool.serverName,
                                                    toolName: tool.toolName, arguments: call.arguments)
            }
            run.paused += .now - asked
            try check(id, run)
            switch decision {
            case .allow:
                break
            case .alwaysAllow:
                settings.allowedTools.insert(AllowedTool(serverID: tool.serverID, serverName: tool.serverName, tool: tool.toolName))
            case .deny, nil:
                return record(call, "The user declined to run this tool.", .denied, in: id)
            }
        }
        setState(.running, of: call.id, in: id)
        let output: ToolOutput
        do {
            output = try await self.tools?.call(tool, arguments: call.arguments)
                ?? ToolOutput(text: "Unknown tool: \(call.name)", isError: true)
        } catch {
            try check(id, run)
            return record(call, error.localizedDescription, .failed, in: id)
        }
        try check(id, run)
        record(call, ToolResultLimit.apply(output.text), output.isError ? .failed : .done, in: id)
    }

    private func setState(_ state: ToolCallState, of callID: UUID, in id: UUID) {
        store.update(id) {
            for index in $0.messages.indices {
                if let call = $0.messages[index].toolCalls.firstIndex(where: { $0.id == callID }) {
                    $0.messages[index].toolCalls[call].state = state
                }
            }
        }
    }

    private func record(_ call: ToolCall, _ result: String, _ state: ToolCallState, in id: UUID) {
        setState(state, of: call.id, in: id)
        store.update(id) {
            for index in $0.messages.indices {
                if let position = $0.messages[index].toolCalls.firstIndex(where: { $0.id == call.id }) {
                    $0.messages[index].toolCalls[position].result = result
                }
            }
            $0.messages.append(Message(role: .tool, content: result, toolName: call.name, serverName: call.serverName))
        }
    }

    /// The system prompt and every message, as Ollama wants them.
    func history(of conversation: Conversation, offersTools: Bool = false) -> [OllamaMessage] {
        let prompt = conversation.hasOwnPrompt ? conversation.systemPrompt ?? "" : settings.systemPrompt
        var system = [prompt, Self.dateNote(for: now()), offersTools ? Self.toolNote : ""]
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        if let summary = conversation.summary {
            system += "\n\nSummary of the earlier conversation:\n" + summary
        }
        var messages = [OllamaMessage(role: "system", content: system)]
        for message in conversation.messages {
            if message.role == .assistant, message.content.isEmpty, message.toolCalls.isEmpty { continue }
            messages.append(OllamaMessage(
                role: message.role.rawValue,
                content: message.content,
                images: message.images.isEmpty ? nil : message.images.map { $0.base64EncodedString() },
                toolCalls: message.toolCalls.isEmpty ? nil : message.toolCalls.map {
                    OllamaToolCall(function: .init(name: $0.name, arguments: $0.arguments))
                },
                toolName: message.toolName))
        }
        return messages
    }

    /// Without this, a model asked for commands in code blocks may write a tool call as text and claim it is done.
    static let toolNote = """
        You have tools. When one of them can do what the user asks, call it. Never write a tool call as text or code, \
        and never say something was done unless a tool did it.
        """

    /// A model doesn't know the date, and small ones slip when counting weekdays, so the days are spelled out.
    static func dateNote(for date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .iso8601) // weeks start on Monday
        calendar.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = timeZone
        func text(_ date: Date, _ format: String) -> String {
            formatter.dateFormat = format
            return formatter.string(from: date)
        }
        let monday = calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date
        func week(_ offset: Int) -> String {
            (0..<7).compactMap { calendar.date(byAdding: .day, value: offset * 7 + $0, to: monday) }
                .map { text($0, "EEE yyyy-MM-dd") }.joined(separator: ", ")
        }
        return """
            Today is \(text(date, "EEEE, yyyy-MM-dd")).
            This week: \(week(0)).
            Next week: \(week(1)).
            Take dates for weekdays from these lists.
            """
    }

    // MARK: - Summarizing

    private func summarize(_ conversation: Conversation, _ run: Run) async {
        let id = conversation.id
        guard runs[id] === run else { return }
        run.model = conversation.model
        models.beginRequest(conversation.model)
        do {
            let capabilities = try await models.capabilities(of: conversation.model)
            var messages = history(of: conversation)
            messages.append(OllamaMessage(role: "user", content: """
                Summarize our conversation so far so that it can be continued in a new chat. Keep the goal, the facts, \
                the decisions, important code or commands, and what is still open. Write it in the user's language. \
                Reply with the summary only.
                """))
            var summary = ""
            let request = OllamaChatRequest(model: conversation.model, messages: messages,
                                            think: capabilities.contains("thinking") ? false : nil,
                                            contextSize: settings.contextSize)
            for try await chunk in client.chat(request) {
                try check(id, run)
                models.markLoaded(conversation.model)
                summary += chunk.content
            }
            try check(id, run)
            summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !summary.isEmpty else { throw OllamaError.badResponse }
            var next = Conversation(model: conversation.model)
            next.title = conversation.title
            next.summary = summary
            next.systemPrompt = store[id]?.systemPrompt
            // Only moves along when the user is still looking at the conversation.
            store.insert(next, select: store.selectedID == id)
        } catch {
            guard runs[id] === run else { return }
            if !(error is CancellationError) {
                failedSummaries.insert(id)
                failures[id] = error as? OllamaError ?? .server(error.localizedDescription)
                models.markFailed(conversation.model, error)
            }
        }
        finish(id, run)
    }

    // MARK: - Screen updates

    /// Throws once the run has been stopped, so a late reply can't write anything.
    private func check(_ id: UUID, _ run: Run) throws {
        if runs[id] !== run || Task.isCancelled { throw CancellationError() }
    }

    private func scheduleFlush(_ id: UUID, _ run: Run) {
        guard run.flushTask == nil else { return }
        let due = run.lastFlush + flushInterval
        if due <= .now { return flush(id, run) }
        run.flushTask = Task { [weak self] in
            try? await Task.sleep(until: due, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.flush(id, run)
        }
    }

    private func flush(_ id: UUID, _ run: Run) {
        run.flushTask?.cancel()
        run.flushTask = nil
        guard runs[id] === run, !run.buffer.isEmpty else { return }
        let text = run.buffer
        run.buffer = ""
        run.lastFlush = .now
        store.update(id) {
            guard let index = $0.messages.lastIndex(where: { $0.id == run.messageID }) else { return }
            $0.messages[index].content += text
        }
    }

    private func finish(_ id: UUID, _ run: Run) {
        guard runs[id] === run else { return }
        run.flushTask?.cancel()
        if let model = run.model { models.endRequest(model) }
        run.model = nil
        runs[id] = nil
        pendingApprovals[id] = nil
        summarizing.remove(id)
        store.save()
    }
}
