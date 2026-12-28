import Cocoa

/// The menu bar item: a slash in a rounded square, and the app's menu.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let model: AppModel
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()

    var onToggle: () -> Void = {}
    var onNewConversation: () -> Void = {}

    init(model: AppModel) {
        self.model = model
        super.init()
        item.button?.image = Self.icon()
        item.button?.setAccessibilityLabel("Slashpad")
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        rebuild()
    }

    private static func icon() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setStroke()
            let box = NSBezierPath(roundedRect: NSRect(x: 2, y: 2, width: 14, height: 14), xRadius: 4, yRadius: 4)
            box.lineWidth = 1.5
            box.stroke()
            let slash = NSBezierPath()
            slash.move(to: NSPoint(x: 7, y: 5.5))
            slash.line(to: NSPoint(x: 11, y: 12.5))
            slash.lineWidth = 1.6
            slash.lineCapStyle = .round
            slash.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild()
        Task {
            await model.models.refresh()
            rebuild()
        }
    }

    private func rebuild() {
        menu.removeAllItems()
        let current = model.store.selected.model
        let status = add("\(model.models.shortName(of: current)) · \(model.models.status(of: current).title)", nil)
        status.isEnabled = false
        menu.addItem(.separator())
        let toggle = add(String(localized: "Open/Close"), #selector(toggle))
        let hotKey = model.settings.hotKey
        let key = HotKey.keyName(hotKey.keyCode)
        if key.count == 1 {
            toggle.keyEquivalent = key.lowercased()
            toggle.keyEquivalentModifierMask = hotKey.cocoaModifiers
        }
        add(String(localized: "New conversation"), #selector(newConversation))
        add(String(localized: "Open desktop window"), #selector(openDesktop))
        menu.addItem(.separator())

        let models = add(String(localized: "Model"), nil)
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for installed in model.models.installed {
            let entry = NSMenuItem(title: installed.name, action: #selector(pickModel(_:)), keyEquivalent: "")
            entry.target = self
            entry.state = installed.name == current ? .on : .off
            submenu.addItem(entry)
        }
        models.submenu = submenu
        models.isEnabled = !model.models.installed.isEmpty
        add(String(localized: "Unload the model from memory"), #selector(unload)).isEnabled = model.models.loaded.contains(current)
        menu.addItem(.separator())

        add(String(localized: "Settings…"), #selector(openSettings))
        let login = add(String(localized: "Launch at login"), #selector(toggleLogin))
        login.state = LoginItem.isAvailable && LoginItem.isEnabled ? .on : .off
        login.isEnabled = LoginItem.isAvailable
        menu.addItem(.separator())
        add(String(localized: "Quit"), #selector(quit))
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector?) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
        entry.target = self
        menu.addItem(entry)
        return entry
    }

    @objc private func toggle() { onToggle() }
    @objc private func newConversation() { onNewConversation() }
    @objc private func openDesktop() { model.openDesktop() }
    @objc private func openSettings() { model.openSettings(.general) }
    @objc private func pickModel(_ sender: NSMenuItem) { model.setModel(sender.title) }
    @objc private func unload() {
        let current = model.store.selected.model
        Task { await model.models.unload(current) }
    }
    @objc private func toggleLogin() {
        if let message = LoginItem.setEnabled(!LoginItem.isEnabled) {
            let alert = NSAlert()
            alert.messageText = String(localized: "Couldn't change the login item")
            alert.informativeText = message
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }
    @objc private func quit() { NSApp.terminate(nil) }
}
