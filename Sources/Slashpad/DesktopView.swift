import SwiftUI
import UniformTypeIdentifiers

/// The regular chat window: conversations on the left, the selected one on the right.
struct DesktopView: View {
    @Bindable var model: AppModel
    let focus: DesktopFocus

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(model: model, focus: focus).frame(width: 220).background(Theme.sidebar)
            Divider()
            ChatPane(model: model, focus: focus).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.graphite)
        }
        .ignoresSafeArea()
    }
}

@MainActor
@Observable
final class DesktopFocus {
    var key = UUID()
    var showsContext = false
    var showsPrompt = false
}

private struct Sidebar: View {
    let model: AppModel
    let focus: DesktopFocus
    @State private var query = ""
    @State private var renaming: UUID?
    @State private var newName = ""
    @State private var deleting: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                model.newConversation()
                focus.key = UUID()
            } label: {
                Label(String(localized: "New conversation"), systemImage: "square.and.pencil")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            TextField(String(localized: "Search"), text: $query)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(String(localized: "Search conversations"))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(model.store.grouped(matching: query)) { group in
                        Text(group.group.title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 2)
                        ForEach(group.conversations) { row($0) }
                    }
                }
            }
            Divider()
            Button { model.openSettings(.general) } label: {
                Label(String(localized: "Settings"), systemImage: "gearshape")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .font(.system(size: 13))
        .padding(10)
        .padding(.top, 30) // the window buttons
        .alert(String(localized: "Rename conversation"), isPresented: present($renaming)) {
            TextField(String(localized: "Name"), text: $newName)
            Button(String(localized: "Rename")) { if let renaming { model.store.rename(renaming, to: newName) } }
            Button(String(localized: "Cancel"), role: .cancel) {}
        }
        .alert(String(localized: "Delete this conversation?"), isPresented: present($deleting)) {
            Button(String(localized: "Delete"), role: .destructive) { if let deleting { model.store.delete(deleting) } }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text(String(localized: "This can't be undone."))
        }
    }

    private func present(_ id: Binding<UUID?>) -> Binding<Bool> {
        Binding(get: { id.wrappedValue != nil }, set: { if !$0 { id.wrappedValue = nil } })
    }

    private func row(_ conversation: Conversation) -> some View {
        let selected = conversation.id == model.store.selectedID
        return Button {
            model.select(conversation.id)
            focus.key = UUID()
        } label: {
            Text(conversation.displayTitle)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(selected ? Color.primary.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            Button(String(localized: "Rename…")) {
                newName = conversation.displayTitle
                renaming = conversation.id
            }
            Button(String(localized: "Delete…"), role: .destructive) { deleting = conversation.id }
        }
    }
}

private struct ChatPane: View {
    @Bindable var model: AppModel
    @Bindable var focus: DesktopFocus

    var body: some View {
        let conversation = model.store.selected
        VStack(spacing: 0) {
            HStack {
                Text(conversation.displayTitle).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer()
                promptButton(conversation)
                ContextButton(model: model, isPresented: $focus.showsContext)
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
            Divider()
            transcript(conversation)
            Composer(model: model, focus: focus)
                .frame(maxWidth: 760)
                .padding(.horizontal, 20)
                .padding(.bottom, 14)
                .padding(.top, 6)
        }
    }

    private func promptButton(_ conversation: Conversation) -> some View {
        IconButton(symbol: "text.bubble", label: String(localized: "This conversation's system prompt")) { focus.showsPrompt.toggle() }
            .overlay(alignment: .topTrailing) {
                if conversation.hasOwnPrompt { PromptDot().padding(2).allowsHitTesting(false) }
            }
            .accessibilityValue(conversation.hasOwnPrompt ? String(localized: "Custom") : String(localized: "Default"))
            .popover(isPresented: $focus.showsPrompt, arrowEdge: .bottom) {
                PromptEditor(model: model, id: conversation.id) { focus.showsPrompt = false }.id(conversation.id)
            }
    }

    private func transcript(_ conversation: Conversation) -> some View {
        let turns = Turn.split(conversation.messages)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let summary = conversation.summary { SummaryNote(summary: summary) }
                    ForEach(turns) { turn in
                        if let question = turn.question { QuestionBubble(message: question) }
                        ForEach(turn.replies) { ReplyView(message: $0, modelName: $0.model.map(model.models.shortName)).equatable() }
                    }
                    ConversationStatus(model: model)
                }
                .frame(maxWidth: 760)
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity)
                .background(ScrollFollower(key: turns.last?.id))
            }
            .onChange(of: model.engine.pendingApprovals[conversation.id]?.id) { _, approval in
                if let approval { DispatchQueue.main.async { proxy.scrollTo(approval, anchor: .bottom) } }
            }
        }
        .id(conversation.id)
    }
}

