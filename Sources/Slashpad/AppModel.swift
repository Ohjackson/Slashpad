import AppKit
import Observation

enum QuickPopover {
    case conversations, prompt, context
}

enum SettingsTab: Hashable {
    case general, model, mcp
}

/// What both windows and the menu bar share, and the actions they offer.
@MainActor
@Observable
final class AppModel {
    let settings: Settings
    let store: ChatStore
    let models: ModelCenter
    let engine: ChatEngine
    let mcp: MCPManager

    // Each window keeps its own unsent input.
    var quickDraft = ""
    var desktopDraft = ""
    var desktopImages: [Data] = []
    var quickPopover: QuickPopover?
    var settingsTab = SettingsTab.general

    /// Set by the app delegate.
    @ObservationIgnored var openDesktop: () -> Void = {}
    @ObservationIgnored var openSettings: (SettingsTab) -> Void = { _ in }
    @ObservationIgnored var setHotKey: (HotKey) -> Void = { _ in }
    /// Releases the shortcut while a new one is being typed.
    @ObservationIgnored var suspendHotKey: (Bool) -> Void = { _ in }

    init(paths: AppPaths = .current) {
        settings = Settings(defaults: paths.defaults)
        store = ChatStore(url: paths.conversationsURL, settings: settings)
        models = ModelCenter()
        mcp = MCPManager(settings: settings, credentials: KeychainCredentialStore(service: paths.keychainService))
        engine = ChatEngine(store: store, models: models, settings: settings, tools: mcp)
    }

    func refreshModels() {
        Task {
            await models.refresh()
            adoptPreferredModel()
        }
    }

    /// An untouched conversation follows the model picked in Settings, or the first installed one.
    func adoptPreferredModel() {
        let selected = store.selected
        guard selected.isEmpty else { return }
        let model = models.resolve(settings.preferredModel)
        if selected.model != model { store.update(selected.id) { $0.model = model } }
    }

    func newConversation() {
        store.newConversation()
        adoptPreferredModel()
        quickPopover = nil
    }

    func select(_ id: UUID) {
        store.select(id)
        quickPopover = nil
    }

    func setModel(_ model: String) {
        store.setModel(model, for: store.selectedID)
    }

    func sendQuick() -> Bool {
        engine.send(quickDraft, in: store.selectedID)
    }

    func sendDesktop() -> Bool {
        let model = store.selected.model
        if !desktopImages.isEmpty, !models.supports("vision", model) { return false }
        guard engine.send(desktopDraft, images: desktopImages, in: store.selectedID) else { return false }
        desktopImages = []
        return true
    }

    func attach(_ images: [Data]) {
        guard models.supports("vision", store.selected.model) else { return }
        desktopImages += images.compactMap(ImageScaling.prepare)
    }

    func continueConversation() {
        quickPopover = nil
        let id = store.selectedID
        Task { await engine.continueInNewConversation(from: id) }
    }

    var lastAnswer: String? {
        store.selected.messages.last { $0.role == .assistant && !$0.content.isEmpty }?.content
    }

    func copyLastAnswer() {
        if let lastAnswer { Self.copy(lastAnswer) }
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func startOllama() {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.electron.ollama")
            ?? URL(fileURLWithPath: "/Applications/Ollama.app")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        Task {
            // It takes a few seconds to start listening.
            for _ in 0..<15 {
                try? await Task.sleep(for: .seconds(1))
                await models.refresh()
                if models.isReachable { break }
            }
        }
    }
}
