import Cocoa
import Observation
import ServiceManagement

enum ThemeMode: Int, CaseIterable {
    case system, light, dark

    var title: String {
        switch self {
        case .system: return String(localized: "System")
        case .light: return String(localized: "Light")
        case .dark: return String(localized: "Dark")
        }
    }

    var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

/// A global shortcut as a hardware key code and Carbon modifier flags, so it works in any input language.
struct HotKey: Equatable, Sendable {
    var keyCode: Int
    var modifiers: Int

    /// ⌘/ (kVK_ANSI_Slash, cmdKey).
    static let standard = HotKey(keyCode: 44, modifiers: 256)
}

/// A tool the user chose to run without being asked again.
struct AllowedTool: Codable, Hashable, Sendable {
    var serverID: UUID
    var serverName: String
    var tool: String
}

/// User preferences in UserDefaults. Views observe the properties directly.
@MainActor
@Observable
final class Settings {
    static let defaultModelName = "gemma4:26b-a4b-it-qat"
    static let contextSizes = [8192, 16384, 32768, 65536]
    static let defaultContextSize = 32768
    static var defaultSystemPrompt: String {
        String(localized: "Answer briefly in the user's language. The user is on a Mac: when asked for a terminal command, give one that works on macOS, in a code block.")
    }

    @ObservationIgnored private let defaults: UserDefaults

    var hotKey: HotKey {
        didSet {
            defaults.set(hotKey.keyCode, forKey: Key.hotKeyCode)
            defaults.set(hotKey.modifiers, forKey: Key.hotKeyModifiers)
        }
    }
    /// Why the shortcut couldn't be registered. Not stored.
    var hotKeyError: String?

    var theme: ThemeMode {
        didSet { defaults.set(theme.rawValue, forKey: Key.theme) }
    }

    var closeOnOutsideClick: Bool {
        didSet { defaults.set(closeOnOutsideClick, forKey: Key.closeOnOutsideClick) }
    }

    /// The model new conversations start with: the last one picked.
    var preferredModel: String {
        didSet { defaults.set(preferredModel, forKey: Key.preferredModel) }
    }

    var contextSize: Int {
        didSet {
            if !Self.contextSizes.contains(contextSize) { contextSize = Self.defaultContextSize }
            defaults.set(contextSize, forKey: Key.contextSize)
        }
    }

    /// Stored only once edited, so the built-in text follows the app's language.
    var systemPrompt: String {
        didSet {
            if systemPrompt == Self.defaultSystemPrompt {
                defaults.removeObject(forKey: Key.systemPrompt)
            } else {
                defaults.set(systemPrompt, forKey: Key.systemPrompt)
            }
        }
    }

    var mcpServers: [MCPServerConfig] {
        didSet { store(mcpServers, forKey: Key.mcpServers) }
    }

    var allowedTools: Set<AllowedTool> {
        didSet { store(Array(allowedTools), forKey: Key.allowedTools) }
    }

    /// The quick panel's top-left corner after the user dragged it.
    var quickPanelTopLeft: NSPoint? {
        didSet { defaults.set(quickPanelTopLeft.map(NSStringFromPoint), forKey: Key.quickPanelTopLeft) }
    }

    private enum Key {
        static let hotKeyCode = "hotKeyCode"
        static let hotKeyModifiers = "hotKeyModifiers"
        static let theme = "theme"
        static let closeOnOutsideClick = "closeOnOutsideClick"
        static let preferredModel = "preferredModel"
        static let contextSize = "contextSize"
        static let systemPrompt = "systemPrompt"
        static let mcpServers = "mcpServers"
        static let allowedTools = "allowedTools"
        static let quickPanelTopLeft = "quickPanelTopLeft"
    }

    init(defaults: UserDefaults = AppPaths.current.defaults) {
        self.defaults = defaults
        func value<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
        }
        hotKey = HotKey(keyCode: defaults.object(forKey: Key.hotKeyCode) as? Int ?? HotKey.standard.keyCode,
                        modifiers: defaults.object(forKey: Key.hotKeyModifiers) as? Int ?? HotKey.standard.modifiers)
        theme = ThemeMode(rawValue: defaults.integer(forKey: Key.theme)) ?? .system
        closeOnOutsideClick = defaults.object(forKey: Key.closeOnOutsideClick) as? Bool ?? true
        preferredModel = defaults.string(forKey: Key.preferredModel) ?? Self.defaultModelName
        let size = defaults.integer(forKey: Key.contextSize)
        contextSize = Self.contextSizes.contains(size) ? size : Self.defaultContextSize
        systemPrompt = defaults.string(forKey: Key.systemPrompt) ?? Self.defaultSystemPrompt
        mcpServers = value([MCPServerConfig].self, Key.mcpServers) ?? []
        allowedTools = Set(value([AllowedTool].self, Key.allowedTools) ?? [])
        quickPanelTopLeft = defaults.string(forKey: Key.quickPanelTopLeft).map(NSPointFromString)
    }

    private func store<T: Encodable>(_ value: T, forKey key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }
}

enum LoginItem {
    /// Login items need a real .app bundle; a bare `swift build` binary has no bundle id.
    static var isAvailable: Bool { Bundle.main.bundleIdentifier != nil }
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    /// Returns an error message to show the user, or nil on success.
    @discardableResult
    static func setEnabled(_ enabled: Bool) -> String? {
        let service = SMAppService.mainApp
        do {
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
        } catch {
            if service.status != .requiresApproval { return error.localizedDescription }
        }
        if service.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        }
        return nil
    }
}
