import XCTest
@testable import Slashpad

@MainActor
final class ChatStoreTests: XCTestCase {
    func testSaveAndRestore() {
        let f = Fixture()
        let id = f.id
        f.store.update(id) {
            $0.title = "포트"
            $0.messages = [
                Message(role: .user, content: "lsof 알려줘"),
                Message(role: .assistant, content: "…", toolCalls: [
                    ToolCall(name: "look", toolName: "look", serverName: "s", arguments: ["n": 1], state: .running),
                ], state: .streaming),
            ]
        }
        f.store.newConversation()
        f.store.save()
        f.store.flush()

        let restored = ChatStore(url: f.url, settings: f.settings)
        XCTAssertEqual(restored.history.map(\.id), [id], "the empty conversation isn't saved")
        XCTAssertEqual(restored[id]?.messages.last?.state, .stopped)
        XCTAssertEqual(restored[id]?.messages.last?.toolCalls.first?.state, .failed)
        XCTAssertEqual(restored[id]?.messages.last?.toolCalls.first?.arguments, ["n": 1])
        XCTAssertTrue(restored.selected.isEmpty)
        XCTAssertEqual(restored.search("LSOF").count, 1)
        XCTAssertEqual(restored.search("없는 말").count, 0)
    }

    func testDamagedFileIsMovedAside() throws {
        let f = Fixture()
        try Data("{not json".utf8).write(to: f.url)
        let store = ChatStore(url: f.url, settings: f.settings)
        XCTAssertTrue(store.history.isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: f.folder.path)
        XCTAssertFalse(names.contains("conversations.json"))
        let aside = try XCTUnwrap(names.first { $0.hasPrefix("conversations.corrupt-") })
        XCTAssertEqual(try String(contentsOf: f.folder.appendingPathComponent(aside), encoding: .utf8), "{not json")
    }

    func testRenameDeleteAndGrouping() {
        let f = Fixture()
        let calendar = Calendar(identifier: .gregorian)
        let now = Date()
        for days in [0, 1, 5, 30] {
            var conversation = Conversation(model: "m")
            conversation.title = "\(days)"
            conversation.messages = [Message(role: .user, content: "q")]
            conversation.updatedAt = calendar.date(byAdding: .day, value: -days, to: now)!
            f.store.insert(conversation, select: true)
        }
        XCTAssertEqual(f.store.grouped(now: now, calendar: calendar).map(\.group), DateGroup.allCases)
        let selected = f.id
        f.store.rename(selected, to: "  새 이름 ")
        XCTAssertEqual(f.store.selected.title, "새 이름")
        f.store.delete(selected)
        XCTAssertNil(f.store[selected])
        XCTAssertTrue(f.store.selected.isEmpty)
        XCTAssertEqual(f.store.newConversation(), f.id)
        XCTAssertEqual(f.store.conversations.filter(\.isEmpty).count, 1)
    }

    func testDataFolderOverrideSeparatesEverything() {
        let real = AppPaths(environment: [:])
        let test = AppPaths(environment: ["SLASHPAD_DATA_DIR": "/tmp/x"])
        XCTAssertNil(real.defaultsSuiteName)
        XCTAssertNotNil(test.defaultsSuiteName)
        XCTAssertNotEqual(real.keychainService, test.keychainService)
        XCTAssertEqual(test.conversationsURL.lastPathComponent, "conversations.json")
        XCTAssertNotEqual(test.dataDirectory, real.dataDirectory)
    }
}
