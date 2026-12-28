import XCTest
@testable import Slashpad

final class OllamaTests: XCTestCase {
    private func collect(_ client: OllamaClient) async throws -> [OllamaChatChunk] {
        var chunks: [OllamaChatChunk] = []
        for try await chunk in client.chat(OllamaChatRequest(model: "m", messages: [], think: false, contextSize: 8192)) {
            chunks.append(chunk)
        }
        return chunks
    }

    /// Cut at every byte position, so Korean characters are split in the middle.
    func testLinesSurviveChunkBoundariesInsideACharacter() async throws {
        let body = FakeOllama.line(content: "안녕하세요 ") + FakeOllama.line(content: "반가워요 👋") + FakeOllama.done((7, 3))
        for size in [1, 2, 4, 7, body.count] {
            let ollama = FakeOllama()
            ollama.add(.init(chunks: stride(from: 0, to: body.count, by: size).map { body.subdata(in: $0..<min($0 + size, body.count)) }))
            let chunks = try await collect(OllamaClient(transport: ollama))
            XCTAssertEqual(chunks.map(\.content).joined(), "안녕하세요 반가워요 👋", "chunk size \(size)")
            XCTAssertEqual(chunks.last?.promptTokens, 7)
            XCTAssertEqual(chunks.last?.responseTokens, 3)
        }
    }

    func testRequestCarriesContextSizeAndThinkOnlyWhenGiven() throws {
        func body(_ think: Bool?) throws -> JSONValue {
            let request = try OllamaClient.chatURLRequest(OllamaChatRequest(model: "m", messages: [], think: think, contextSize: 16384))
            return try XCTUnwrap(JSONValue.parse(try XCTUnwrap(request.httpBody)))
        }
        XCTAssertEqual(try body(false)["think"], false)
        XCTAssertNil(try body(nil)["think"])
        XCTAssertEqual(try body(nil)["options"]?["num_ctx"], 16384)
        XCTAssertEqual(try body(nil)["keep_alive"], "15m")
        XCTAssertEqual(try body(nil)["stream"], true)
        XCTAssertNil(try body(nil)["tools"])
    }

    func testErrorsAreToldApart() async {
        func failure(_ ollama: FakeOllama) async -> OllamaError? {
            do {
                _ = try await collect(OllamaClient(transport: ollama))
                return nil
            } catch {
                return error as? OllamaError
            }
        }
        let down = FakeOllama()
        down.isDown = true
        let missing = FakeOllama()
        missing.add(.init(chunks: [Data(#"{"error":"model 'm' not found"}"#.utf8)], status: 404))
        let broken = FakeOllama()
        broken.add(.init(chunks: [Data("{\"error\":\"out of memory\"}\n".utf8)]))
        let cut = FakeOllama()
        cut.add(.init(chunks: [FakeOllama.line(content: "half")]))

        let results = [await failure(down), await failure(missing), await failure(broken), await failure(cut)]
        XCTAssertEqual(results, [.notRunning, .modelNotFound("m"), .server("out of memory"), .badResponse])
        XCTAssertEqual(OllamaClient.translate(URLError(.timedOut)) as? OllamaError, .timedOut)
    }

    @MainActor
    func testShortModelNames() {
        let models = ModelCenter()
        XCTAssertEqual(models.shortName(of: "gemma4:26b-a4b-it-qat"), "gemma4 26b")
        XCTAssertEqual(models.shortName(of: "llama3:latest"), "llama3")
        XCTAssertEqual(models.shortName(of: "custom"), "custom")
    }
}
