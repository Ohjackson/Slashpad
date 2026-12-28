import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel()
    private let hotKeys = HotKeyCenter()
    private var quick: QuickPanelController!
    private var desktop: DesktopWindowController!
    private var menuBar: MenuBarController!
    private lazy var settingsWindow: NSWindow = {
        let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
        window.styleMask = [.titled, .closable]
        window.title = String(localized: "Settings")
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }()
    private var refreshTimer: Timer?
    private var signalSources: [DispatchSourceSignal] = []
    private var isShutDown = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        quick = QuickPanelController(model: model)
        desktop = DesktopWindowController(model: model)
        menuBar = MenuBarController(model: model)
        menuBar.onToggle = { [weak self] in self?.quick.toggle() }
        menuBar.onNewConversation = { [weak self] in self?.newConversation() }

        model.openDesktop = { [weak self] in
            self?.quick.hide()
            self?.desktop.show()
        }
        model.openSettings = { [weak self] in
            self?.quick.hide() // it floats, so it would cover the settings
            self?.showSettings($0)
        }
        model.setHotKey = { [weak self] in
            self?.model.settings.hotKey = $0
            self?.registerHotKey()
        }
        model.suspendHotKey = { [weak self] suspended in
            if suspended {
                self?.hotKeys.unregister()
            } else {
                self?.registerHotKey()
            }
        }
        hotKeys.onPress = { [weak self] in self?.quick.toggle() }
        registerHotKey()
        setupMainMenu()
        applyTheme()
        installTerminationHooks()

        // Models in memory come and go; keep an eye on them while a window shows.
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.quick.isVisible || self.desktop.isVisible else { return }
                self.model.refreshModels()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer

        model.refreshModels()
        Task { await model.mcp.connectAll() }
    }

    /// Opening the app again (Finder, Spotlight) shows it.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        desktop.isVisible ? desktop.show() : quick.show()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        shutDown()
    }

    private func shutDown() {
        guard !isShutDown else { return }
        isShutDown = true
        model.engine.stopAll()
        model.mcp.shutdown()
        model.store.save()
        model.store.flush()
    }

    private func installTerminationHooks() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willPowerOffNotification, NSWorkspace.willSleepNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.model.store.save()
                    self?.model.store.flush()
                }
            }
        }
        // kill / Ctrl-C
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.shutDown() }
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    private func registerHotKey() {
        let hotKey = model.settings.hotKey
        model.settings.hotKeyError = hotKeys.register(hotKey) ? nil
            : String(localized: "Couldn't register \(hotKey.displayName). Choose another shortcut.")
    }

    private func applyTheme() {
        withObservationTracking {
            NSApp.appearance = model.settings.theme.appearance
        } onChange: { [weak self] in
            let delegate = self
            DispatchQueue.main.async { delegate?.applyTheme() }
        }
    }

    private func showSettings(_ tab: SettingsTab) {
        model.settingsTab = tab
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow.makeKeyAndOrderFront(nil)
    }

    private func newConversation() {
        if desktop.isVisible {
            desktop.newConversation()
        } else {
            model.newConversation()
            quick.show()
        }
    }

    // MARK: - Main menu

    /// Seen while the desktop window is open; its Edit items also serve the settings window.
    private func setupMainMenu() {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) {
            let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            entry.submenu = menu
            main.addItem(entry)
        }
        func item(_ title: String, _ action: Selector, _ key: String, _ flags: NSEvent.ModifierFlags = .command,
                  target: AnyObject? = nil) -> NSMenuItem {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
            entry.keyEquivalentModifierMask = flags
            entry.target = target
            return entry
        }
        submenu("Slashpad", [
            item(String(localized: "About Slashpad"), #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
            .separator(),
            item(String(localized: "Settings…"), #selector(menuSettings), ",", target: self),
            .separator(),
            item(String(localized: "Hide Slashpad"), #selector(NSApplication.hide(_:)), "h"),
            item(String(localized: "Quit"), #selector(NSApplication.terminate(_:)), "q"),
        ])
        submenu(String(localized: "File"), [
            item(String(localized: "New conversation"), #selector(menuNewConversation), "n", target: self),
            item(String(localized: "Copy last answer"), #selector(menuCopyAnswer), "c", [.command, .shift], target: self),
            item(String(localized: "Close"), #selector(NSWindow.performClose(_:)), "w"),
        ])
        submenu(String(localized: "Edit"), [
            item(String(localized: "Undo"), Selector(("undo:")), "z"),
            item(String(localized: "Redo"), Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item(String(localized: "Cut"), #selector(NSText.cut(_:)), "x"),
            item(String(localized: "Copy"), #selector(NSText.copy(_:)), "c"),
            item(String(localized: "Paste"), #selector(NSText.paste(_:)), "v"),
            item(String(localized: "Select All"), #selector(NSText.selectAll(_:)), "a"),
        ])
        submenu(String(localized: "Window"), [
            item(String(localized: "Minimize"), #selector(NSWindow.performMiniaturize(_:)), "m"),
            item(String(localized: "Zoom"), #selector(NSWindow.performZoom(_:)), ""),
        ])
        NSApp.mainMenu = main
        NSApp.windowsMenu = main.items.last?.submenu
    }

    @objc private func menuSettings() { showSettings(.general) }
    @objc private func menuNewConversation() { desktop.newConversation() }
    @objc private func menuCopyAnswer() { model.copyLastAnswer() }
}
