import Foundation

/// A tool the model may call, under the name it is told.
struct ToolDescriptor: Equatable, Sendable {
    var exposedName: String
    var serverID: UUID
    var serverName: String
    var toolName: String
    var description: String
    var inputSchema: JSONValue
    var isReadOnly: Bool

    /// The entry in `/api/chat`'s `tools`.
    var ollamaValue: JSONValue {
        ["type": "function", "function": [
            "name": .string(exposedName),
            "description": .string(description),
            "parameters": inputSchema.objectValue == nil ? ["type": "object", "properties": [:]] : inputSchema,
        ]]
    }
}

struct ToolOutput: Equatable, Sendable {
    var text: String
    var isError = false
}

/// Where the chat engine gets its tools.
@MainActor
protocol ToolProviding: AnyObject {
    var availableTools: [ToolDescriptor] { get }
    func call(_ tool: ToolDescriptor, arguments: JSONValue) async throws -> ToolOutput
}

enum ToolPolicy {
    /// Only a tool its server marks read-only runs unasked; an unmarked one counts as changing things.
    static func needsApproval(_ tool: ToolDescriptor, allowed: Set<AllowedTool>) -> Bool {
        !tool.isReadOnly && !allowed.contains { $0.serverID == tool.serverID && $0.tool == tool.toolName }
    }
}

enum ToolResultLimit {
    static let characters = 12_000

    static func apply(_ text: String) -> String {
        guard text.count > characters else { return text }
        return String(text.prefix(characters)) + "\n\n" + String(localized: "[Result truncated]")
    }
}

/// Gives every tool a name the model can tell apart, and remembers which server it stands for.
enum ToolNames {
    static let maxLength = 64

    static func assign(_ tools: [ToolDescriptor]) -> [ToolDescriptor] {
        let counts = Dictionary(tools.map { (clean($0.toolName), 1) }, uniquingKeysWith: +)
        var servers: [UUID] = []
        var used: Set<String> = []
        return tools.map { tool in
            if !servers.contains(tool.serverID) { servers.append(tool.serverID) }
            var name = clean(tool.toolName)
            if counts[name, default: 0] > 1 {
                let prefix = clean(tool.serverName).trimmingCharacters(in: CharacterSet(charactersIn: "_-"))
                let fallback = "s\(servers.firstIndex(of: tool.serverID)! + 1)"
                name = "\(prefix.isEmpty ? fallback : String(prefix.prefix(24)))__\(name)"
            }
            name = String(name.prefix(maxLength))
            var candidate = name.isEmpty ? "tool" : name
            var number = 2
            while used.contains(candidate) {
                let suffix = "_\(number)"
                candidate = String(name.prefix(maxLength - suffix.count)) + suffix
                number += 1
            }
            used.insert(candidate)
            var result = tool
            result.exposedName = candidate
            return result
        }
    }

    private static func clean(_ name: String) -> String {
        String(name.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") ? $0 : "_" })
    }
}
