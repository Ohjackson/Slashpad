import Carbon.HIToolbox
import SwiftUI

/// The app has a Dock icon and a menu bar only while this window is open.
@MainActor
final class DesktopWindowController: NSObject, NSWindowDelegate {
    static let identifier = NSUserInterfaceItemIdentifier("desktop")

    private let model: AppModel
    private let focus = DesktopFocus()
    let window: NSWindow
    private var monitor: Any?

    var isVisible: Bool { window.isVisible }

    init(model: AppModel) {
        self.model = model
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 680),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "Slashpad"
        window.identifier = Self.identifier
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        let host = NSHostingView(rootView: DesktopView(model: model, focus: focus))
        host.sizingOptions = []
        window.contentView = host
        window.contentMinSize = NSSize(width: 720, height: 480)
        window.setContentSize(NSSize(width: 980, height: 680))
        window.center()
        // A development copy leaves the real preferences alone.
        if AppPaths.current.defaultsSuiteName == nil { window.setFrameAutosaveName("desktop") }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window, self.window.attachedSheet == nil else { return event }
            return self.handle(event) ? nil : event
        }
    }

    func show() {
        NSApp.setActivationPolicy(.regular)
        model.adoptPreferredModel()
        model.refreshModels()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        focus.key = UUID()
    }

    func newConversation() {
        model.newConversation()
        show()
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    private func handle(_ event: NSEvent) -> Bool {
        let key = Int(event.keyCode)
        let flags = Keys.flags(event)
        if key == kVK_Escape, flags.isEmpty, model.engine.isGenerating(model.store.selectedID),
           (window.firstResponder as? NSTextView)?.hasMarkedText() != true {
            model.engine.stop(model.store.selectedID)
            return true
        }
        if flags == .command {
            if key == kVK_ANSI_T || key == kVK_ANSI_N { newConversation(); return true }
            if key == kVK_ANSI_Comma { model.openSettings(.general); return true }
            if key == kVK_ANSI_W { window.performClose(nil); return true }
        }
        if flags == [.command, .shift], key == kVK_ANSI_C { model.copyLastAnswer(); return true }
        return Keys.edit(event, in: window)
    }
}
