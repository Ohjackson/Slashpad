import Foundation
import Observation

enum ModelStatus: Sendable {
    /// In memory (green), at rest (outline), being loaded (orange), Ollama off (red).
    case loaded, idle, loading, offline
}

/// What Ollama has installed and in memory.
@MainActor
@Observable
final class ModelCenter {
    static let warmUpInterval: TimeInterval = 10 * 60

    let client: OllamaClient
    private(set) var installed: [OllamaModel] = []
    private(set) var loaded: Set<String> = []
    /// Models being warmed up, and how many requests are waiting for each.
    private var warming: Set<String> = []
    private var waiting: [String: Int] = [:]
    private(set) var isReachable = true
    private var capabilityCache: [String: Set<String>] = [:]
    @ObservationIgnored private var warmedUp: [String: Date] = [:]

    init(client: OllamaClient = OllamaClient()) {
        self.client = client
    }

    func refresh() async {
        do {
            installed = try await client.models()
            for model in installed {
                if let capabilities = model.capabilities { capabilityCache[model.name] = capabilities }
            }
            loaded = try await client.loadedModels()
            isReachable = true
        } catch {
            isReachable = false
            loaded = []
        }
    }

    func status(of model: String) -> ModelStatus {
        if !isReachable { return .offline }
        if loaded.contains(model) { return .loaded }
        return warming.contains(model) || waiting[model] != nil ? .loading : .idle
    }

    /// The model to use when `preferred` isn't installed: the first one that is.
    func resolve(_ preferred: String) -> String {
        if installed.isEmpty || installed.contains(where: { $0.name == preferred }) { return preferred }
        return installed[0].name
    }

    /// "gemma4:26b-a4b-it-qat" as "gemma4 26b"; the full name when that would fit two installed models.
    func shortName(of model: String) -> String {
        let short = Self.shorten(model)
        return installed.filter { Self.shorten($0.name) == short }.count > 1 ? model : short
    }

    private static func shorten(_ model: String) -> String {
        let parts = model.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, let size = parts[1].split(separator: "-").first else { return model }
        return size == "latest" ? String(parts[0]) : "\(parts[0]) \(size)"
    }

    /// The capabilities seen so far; empty until they have been asked for.
    func knownCapabilities(of model: String) -> Set<String> {
        capabilityCache[model] ?? []
    }

    func capabilities(of model: String) async throws -> Set<String> {
        if let known = capabilityCache[model] { return known }
        let capabilities = try await client.capabilities(of: model)
        capabilityCache[model] = capabilities
        return capabilities
    }

    func supports(_ capability: String, _ model: String) -> Bool {
        knownCapabilities(of: model).contains(capability)
    }

    /// Called when the quick panel opens; at most once every ten minutes for the same model and size.
    func warmUp(_ model: String, contextSize: Int) async {
        let key = "\(model) \(contextSize)"
        if let last = warmedUp[key], Date().timeIntervalSince(last) < Self.warmUpInterval { return }
        warmedUp[key] = Date()
        warming.insert(model)
        defer { warming.remove(model) }
        do {
            try await client.warmUp(model: model, contextSize: contextSize)
            markLoaded(model)
        } catch {
            warmedUp[key] = nil
            if error as? OllamaError == .notRunning { isReachable = false }
        }
    }

    func unload(_ model: String) async {
        do {
            try await client.unload(model: model)
            loaded.remove(model)
            warmedUp = warmedUp.filter { !$0.key.hasPrefix(model + " ") }
        } catch {
            if error as? OllamaError == .notRunning { isReachable = false }
        }
    }

    /// A request is on its way; every call needs a matching `endRequest`.
    func beginRequest(_ model: String) {
        waiting[model, default: 0] += 1
    }

    func endRequest(_ model: String) {
        if let count = waiting[model] { waiting[model] = count > 1 ? count - 1 : nil }
    }

    func markLoaded(_ model: String) {
        loaded.insert(model)
        isReachable = true
    }

    func markFailed(_ model: String, _ error: Error) {
        if error as? OllamaError == .notRunning { isReachable = false }
    }
}
