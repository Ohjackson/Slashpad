import Carbon.HIToolbox
import SwiftUI

struct SettingsView: View {
    @Bindable var model: AppModel

    var body: some View {
        TabView(selection: $model.settingsTab) {
            GeneralSettings(model: model, settings: model.settings)
                .tabItem { Text(String(localized: "General")) }
                .tag(SettingsTab.general)
            ModelSettings(model: model, settings: model.settings)
                .tabItem { Text(String(localized: "Model")) }
                .tag(SettingsTab.model)
            MCPSettings(model: model, settings: model.settings)
                .tabItem { Text(verbatim: "MCP") }
                .tag(SettingsTab.mcp)
        }
        .padding(14)
        .frame(width: 560, height: 500)
    }
}

private struct GeneralSettings: View {
    let model: AppModel
    @Bindable var settings: Settings
    @State private var launchAtLogin = LoginItem.isAvailable && LoginItem.isEnabled
    @State private var loginError: String?

    var body: some View {
        Form {
            LabeledContent(String(localized: "Shortcut")) { HotKeyRecorder(model: model) }
            if let error = settings.hotKeyError {
                Text(error).foregroundStyle(.red).font(.system(size: 11))
            }
            Picker(String(localized: "Appearance"), selection: $settings.theme) {
                ForEach(ThemeMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Toggle(String(localized: "Close the quick panel when clicking outside"), isOn: $settings.closeOnOutsideClick)
            Toggle(String(localized: "Launch at login"), isOn: Binding(get: { launchAtLogin }, set: { enabled in
                loginError = LoginItem.setEnabled(enabled)
                launchAtLogin = LoginItem.isEnabled
            }))
            .disabled(!LoginItem.isAvailable)
            if let loginError { Text(loginError).foregroundStyle(.red).font(.system(size: 11)) }
        }
        .formStyle(.grouped)
    }
}

private struct HotKeyRecorder: View {
    let model: AppModel
    @State private var monitor: Any?

    var body: some View {
        Button(monitor == nil ? model.settings.hotKey.displayName : String(localized: "Type a shortcut… (Esc cancels)")) {
            monitor == nil ? start() : stop()
        }
        .accessibilityLabel(String(localized: "Shortcut"))
        .onDisappear { stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
    }

    private func start() {
        model.suspendHotKey(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if Int(event.keyCode) == kVK_Escape, Keys.flags(event).isEmpty {
                stop()
            } else if let hotKey = HotKey(event: event) {
                stop()
                model.setHotKey(hotKey)
            }
            return nil
        }
    }

    private func stop() {
        guard let current = monitor else { return }
        NSEvent.removeMonitor(current)
        monitor = nil
        model.suspendHotKey(false)
    }
}

private struct ModelSettings: View {
    let model: AppModel
    @Bindable var settings: Settings

    var body: some View {
        var names = model.models.installed.map(\.name)
        if !names.contains(settings.preferredModel) { names.insert(settings.preferredModel, at: 0) }
        return Form {
            Picker(String(localized: "Default model"), selection: $settings.preferredModel) {
                ForEach(names, id: \.self) { Text(verbatim: $0).tag($0) }
            }
            Picker(String(localized: "Context size"), selection: $settings.contextSize) {
                ForEach(Settings.contextSizes, id: \.self) { Text(verbatim: "\($0 / 1024)K").tag($0) }
            }
            Section(String(localized: "System prompt")) {
                TextEditor(text: $settings.systemPrompt)
                    .font(.system(size: 12))
                    .frame(height: 150)
                    .accessibilityLabel(String(localized: "System prompt"))
                Button(String(localized: "Restore default")) { settings.systemPrompt = Settings.defaultSystemPrompt }
                    .disabled(settings.systemPrompt == Settings.defaultSystemPrompt)
            }
        }
        .formStyle(.grouped)
        .onChange(of: settings.preferredModel) { _, _ in model.adoptPreferredModel() }
        .onAppear { model.refreshModels() }
    }
}

private struct MCPSettings: View {
    let model: AppModel
    @Bindable var settings: Settings
    @State private var name = ""
    @State private var kind = MCPServerConfig.Kind.remote
    @State private var address = ""
    @State private var error: String?
    @State private var removing: UUID?

    var body: some View {
        Form {
            Section(String(localized: "Servers")) {
                if model.mcp.servers.isEmpty {
                    Text(String(localized: "No MCP servers yet")).foregroundStyle(.secondary)
                }
                ForEach(model.mcp.servers) { row($0) }
            }
            Section(String(localized: "Add a server")) {
                TextField(String(localized: "Name"), text: $name)
                Picker(String(localized: "Type"), selection: $kind) {
                    Text(String(localized: "URL")).tag(MCPServerConfig.Kind.remote)
                    Text(String(localized: "Local command")).tag(MCPServerConfig.Kind.local)
                }
                TextField(kind == .remote ? String(localized: "Server URL") : String(localized: "Command"), text: $address,
                          prompt: Text(verbatim: kind == .remote ? "https://example.com/mcp" : "npx -y some-mcp-server"))
                if kind == .local {
                    Text(String(localized: "The command runs on this Mac with your permissions. Only add commands you trust."))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if let error { Text(error).font(.system(size: 11)).foregroundStyle(.red) }
                Button(String(localized: "Add")) { add() }
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if !settings.allowedTools.isEmpty {
                Section(String(localized: "Always allowed tools")) {
                    ForEach(settings.allowedTools.sorted { ($0.serverName, $0.tool) < ($1.serverName, $1.tool) }, id: \.self) { allowed in
                        LabeledContent {
                            Button(String(localized: "Revoke")) { settings.allowedTools.remove(allowed) }
                        } label: {
                            Text(verbatim: "\(allowed.serverName) · \(allowed.tool)")
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .alert(String(localized: "Delete this server?"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button(String(localized: "Delete"), role: .destructive) { if let removing { model.mcp.remove(removing) } }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text(String(localized: "Its sign-in and always-allowed tools are removed too."))
        }
    }

    private func row(_ server: MCPServerState) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                StatusDot(color: server.status.color)
                Text(verbatim: server.config.name).fontWeight(.medium).lineLimit(1)
                Text(server.status.title).foregroundStyle(.secondary)
                if server.status == .connected {
                    Text(String(localized: "Tools: \(server.toolCount)")).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle(String(localized: "Use in chat"), isOn: Binding(get: { server.config.isEnabled },
                                                                       set: { model.mcp.setEnabled($0, for: server.id) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                if server.status == .connected || server.status == .connecting {
                    Button(String(localized: "Disconnect")) { model.mcp.disconnect(server.id) }
                } else {
                    Button(String(localized: "Reconnect")) { Task { await model.mcp.connect(server.id, interactive: true) } }
                }
                IconButton(symbol: "trash", label: String(localized: "Delete server")) { removing = server.id }
            }
            Text(verbatim: server.config.address)
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
            if case .failed(let message) = server.status {
                Text(verbatim: message).font(.system(size: 11)).foregroundStyle(.red)
            }
        }
    }

    private func add() {
        error = nil
        let (name, kind, address) = (name, kind, address)
        // The row shows the progress; only a refused address is reported here.
        Task {
            do {
                try await model.mcp.add(name: name, kind: kind, address: address)
            } catch {
                self.error = error.localizedDescription
                return
            }
        }
        if kind == .local || URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)).map(OAuth.isSecureWebURL) == true {
            self.name = ""
            self.address = ""
        }
    }
}
