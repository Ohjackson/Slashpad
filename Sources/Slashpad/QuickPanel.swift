import Carbon.HIToolbox
import SwiftUI

final class QuickPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var onDrag: (() -> Void)?
    func userDragged() { onDrag?() }
}

/// The floating panel behind the shortcut. It takes the keyboard without activating the app.
@MainActor
final class QuickPanelController: NSObject, NSWindowDelegate {
    private let model: AppModel
    private let focus = QuickFocus()
    let panel: QuickPanel
    private var monitor: Any?
    private var height: CGFloat = 103
    /// The point the panel hangs from: it grows downwards.
    private var topLeft = NSPoint.zero

    var isVisible: Bool { panel.isVisible }

    init(model: AppModel) {
        self.model = model
        panel = QuickPanel(contentRect: NSRect(x: 0, y: 0, width: QuickView.width, height: 103),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.delegate = self
        panel.title = "Slashpad"
        let host = NSHostingView(rootView: QuickView(model: model, focus: focus) { [weak self] height in
            DispatchQueue.main.async { self?.resize(to: height) }
        })
        host.sizingOptions = []
        panel.contentView = host
        panel.onDrag = { [weak self] in
            guard let self else { return }
            self.topLeft = NSPoint(x: self.panel.frame.minX, y: self.panel.frame.maxY)
            model.settings.quickPanelTopLeft = self.topLeft
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isVisible,
                  event.window === self.panel || (self.model.quickPopover != nil && event.window?.parent === self.panel) else { return event }
            return self.handle(event) ? nil : event
        }
    }

    func toggle() {
        panel.isVisible ? hide() : show()
    }

    func show() {
        if !panel.isVisible {
            position()
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            panel.animationBehavior = reduceMotion ? .none : .utilityWindow
        }
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        model.adoptPreferredModel()
        focus.key = UUID()
        Task {
            await model.models.refresh()
            model.adoptPreferredModel()
            await model.models.warmUp(model.store.selected.model, contextSize: model.settings.contextSize)
        }
    }

    func hide() {
        guard panel.isVisible else { return }
        model.quickPopover = nil
        panel.orderOut(nil)
    }

    private func position() {
        let mouse = NSEvent.mouseLocation
        let saved = model.settings.quickPanelTopLeft
        let screen = NSScreen.screens.first { saved.map($0.visibleFrame.insetBy(dx: -1, dy: -1).contains) ?? false }
            ?? NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame
        if let saved, visible.insetBy(dx: -1, dy: -1).contains(saved) {
            topLeft = saved
        } else {
            topLeft = NSPoint(x: visible.midX - QuickView.width / 2, y: visible.maxY - 100)
        }
        focus.maxHeight = visible.height * 0.7
        apply()
    }

    private func resize(to height: CGFloat) {
        guard height > 0, abs(height - self.height) > 0.5 else { return }
        self.height = height
        apply()
    }

    private func apply() {
        var frame = NSRect(x: topLeft.x, y: topLeft.y - height, width: QuickView.width, height: height)
        // Dragged low on the screen, it moves up rather than off it.
        if let visible = (panel.screen ?? NSScreen.main)?.visibleFrame, frame.minY < visible.minY, visible.contains(topLeft) {
            frame.origin.y = visible.minY
        }
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }

    func windowDidResignKey(_ notification: Notification) {
        // Later, so that a popover or another window of ours has become key by then.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panel.isVisible, self.model.settings.closeOnOutsideClick,
                  NSApp.keyWindow == nil || NSApp.keyWindow?.identifier == DesktopWindowController.identifier,
                  NSApp.modalWindow == nil, self.model.quickPopover == nil,
                  self.model.engine.pendingApprovals[self.model.store.selectedID] == nil else { return }
            self.hide()
        }
    }

    // Key codes rather than characters, so these work while a Hangul input source is active.
    private func handle(_ event: NSEvent) -> Bool {
        let key = Int(event.keyCode)
        let flags = Keys.flags(event)
        let target = event.window ?? panel
        if key == kVK_Escape, flags.isEmpty {
            if (target.firstResponder as? NSTextView)?.hasMarkedText() == true { return false } // cancels the composition first
            if model.quickPopover != nil {
                model.quickPopover = nil
            } else if model.engine.isGenerating(model.store.selectedID) {
                model.engine.stop(model.store.selectedID)
            } else {
                hide()
            }
            return true
        }
        if flags == .command {
            if key == kVK_ANSI_T { model.newConversation(); focus.key = UUID(); return true }
            if key == kVK_ANSI_Comma { model.quickPopover = nil; model.openSettings(.general); return true }
            if key == kVK_ANSI_W { hide(); return true }
        }
        if flags == [.command, .shift], key == kVK_ANSI_C { model.copyLastAnswer(); return true }
        return Keys.edit(event, in: target)
    }
}
