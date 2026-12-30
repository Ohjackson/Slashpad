import Foundation

enum ToolCallState: String, Codable, Sendable {
    case pending, awaitingApproval, running, done, failed, denied
}

/// One tool the model asked for, with what happened to it.
struct ToolCall: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    /// The name the model used, which may carry a server prefix.
    var name: String
    var toolName: String
    var serverName: String
    var serverID: UUID?
    var arguments: JSONValue
    var result: String?
    var state: ToolCallState = .pending
}

struct Message: Codable, Equatable, Identifiable, Sendable {
    enum Role: String, Codable, Sendable {
        case user, assistant, tool
    }

    enum State: String, Codable, Sendable {
        case streaming, complete, stopped, failed
    }

    var id = UUID()
    var role: Role
    var content: String
    var images: [Data] = []
    var toolCalls: [ToolCall] = []
    /// For a tool result: the name the model used, and the server it came from.
    var toolName: String?
    var serverName: String?
    var state: State = .complete
    var createdAt = Date()
    /// On the last message of an answer: the model that wrote it, and the seconds from the question to
    /// its end, without the time spent waiting for the user to approve a tool.
    var model: String?
    var duration: TimeInterval?
}

struct Conversation: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var title = ""
    var model: String
    var createdAt = Date()
    var updatedAt = Date()
    /// Carried over from an earlier conversation, and sent with the system prompt.
    var summary: String?
    /// Used in place of the prompt from Settings. Nil while the conversation follows Settings.
    var systemPrompt: String?
    var messages: [Message] = []
    /// Tokens of the last request and its answer, as Ollama counted them.
    var tokenCount = 0

    /// Empty conversations are neither saved nor listed.
    var isEmpty: Bool { messages.isEmpty && summary == nil }

    var hasOwnPrompt: Bool { !(systemPrompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var displayTitle: String { title.isEmpty ? String(localized: "New conversation") : title }

    /// The first line of the first question, about thirty characters long.
    static func title(from question: String) -> String {
        let line = question.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        return line.count > 30 ? line.prefix(30).trimmingCharacters(in: .whitespaces) + "…" : line
    }
}
