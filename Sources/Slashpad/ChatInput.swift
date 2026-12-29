import Carbon.HIToolbox
import SwiftUI

/// The message box of both windows: ↩ sends, ⇧↩ breaks the line, and ↩ while Hangul
/// (or any input method) is composing only finishes the composition.
struct ChatInput: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    var placeholder: String
    var fontSize: CGFloat
    /// Changes when the box should take the keyboard.
    var focusKey: UUID
    var onImages: (([Data]) -> Void)?
    /// Lets the send button go through the box, composition and all.
    var handle: InputHandle
    var onSubmit: () -> Bool

    static let maxLines: CGFloat = 5

    func makeNSView(context: Context) -> NSScrollView {
        let textView = ChatInputTextView(frame: .zero)
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityLabel(String(localized: "Message"))

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = textView
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? ChatInputTextView else { return }
        context.coordinator.parent = self
        handle.view = textView
        textView.font = .systemFont(ofSize: fontSize)
        textView.textColor = .labelColor
        textView.placeholder = placeholder
        textView.onImages = onImages
        textView.submit = { [weak textView, coordinator = context.coordinator] in
            guard let textView else { return }
            coordinator.submit(textView)
        }
        textView.onLayout = { [weak textView, coordinator = context.coordinator] in
            guard let textView else { return }
            coordinator.measure(textView)
        }
        if !textView.hasMarkedText(), textView.string != text {
            textView.string = text
            textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        }
        textView.needsDisplay = true
        if textView.focusKey != focusKey {
            textView.focusKey = focusKey
            textView.takeFocus()
        }
        context.coordinator.measure(textView)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ChatInput

        init(_ parent: ChatInput) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? ChatInputTextView else { return }
            parent.text = textView.string
            textView.needsDisplay = true
            measure(textView)
        }

        func submit(_ textView: ChatInputTextView) {
            // Sending with the mouse mid-composition takes the composed characters along.
            if textView.hasMarkedText() {
                textView.unmarkText()
                textView.inputContext?.discardMarkedText()
            }
            parent.text = textView.string
            guard parent.onSubmit() else { return }
            textView.string = ""
            textView.undoManager?.removeAllActions()
            parent.text = ""
            measure(textView)
        }

        func measure(_ textView: NSTextView) {
            guard let layout = textView.layoutManager, let container = textView.textContainer, let font = textView.font else { return }
            layout.ensureLayout(for: container)
            let line = layout.defaultLineHeight(for: font)
            let height = ceil(min(max(layout.usedRect(for: container).height, line), line * ChatInput.maxLines))
            guard height != parent.height else { return }
            // Not while SwiftUI is updating the view.
            DispatchQueue.main.async { [weak self] in self?.parent.height = height }
        }
    }
}

@MainActor
final class InputHandle {
    weak var view: ChatInputTextView?

    func submit() {
        view?.submit?()
    }
}

final class ChatInputTextView: NSTextView {
    var placeholder = ""
    var submit: (() -> Void)?
    var onImages: (([Data]) -> Void)?
    var onLayout: (() -> Void)?
    var focusKey: UUID?
    private var wasComposing = false
    private var wantsFocus = false

    func takeFocus() {
        wantsFocus = true
        DispatchQueue.main.async { [weak self] in self?.focusIfWanted() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in self?.focusIfWanted() }
    }

    private func focusIfWanted() {
        guard wantsFocus, let window else { return }
        wantsFocus = false
        window.makeFirstResponder(self)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        if widthChanged { onLayout?() }
    }

    override func keyDown(with event: NSEvent) {
        wasComposing = hasMarkedText()
        super.keyDown(with: event)
        wasComposing = false
    }

    override func doCommand(by selector: Selector) {
        guard selector == #selector(insertNewline(_:)) else { return super.doCommand(by: selector) }
        if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
            insertNewlineIgnoringFieldEditor(nil)
        } else if !wasComposing, !hasMarkedText() {
            submit?()
        }
    }

    /// Pictures pasted here become attachments when the window takes them.
    override func paste(_ sender: Any?) {
        let pasteboard = NSPasteboard.general
        if let onImages, pasteboard.string(forType: .string) == nil,
           let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) {
            onImages([data])
        } else {
            pasteAsPlainText(sender)
        }
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), onImages != nil,
           NSPasteboard.general.availableType(from: [.png, .tiff]) != nil { return true }
        return super.validateUserInterfaceItem(item)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, let font else { return }
        placeholder.draw(at: NSPoint(x: textContainerInset.width, y: textContainerInset.height),
                         withAttributes: [.font: font, .foregroundColor: NSColor.placeholderTextColor])
    }
}

/// A plain text editor with a placeholder. Unlike `TextEditor` it reports Hangul while it is being composed,
/// so the placeholder makes way at once and closing the editor doesn't lose the last syllable.
struct PromptTextView: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String

    func makeNSView(context: Context) -> NSScrollView {
        let textView = PromptNSTextView(frame: .zero)
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.font = .systemFont(ofSize: 12)
        textView.textColor = .labelColor
        textView.textContainerInset = NSSize(width: 3, height: 7)
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityLabel(String(localized: "This conversation's system prompt"))

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = textView
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? PromptNSTextView else { return }
        textView.placeholder = placeholder
        textView.onChange = { text = $0 }
        if textView.string != text {
            if textView.hasMarkedText() { textView.inputContext?.discardMarkedText() }
            textView.string = text
        }
        textView.needsDisplay = true
    }
}

final class PromptNSTextView: NSTextView {
    var placeholder = ""
    var onChange: ((String) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in
            if let self { self.window?.makeFirstResponder(self) }
        }
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        changed()
    }

    override func didChangeText() {
        super.didChangeText()
        changed()
    }

    private func changed() {
        needsDisplay = true
        onChange?(string)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, let font else { return }
        let padding = textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0)
        placeholder.draw(in: bounds.insetBy(dx: padding, dy: textContainerInset.height),
                         withAttributes: [.font: font, .foregroundColor: NSColor.labelColor.withAlphaComponent(0.42)])
    }
}

/// The shortcuts a window matches by key position, so they work with a Hangul input source too.
@MainActor
enum Keys {
    static func flags(_ event: NSEvent) -> NSEvent.ModifierFlags {
        event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
    }

    /// ⌘C ⌘X ⌘V ⌘A ⌘Z ⇧⌘Z, passed to whatever has the keyboard. A panel that never activates
    /// the app gets no Edit menu to deliver them.
    static func edit(_ event: NSEvent, in window: NSWindow) -> Bool {
        let key = Int(event.keyCode)
        let flags = flags(event)
        guard let responder = window.firstResponder else { return false }
        if flags == .command {
            switch key {
            case kVK_ANSI_C: return responder.tryToPerform(#selector(NSText.copy(_:)), with: nil)
            case kVK_ANSI_X: return responder.tryToPerform(#selector(NSText.cut(_:)), with: nil)
            case kVK_ANSI_V: return responder.tryToPerform(#selector(NSText.paste(_:)), with: nil)
            case kVK_ANSI_A: return responder.tryToPerform(#selector(NSText.selectAll(_:)), with: nil)
            case kVK_ANSI_Z:
                (responder as? NSTextView)?.undoManager?.undo()
                return true
            default: return false
            }
        }
        if flags == [.command, .shift], key == kVK_ANSI_Z {
            (responder as? NSTextView)?.undoManager?.redo()
            return true
        }
        return false
    }
}
