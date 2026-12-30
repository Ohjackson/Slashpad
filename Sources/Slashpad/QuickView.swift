import SwiftUI

/// The quick panel: title bar, input, and the answers below with the latest on top.
struct QuickView: View {
    @Bindable var model: AppModel
    /// Changes every time the panel opens, to put the cursor back in the input.
    let focus: QuickFocus
    /// The height the content wants; the panel follows it.
    let onHeight: (CGFloat) -> Void

    static let width: CGFloat = 620

    @State private var inputHeight: CGFloat = 21
    @State private var answersHeight: CGFloat = 0
    @State private var inputHandle = InputHandle()

    var body: some View {
        let conversation = model.store.selected
        let hasAnswers = !conversation.isEmpty || model.engine.failures[conversation.id] != nil
        VStack(spacing: 0) {
            topBar(conversation)
            Divider()
            input(conversation)
            if hasAnswers {
                Divider()
                answers(conversation)
            }
        }
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { geometry in
            Color.clear
                .onAppear { onHeight(geometry.size.height) }
                .onChange(of: geometry.size.height) { _, height in onHeight(height) }
        })
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.graphite)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.border))
        .ignoresSafeArea()
    }

    private func topBar(_ conversation: Conversation) -> some View {
        HStack(spacing: 8) {
            Button { model.quickPopover = model.quickPopover == nil ? .conversations : nil } label: {
                HStack(spacing: 5) {
                    Text(conversation.displayTitle).font(.system(size: 13, weight: .bold)).lineLimit(1)
                    if conversation.hasOwnPrompt { PromptDot() }
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                }
                .frame(height: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Conversations"))
            .accessibilityValue(conversation.displayTitle)
            // One popover for both, so that going from the list to the prompt doesn't close and reopen it.
            .popover(isPresented: presented(.conversations, .prompt), arrowEdge: .bottom) {
                if model.quickPopover == .prompt {
                    PromptEditor(model: model, id: conversation.id) { model.quickPopover = nil }.id(conversation.id)
                } else {
                    ConversationList(model: model)
                }
            }
            Spacer()
            ContextButton(model: model, isPresented: presented(.context))
            IconButton(symbol: "gearshape", label: String(localized: "Settings")) { model.openSettings(.general) }
            IconButton(symbol: "macwindow", label: String(localized: "Open desktop window")) { model.openDesktop() }
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .frame(height: 48)
        .background(WindowDragArea())
    }

    private func presented(_ popovers: QuickPopover...) -> Binding<Bool> {
        func isOpen() -> Bool { model.quickPopover.map(popovers.contains) ?? false }
        return Binding(get: isOpen, set: { if !$0, isOpen() { model.quickPopover = nil } })
    }

    private func input(_ conversation: Conversation) -> some View {
        HStack(spacing: 10) {
            ChatInput(text: $model.quickDraft, height: $inputHeight,
                      placeholder: conversation.isEmpty ? String(localized: "Ask anything") : String(localized: "Ask a follow-up"),
                      fontSize: 17, focusKey: focus.key, handle: inputHandle, onSubmit: model.sendQuick)
                .frame(height: inputHeight)
            SendButton(model: model, symbol: "return", disabled: model.quickDraft.isEmpty, send: inputHandle.submit)
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
        .frame(minHeight: 54)
    }

    private func answers(_ conversation: Conversation) -> some View {
        let turns = Turn.split(conversation.messages)
        let maxHeight = max(160, focus.maxHeight - 48 - max(54, inputHeight + 16) - 2)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let latest = turns.last {
                        turnView(latest)
                        ConversationStatus(model: model)
                        ForEach(turns.dropLast().reversed()) { turn in
                            Divider()
                            turnView(turn)
                        }
                    } else {
                        ConversationStatus(model: model)
                    }
                    if let summary = conversation.summary {
                        if !turns.isEmpty { Divider() }
                        SummaryNote(summary: summary)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id("top")
                .background(GeometryReader { geometry in
                    Color.clear
                        .onAppear { answersHeight = geometry.size.height }
                        .onChange(of: geometry.size.height) { _, height in answersHeight = height }
                })
            }
            .frame(height: min(answersHeight, maxHeight))
            .onChange(of: turns.last?.id) { _, _ in proxy.scrollTo("top", anchor: .top) }
            .onChange(of: model.engine.pendingApprovals[conversation.id]?.id) { _, approval in
                // After the card is laid out.
                if let approval { DispatchQueue.main.async { proxy.scrollTo(approval, anchor: .bottom) } }
            }
        }
        .id(conversation.id)
    }

    @ViewBuilder private func turnView(_ turn: Turn) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let question = turn.question {
                Text(verbatim: question.content)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !question.images.isEmpty { ImageStrip(images: question.images) }
            }
            ForEach(turn.replies) { ReplyView(message: $0, modelName: $0.model.map(model.models.shortName)).equatable() }
        }
    }
}

@MainActor
@Observable
final class QuickFocus {
    var key = UUID()
    /// 70% of the screen the panel is on.
    var maxHeight: CGFloat = 600
}

private struct ConversationList: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            row(selected: false, action: model.newConversation) {
                Label(String(localized: "New conversation"), systemImage: "square.and.pencil")
                Spacer()
                Text(verbatim: "⌘T").foregroundStyle(.secondary)
            }
            row(selected: false, action: { model.quickPopover = .prompt }) {
                Label(String(localized: "This conversation's prompt…"), systemImage: "text.bubble")
                Spacer()
            }
            let recent = Array(model.store.history.prefix(8))
            if !recent.isEmpty {
                Divider().padding(.vertical, 3)
                ForEach(recent) { conversation in
                    row(selected: conversation.id == model.store.selectedID, action: { model.select(conversation.id) }) {
                        Text(conversation.displayTitle).lineLimit(1)
                        Spacer()
                    }
                }
            }
        }
        .font(.system(size: 13))
        .padding(6)
        .frame(width: 280)
    }

    private func row(selected: Bool, action: @escaping () -> Void, @ViewBuilder content: () -> some View) -> some View {
        Button(action: action) {
            HStack { content() }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(selected ? Color.accentColor.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The borderless panel is moved by its title bar.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
            (window as? QuickPanel)?.userDragged()
        }
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}
}

struct ImageStrip: View {
    let images: [Data]
    var remove: ((Int) -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(images.enumerated()), id: \.offset) { index, data in
                if let image = NSImage(data: data) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .accessibilityLabel(String(localized: "Attached image"))
                        .overlay(alignment: .topTrailing) {
                            if let remove {
                                IconButton(symbol: "xmark.circle.fill", label: String(localized: "Remove image")) { remove(index) }
                                    .offset(x: 8, y: -8)
                            }
                        }
                }
            }
        }
    }
}
