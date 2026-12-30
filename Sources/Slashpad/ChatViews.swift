import SwiftUI

/// A question and everything answered to it.
struct Turn: Identifiable, Equatable {
    var id: UUID
    var question: Message?
    var replies: [Message]

    static func split(_ messages: [Message]) -> [Turn] {
        var turns: [Turn] = []
        for message in messages where message.role != .tool {
            if message.role == .user {
                turns.append(Turn(id: message.id, question: message, replies: []))
            } else if turns.isEmpty {
                turns.append(Turn(id: message.id, question: nil, replies: [message]))
            } else {
                turns[turns.count - 1].replies.append(message)
            }
        }
        return turns
    }
}

/// One answer: the tools it used, then its text. Redrawn only when the message changes.
struct ReplyView: View, Equatable {
    let message: Message
    /// The short name of the model that wrote it.
    let modelName: String?
    @State private var expanded: Set<UUID> = []

    nonisolated static func == (lhs: ReplyView, rhs: ReplyView) -> Bool {
        lhs.message == rhs.message && lhs.modelName == rhs.modelName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(message.toolCalls) { call in
                ToolChip(call: call, isExpanded: expanded.contains(call.id)) {
                    expanded.formSymmetricDifference([call.id])
                }
            }
            if !message.content.isEmpty {
                MarkdownView(text: message.content, isStreaming: message.state == .streaming)
            }
            if message.state == .stopped {
                Text(String(localized: "Stopped")).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if let duration = message.duration {
                Text(verbatim: [modelName, AnswerTime.text(duration)].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum AnswerTime {
    /// "4.1s", or "1m 5s" from a minute on.
    static func text(_ seconds: TimeInterval) -> String {
        let tenths = (seconds * 10).rounded() / 10
        return tenths < 60 ? String(localized: "\(String(format: "%.1f", tenths))s") : whole(seconds.rounded())
    }

    /// Whole seconds, for a clock that is still running.
    static func whole(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        return total < 60 ? String(localized: "\(total)s") : String(localized: "\(total / 60)m \(total % 60)s")
    }
}

struct ToolChip: View {
    let call: ToolCall
    let isExpanded: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: toggle) {
                HStack(spacing: 5) {
                    Image(systemName: "powerplug").foregroundStyle(.secondary)
                    Text(verbatim: call.serverName.isEmpty ? call.toolName : "\(call.serverName) · \(call.toolName)")
                        .lineLimit(1)
                    status
                }
                .font(.system(size: 12))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.07), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(call.serverName) \(call.toolName), \(statusText)")
            .accessibilityHint(String(localized: "Shows arguments and result"))
            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    DetailText(title: String(localized: "Arguments"), text: call.arguments.prettyText)
                    if let result = call.result { DetailText(title: String(localized: "Result"), text: result) }
                }
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch call.state {
        case .pending, .awaitingApproval: Image(systemName: "hourglass")
        case .running: ProgressView().controlSize(.mini)
        case .done: Image(systemName: "checkmark").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
        case .denied: Image(systemName: "nosign").foregroundStyle(.red)
        }
    }

    private var statusText: String {
        switch call.state {
        case .pending, .awaitingApproval: return String(localized: "Waiting")
        case .running: return String(localized: "Running")
        case .done: return String(localized: "Done")
        case .failed: return String(localized: "Failed")
        case .denied: return String(localized: "Declined")
        }
    }
}

private struct DetailText: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
            ScrollView {
                Text(verbatim: text)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(maxHeight: 130)
            .fixedSize(horizontal: false, vertical: true)
            .background(Theme.codeBox, in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

/// Asks before a tool that may change something runs. No button answers to ↩.
struct ApprovalCard: View {
    let model: AppModel
    let approval: ToolApproval

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(String(localized: "Run this tool?"), systemImage: "hand.raised")
                .font(.system(size: 13, weight: .semibold))
            Text(verbatim: "\(approval.serverName) · \(approval.toolName)").font(.system(size: 13))
            DetailText(title: String(localized: "Arguments"), text: approval.arguments.prettyText)
            HStack {
                Button(String(localized: "Allow")) { model.engine.respond(to: approval, with: .allow) }
                Button(String(localized: "Always allow this tool")) { model.engine.respond(to: approval, with: .alwaysAllow) }
                Spacer()
                Button(String(localized: "Deny")) { model.engine.respond(to: approval, with: .deny) }
            }
            .focusable(false)
        }
        .padding(12)
        .background(Theme.field, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.orange.opacity(0.7)))
    }
}

struct FailureRow: View {
    let model: AppModel
    let conversationID: UUID
    let failure: OllamaError

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(.red)
            Text(failure.localizedDescription).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if failure == .notRunning {
                Button(String(localized: "Start Ollama")) { model.startOllama() }
            }
            Button(String(localized: "Try again")) { model.engine.retry(conversationID) }
        }
        .font(.system(size: 13))
    }
}

/// Shown until the first text of an answer arrives, and while summarizing.
struct WorkingRow: View {
    let text: String
    /// Seconds so far, shown from the first full second on.
    var elapsed: () -> TimeInterval? = { nil }