private struct QuestionBubble: View {
    let message: Message

    var body: some View {
        HStack {
            Spacer(minLength: 60)
            VStack(alignment: .trailing, spacing: 6) {
                if !message.images.isEmpty { ImageStrip(images: message.images) }
                if !message.content.isEmpty {
                    Text(verbatim: message.content)
                        .font(.system(size: 14))
                        .textSelection(.enabled)
                        .padding(.horizontal, 13).padding(.vertical, 9)
                        .background(Theme.bubble, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }
}

/// Keeps the transcript at the bottom while it grows, unless the user has scrolled up.
private struct ScrollFollower: NSViewRepresentable {
    /// A new question goes to the bottom again.
    let key: UUID?

    final class Follower: NSView {
        var key: UUID?
        private var pinned = true
        private var documentHeight: CGFloat = 0
        private var clipHeight: CGFloat = 0
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in self?.watch() }
        }

        private func watch() {
            guard observers.isEmpty, let scroll = enclosingScrollView, let document = scroll.documentView else { return }
            document.postsFrameChangedNotifications = true
            scroll.contentView.postsBoundsChangedNotifications = true
            for (name, object) in [(NSView.frameDidChangeNotification, document),
                                   (NSView.boundsDidChangeNotification, scroll.contentView)] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { self?.changed() }
                })
            }
            scrollToBottom()
        }

        /// Scrolling by hand moves the view without changing any size.
        private func changed() {
            guard let scroll = enclosingScrollView, let document = scroll.documentView else { return }
            let clip = scroll.contentView.bounds
            if document.frame.height != documentHeight || clip.height != clipHeight {
                documentHeight = document.frame.height
                clipHeight = clip.height
                if pinned { scrollToBottom() }
            } else {
                pinned = document.frame.height - clip.maxY < 40
            }
        }

        func scrollToBottom() {
            pinned = true
            guard let scroll = enclosingScrollView, let document = scroll.documentView else { return }
            documentHeight = document.frame.height
            clipHeight = scroll.contentView.bounds.height
            let y = max(0, document.frame.height - scroll.contentView.bounds.height)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? y : 0))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    func makeNSView(context: Context) -> Follower {
        let view = Follower()
        view.key = key
        return view
    }

    func updateNSView(_ view: Follower, context: Context) {
        guard view.key != key else { return }
        view.key = key
        DispatchQueue.main.async { view.scrollToBottom() }
    }
}

private struct Composer: View {
    @Bindable var model: AppModel
    let focus: DesktopFocus
    @State private var inputHeight: CGFloat = 17
    @State private var showsModels = false
    @State private var showsServers = false
    @State private var inputHandle = InputHandle()

