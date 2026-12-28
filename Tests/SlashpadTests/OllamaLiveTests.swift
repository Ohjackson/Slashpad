import XCTest
@testable import Slashpad

/// Talks to the real Ollama on this Mac. Run with SLASHPAD_OLLAMA_TEST=1.
@MainActor
final class OllamaLiveTests: XCTestCase {
    private var model = ""

    override func setUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SLASHPAD_OLLAMA_TEST"] == "1", "set SLASHPAD_OLLAMA_TEST=1")
        model = Settings.defaultModelName
    }

    private func fixture() async -> Fixture {
        let f = Fixture(client: OllamaClient())
        f.settings.preferredModel = model
        f.store.newConversation()
        await f.models.refresh()
        return f
    }

    func testStreaming() async {
        let f = await fixture()
        XCTAssertTrue(f.models.isReachable)
        XCTAssertTrue(f.models.installed.contains { $0.name == model })
        f.engine.send("1부터 20까지 한 줄에 하나씩 써줘.", in: f.id)
        var lengths: Set<Int> = []
        while f.engine.isGenerating(f.id) {
            lengths.insert(f.messages.last?.content.count ?? 0)
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(f.engine.failures[f.id])
        XCTAssertGreaterThan(lengths.count, 2, "the answer arrived in pieces")
        XCTAssertTrue(f.messages.last?.content.contains("20") == true)
        XCTAssertGreaterThan(f.store.selected.tokenCount, 0)
        print("LIVE stream: \(lengths.count) updates, \(f.store.selected.tokenCount) tokens:", f.messages.last?.content.prefix(60) ?? "")
    }

    func testToolCall() async {
        let f = await fixture()
        f.tools.output = ToolOutput(text: #"["우유 사기"]"#)
        f.settings.systemPrompt = "Use the look tool to read the user's todo list. Answer in Korean."
        f.engine.send("내 할 일 목록을 look 도구로 확인해서 알려줘.", in: f.id)
        await f.engine.waitUntilIdle(f.id)
        XCTAssertNil(f.engine.failures[f.id])
        XCTAssertEqual(f.tools.calls.first?.0, "look")
        XCTAssertTrue(f.messages.last?.content.contains("우유") == true)
        print("LIVE tool:", f.tools.calls.map(\.0), "→", f.messages.last?.content ?? "")
    }
}