    var body: some View {
        HStack(spacing: 7) {
            ProgressView().controlSize(.small)
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                Text(verbatim: [text, elapsed().flatMap { $0 < 1 ? nil : AnswerTime.whole($0) }].compactMap { $0 }.joined(separator: " "))
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// The state under the latest turn: the approval card, the wait, or what went wrong.
struct ConversationStatus: View {
    let model: AppModel

    var body: some View {
        let conversation = model.store.selected
        let engine = model.engine
        VStack(alignment: .leading, spacing: 8) {
            if let approval = engine.pendingApprovals[conversation.id] {
                ApprovalCard(model: model, approval: approval).id(approval.id)
            } else if engine.summarizing.contains(conversation.id) {
                WorkingRow(text: String(localized: "Summarizing…"))
            } else if engine.isGenerating(conversation.id), waiting(conversation) {
                WorkingRow(text: model.models.status(of: conversation.model) == .loading
                    ? String(localized: "Loading the model…") : String(localized: "Thinking…")) { engine.elapsed(conversation.id) }
            }
            if let failure = engine.failures[conversation.id] {
                FailureRow(model: model, conversationID: conversation.id, failure: failure)
            }
        }
    }

    private func waiting(_ conversation: Conversation) -> Bool {
        guard let last = conversation.messages.last else { return false }
        if last.role != .assistant { return true }
        return last.content.isEmpty && last.toolCalls.isEmpty
    }
}

struct SummaryNote: View {
    let summary: String
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(String(localized: "Continued from a summary of the earlier conversation"), isExpanded: $isExpanded) {
            MarkdownView(text: summary).padding(.top, 6)
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
    }
}

extension ContextUsage {
    var color: Color {
        switch level {
        case .normal: return .accentColor
        case .warning: return .orange
        case .critical: return .red
        }
    }

    var percent: Int { Int((fraction * 100).rounded()) }
}

/// The 44×5 bar and percentage; clicking shows where the tokens go.
struct ContextButton: View {
    let model: AppModel
    @Binding var isPresented: Bool

    var body: some View {
        let usage = model.engine.contextUsage(for: model.store.selectedID)
        Button { isPresented.toggle() } label: {
            HStack(spacing: 6) {
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.14))
                    Capsule().fill(usage.color).frame(width: 44 * usage.fraction)
                }
                .frame(width: 44, height: 5)
                Text(verbatim: "\(usage.percent)%")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(usage.level == .normal ? AnyShapeStyle(.secondary) : AnyShapeStyle(usage.color))
            }
            .frame(height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Context used"))
        .accessibilityValue("\(usage.percent)%")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) { ContextDetails(model: model) }
    }
}

/// Marks a conversation with a system prompt of its own.
struct PromptDot: View {
    var body: some View {
        Circle().fill(Color.accentColor).frame(width: 7, height: 7)
    }
}

/// Edits the system prompt of one conversation. Left empty, the one from Settings shows through and is used.
struct PromptEditor: View {
    let model: AppModel
    let id: UUID
    let close: () -> Void

    var body: some View {
        let hasOwnPrompt = model.store[id]?.hasOwnPrompt == true
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "This conversation's system prompt")).font(.system(size: 13, weight: .semibold))
            PromptTextView(text: text, placeholder: model.settings.systemPrompt)
                .frame(height: 120)
                .background(Theme.field, in: RoundedRectangle(cornerRadius: 6))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.border))
            Text(hasOwnPrompt ? String(localized: "Used from your next question on.")
                              : String(localized: "Leave empty to use the default prompt from Settings."))
                .foregroundStyle(.secondary)
            HStack {
                if hasOwnPrompt { Button(String(localized: "Use default")) { text.wrappedValue = "" } }
                Spacer()
                Button(String(localized: "Done"), action: close).buttonStyle(.borderedProminent)
            }
        }
        .font(.system(size: 12))
        .padding(12)
        .frame(width: 340)
        .onExitCommand(perform: close)
        .onDisappear { model.store.save() }
    }

    /// Kept as typed, so closing the popover any way loses nothing.
    private var text: Binding<String> {
        Binding(get: { model.store[id]?.systemPrompt ?? "" },
                set: { new in model.store.update(id) { $0.systemPrompt = new.isEmpty ? nil : new } })
    }
}

struct ContextDetails: View {
    let model: AppModel

    var body: some View {
        let id = model.store.selectedID
        let usage = model.engine.contextUsage(for: id)
        let tools = min(usage.toolEstimate, usage.used)
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "\(usage.used.formatted()) / \(usage.limit.formatted())")
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
            row(String(localized: "Conversation"), (usage.used - tools).formatted())
            row(String(localized: "MCP tools"), String(localized: "about \(usage.toolEstimate.formatted())"))
            Divider()
            Button(String(localized: "Continue in a new conversation")) { model.continueConversation() }
                .disabled(model.engine.isGenerating(id) || model.store.selected.isEmpty)
        }
        .font(.system(size: 12))
        .padding(12)
        .frame(width: 240)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(verbatim: value).monospacedDigit()
        }
    }
}

/// ↩ (or the up arrow), turning into a stop button while an answer is written.
struct SendButton: View {
    let model: AppModel
    let symbol: String
    let disabled: Bool
    let send: () -> Void

    var body: some View {
        let id = model.store.selectedID
        if model.engine.isGenerating(id) {
            IconButton(symbol: "stop.circle.fill", label: String(localized: "Stop"), size: 19) { model.engine.stop(id) }
        } else {
            IconButton(symbol: symbol, label: String(localized: "Send"), size: symbol == "return" ? 14 : 20, action: send)
                .disabled(disabled)
        }
    }
}