    var body: some View {
        let conversation = model.store.selected
        let vision = model.models.supports("vision", conversation.model)
        VStack(alignment: .leading, spacing: 8) {
            if !model.desktopImages.isEmpty {
                ImageStrip(images: model.desktopImages) { model.desktopImages.remove(at: $0) }
                if !vision {
                    Text(String(localized: "This model can't see images. Remove them or pick another model."))
                        .font(.system(size: 11)).foregroundStyle(.orange)
                }
            }
            ChatInput(text: $model.desktopDraft, height: $inputHeight,
                      placeholder: String(localized: "Message"),
                      fontSize: 14, focusKey: focus.key, onImages: vision ? { model.attach($0) } : nil,
                      handle: inputHandle, onSubmit: model.sendDesktop)
                .frame(height: inputHeight)
            HStack(spacing: 10) {
                IconButton(symbol: "plus", label: vision ? String(localized: "Attach image") : String(localized: "This model can't see images"), size: 14) {
                    pickImages()
                }
                .disabled(!vision)
                mcpButton
                Spacer()
                modelButton(conversation)
                SendButton(model: model, symbol: "arrow.up.circle.fill",
                           disabled: model.desktopDraft.isEmpty && model.desktopImages.isEmpty,
                           send: inputHandle.submit)
            }
        }
        .padding(12)
        .background(Theme.field, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.border))
    }

    private var mcpButton: some View {
        let count = model.mcp.servers.filter { $0.config.isEnabled }.count
        return Button { showsServers.toggle() } label: {
            Label { Text(verbatim: "MCP \(count)") } icon: { Image(systemName: "powerplug") }
                .font(.system(size: 12))
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Color.primary.opacity(0.07), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "MCP servers"))
        .popover(isPresented: $showsServers, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 8) {
                if model.mcp.servers.isEmpty {
                    Text(String(localized: "No MCP servers yet")).foregroundStyle(.secondary)
                }
                ForEach(model.mcp.servers) { server in
                    Toggle(isOn: Binding(get: { server.config.isEnabled },
                                         set: { model.mcp.setEnabled($0, for: server.id) })) {
                        HStack(spacing: 6) {
                            StatusDot(color: server.status.color)
                            Text(verbatim: server.config.name).lineLimit(1)
                            Spacer()
                            Text(server.status.title).foregroundStyle(.secondary)
                        }
                    }
                }
                Divider()
                Button(String(localized: "MCP settings…")) {
                    showsServers = false
                    model.openSettings(.mcp)
                }
            }
            .font(.system(size: 12))
            .padding(12)
            .frame(width: 260)
        }
    }

    private func modelButton(_ conversation: Conversation) -> some View {
        let status = model.models.status(of: conversation.model)
        return Button {
            showsModels.toggle()
            model.refreshModels()
        } label: {
            HStack(spacing: 6) {
                ModelDot(status: status)
                Text(verbatim: model.models.shortName(of: conversation.model)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Model"))
        .accessibilityValue("\(conversation.model), \(status.title)")
        .popover(isPresented: $showsModels, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 2) {
                if model.models.installed.isEmpty {
                    Text(model.models.isReachable ? String(localized: "No models installed") : String(localized: "Ollama isn't running"))
                        .foregroundStyle(.secondary).padding(8)
                    if !model.models.isReachable {
                        Button(String(localized: "Start Ollama")) { model.startOllama() }.padding(8)
                    }
                }
                ForEach(model.models.installed) { installed in
                    Button {
                        model.setModel(installed.name)
                        showsModels = false
                    } label: {
                        HStack(spacing: 7) {
                            ModelDot(status: model.models.status(of: installed.name))
                            Text(verbatim: installed.name)
                            Spacer()
                            if installed.name == conversation.model { Image(systemName: "checkmark") }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .font(.system(size: 12))
            .padding(6)
            .frame(width: 260)
        }
    }

    private func pickImages() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        model.attach(panel.urls.compactMap { try? Data(contentsOf: $0) })
    }
}

struct StatusDot: View {
    let color: Color

    var body: some View {
        Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
    }
}

/// Filled green: in memory; outline: at rest; orange: loading; red: Ollama is off.
struct ModelDot: View {
    let status: ModelStatus

    var body: some View {
        Group {
            if status == .idle {
                Circle().strokeBorder(Color.secondary, lineWidth: 1.2)
            } else {
                Circle().fill(status == .loaded ? Color.green : status == .loading ? .orange : .red)
            }
        }
        .frame(width: 7, height: 7)
        .accessibilityLabel(status.title)
    }
}

extension ModelStatus {
    var title: String {
        switch self {
        case .loaded: return String(localized: "In memory")
        case .idle: return String(localized: "Not loaded")
        case .loading: return String(localized: "Loading")
        case .offline: return String(localized: "Ollama isn't running")
        }
    }
}

extension MCPServerStatus {
    var title: String {
        switch self {
        case .disconnected: return String(localized: "Disconnected")
        case .connecting: return String(localized: "Connecting…")
        case .connected: return String(localized: "Connected")
        case .needsSignIn: return String(localized: "Sign-in needed")
        case .failed: return String(localized: "Failed")
        }
    }

    var color: Color {
        switch self {
        case .connected: return .green
        case .connecting: return .orange
        case .disconnected: return .gray
        case .needsSignIn, .failed: return .red
        }
    }
}
