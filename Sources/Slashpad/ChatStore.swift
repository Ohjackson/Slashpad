import Foundation
import Observation

enum DateGroup: CaseIterable, Sendable {
    case today, yesterday, previousWeek, earlier

    var title: String {
        switch self {
        case .today: return String(localized: "Today")
        case .yesterday: return String(localized: "Yesterday")
        case .previousWeek: return String(localized: "Previous 7 days")
        case .earlier: return String(localized: "Earlier")
        }
    }

    static func of(_ date: Date, now: Date, calendar: Calendar) -> DateGroup {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                           to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ...0: return .today
        case 1: return .yesterday
        case 2...7: return .previousWeek
        default: return .earlier
        }
    }
}

struct ConversationGroup: Identifiable, Sendable {
    var group: DateGroup
    var conversations: [Conversation]
    var id: DateGroup { group }
}

/// Every conversation, shared by both windows.
@MainActor
@Observable
final class ChatStore {
    private struct File: Codable {
        var version = 1
        var conversations: [Conversation]
    }

    private(set) var conversations: [Conversation] = []
    private(set) var selectedID: UUID
    @ObservationIgnored var onDelete: ((UUID) -> Void)?
    @ObservationIgnored private let disk: DurableStore
    @ObservationIgnored private let settings: Settings

    init(url: URL, settings: Settings) {
        self.settings = settings
        disk = DurableStore(url: url)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var loaded: [Conversation] = []
        if let data = disk.loadData() {
            if let file = try? JSONDecoder().decode(File.self, from: data) {
                loaded = file.conversations.map(Self.settled)
            } else {
                disk.quarantineCorruptFile()
            }
        }
        // A launch starts on a fresh conversation; earlier ones are a click away.
        let draft = Conversation(model: settings.preferredModel)
        conversations = loaded + [draft]
        selectedID = draft.id
    }

    var selected: Conversation {
        self[selectedID] ?? Conversation(id: selectedID, model: settings.preferredModel)
    }

    subscript(id: UUID) -> Conversation? {
        conversations.first { $0.id == id }
    }

    /// Saved conversations, the latest first.
    var history: [Conversation] {
        conversations.filter { !$0.isEmpty }.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Conversations whose title, summary or messages contain `query`.
    func search(_ query: String) -> [Conversation] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return history }
        return history.filter { conversation in
            ([conversation.title, conversation.summary ?? ""]
                + conversation.messages.filter { $0.role != .tool }.map(\.content))
                .contains { $0.localizedStandardContains(query) }
        }
    }

    func grouped(matching query: String = "", now: Date = Date(), calendar: Calendar = .current) -> [ConversationGroup] {
        let found = Dictionary(grouping: search(query)) { DateGroup.of($0.updatedAt, now: now, calendar: calendar) }
        return DateGroup.allCases.compactMap { group in
            found[group].map { ConversationGroup(group: group, conversations: $0) }
        }
    }

    /// Selects an empty conversation, reusing the one already there.
    @discardableResult
    func newConversation() -> UUID {
        if let index = conversations.firstIndex(where: \.isEmpty) {
            conversations[index].model = settings.preferredModel
            conversations[index].systemPrompt = nil
            selectedID = conversations[index].id
        } else {
            let conversation = Conversation(model: settings.preferredModel)
            conversations.append(conversation)
            selectedID = conversation.id
        }
        return selectedID
    }

    func select(_ id: UUID) {
        if self[id] != nil { selectedID = id }
    }

    func insert(_ conversation: Conversation, select: Bool) {
        conversations.append(conversation)
        if select { selectedID = conversation.id }
        save()
    }

    func rename(_ id: UUID, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        update(id) { $0.title = title }
        save()
    }

    /// The caller asks the user first.
    func delete(_ id: UUID) {
        onDelete?(id)
        conversations.removeAll { $0.id == id }
        if selectedID == id { newConversation() }
        save()
    }

    /// Picks the model for a conversation, and for the ones started from now on.
    func setModel(_ model: String, for id: UUID) {
        settings.preferredModel = model
        update(id) { $0.model = model }
        save()
    }

    /// Changes a conversation in memory; call `save()` when the change should reach the disk.
    func update(_ id: UUID, _ change: (inout Conversation) -> Void) {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        change(&conversations[index])
    }

    func save() {
        let file = File(conversations: conversations.filter { !$0.isEmpty })
        guard let data = try? JSONEncoder().encode(file) else { return }
        disk.save(data)
    }

    /// Call before the app quits.
    func flush() {
        disk.flush()
    }

    /// Nothing is still running after a restart.
    private static func settled(_ conversation: Conversation) -> Conversation {
        var conversation = conversation
        for index in conversation.messages.indices {
            if conversation.messages[index].state == .streaming { conversation.messages[index].state = .stopped }
            for call in conversation.messages[index].toolCalls.indices
            where [.pending, .awaitingApproval, .running].contains(conversation.messages[index].toolCalls[call].state) {
                conversation.messages[index].toolCalls[call].state = .failed
            }
        }
        return conversation
    }
}
