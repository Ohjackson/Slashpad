import XCTest
@testable import Slashpad

@MainActor
final class ChatEngineTests: XCTestCase {
    private func run(_ fixture: Fixture, _ question: String) async {
        XCTAssertTrue(fixture.engine.send(question, in: fixture.id))
        await fixture.engine.waitUntilIdle(fixture.id)
    }

    func testAnswerTitleTokensAndSystemPrompt() async {
        let f = Fixture()
        f.ollama.say("네", tokens: (100, 20))
        await run(f, "맥에서 포트 쓰는 프로세스 찾는 법 알려줘, 그리고 종료하는 법도 같이 알려줘")
        XCTAssertEqual(f.messages.map(\.role), [.user, .assistant])
        XCTAssertEqual(f.messages[1].content, "네")
        XCTAssertEqual(f.messages[1].state, .complete)
        XCTAssertTrue(f.store.selected.title.hasSuffix("…"))
        XCTAssertLessThanOrEqual(f.store.selected.title.count, 31)
        XCTAssertEqual(f.engine.contextUsage(for: f.id).used, 120)
        XCTAssertEqual(f.engine.contextUsage(for: f.id).limit, 32768)
        XCTAssertEqual(f.ollama.chatRequests[0]["messages"]?.arrayValue?.first?["role"], "system")
        XCTAssertEqual(f.ollama.chatRequests[0]["think"], false)
    }

    func testTheModelIsToldTheDate() throws {
        let seoul = try XCTUnwrap(TimeZone(identifier: "Asia/Seoul"))
        // Already Wednesday the 30th in Seoul, over the end of a year.
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-29T15:30:00Z"))
        let note = ChatEngine.dateNote(for: date, timeZone: seoul)
        XCTAssertTrue(note.contains("Today is Wednesday, 2026-12-30."))
        XCTAssertTrue(note.contains("This week: Mon 2026-12-28,"))
        XCTAssertTrue(note.contains("Fri 2027-01-01, Sat 2027-01-02, Sun 2027-01-03."))
        XCTAssertTrue(note.contains("Next week: Mon 2027-01-04,"))
        // A week ends on Sunday, not before it.
        let sunday = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-01-03T03:00:00Z"))
        XCTAssertTrue(ChatEngine.dateNote(for: sunday, timeZone: seoul).contains("This week: Mon 2026-12-28,"))

        let f = Fixture()
        f.engine.now = { date }
        f.settings.systemPrompt = "" // told even without a prompt
        let system = try XCTUnwrap(f.engine.history(of: f.store.selected).first)
        XCTAssertEqual(system.role, "system")
        XCTAssertTrue(system.content.hasPrefix("Today is "))
        XCTAssertFalse(system.content.contains(ChatEngine.toolNote))
        XCTAssertTrue(f.engine.history(of: f.store.selected, offersTools: true)[0].content.contains(ChatEngine.toolNote))
    }

    func testReadOnlyToolRunsAndItsResultGoesBackToTheModel() async {
        let f = Fixture()
        f.ollama.ask("look", ["q": "할 일"])
        f.ollama.say("done")
        await run(f, "look")
        XCTAssertEqual(f.tools.calls.map(\.0), ["look"])
        XCTAssertEqual(f.messages.map(\.role), [.user, .assistant, .tool, .assistant])
        XCTAssertEqual(f.messages[1].toolCalls.first?.state, .done)
        XCTAssertEqual(f.messages[1].toolCalls.first?.result, "result")
        let sent = f.ollama.chatRequests[1]["messages"]?.arrayValue ?? []
        XCTAssertEqual(sent.last?["role"], "tool")
        XCTAssertEqual(sent.last?["tool_name"], "look")
        XCTAssertEqual(sent.dropLast().last?["tool_calls"]?.arrayValue?.first?["function"]?["arguments"]?["q"], "할 일")
    }

    func testToolRoundsStopAtEight() async {
        let f = Fixture()
        for _ in 0..<20 { f.ollama.ask("look") }
        await run(f, "loop")
        XCTAssertEqual(f.tools.calls.count, 8)
        XCTAssertEqual(f.ollama.chatRequests.count, 9)
        XCTAssertNotNil(f.ollama.chatRequests[7]["tools"])
        XCTAssertNil(f.ollama.chatRequests[8]["tools"])
        XCTAssertFalse(f.engine.isGenerating(f.id))
    }

    func testUnmarkedToolWaitsAndDenialReachesTheModel() async throws {
        let f = Fixture()
        f.ollama.ask("change", ["value": 1])
        f.ollama.say("알겠습니다")
        f.engine.send("change it", in: f.id)
        try await eventually("approval") { f.engine.pendingApprovals[f.id] != nil }
        XCTAssertTrue(f.tools.calls.isEmpty)
        XCTAssertEqual(f.messages[1].toolCalls.first?.state, .awaitingApproval)
        let approval = try XCTUnwrap(f.engine.pendingApprovals[f.id])
        XCTAssertEqual(approval.arguments["value"], 1)
        f.engine.respond(to: approval, with: .deny)
        await f.engine.waitUntilIdle(f.id)
        XCTAssertTrue(f.tools.calls.isEmpty)
        XCTAssertEqual(f.messages[1].toolCalls.first?.state, .denied)
        let sent = f.ollama.chatRequests[1]["messages"]?.arrayValue ?? []
        XCTAssertTrue(sent.last?["content"]?.stringValue?.contains("declined") == true)
    }

    func testAlwaysAllowIsRememberedPerServerAndTool() async throws {
        let f = Fixture()
        f.ollama.ask("change")
        f.ollama.say("a")
        f.ollama.ask("change")
        f.ollama.say("b")
        f.engine.send("once", in: f.id)
        try await eventually("approval") { f.engine.pendingApprovals[f.id] != nil }
        f.engine.respond(to: try XCTUnwrap(f.engine.pendingApprovals[f.id]), with: .alwaysAllow)
        await f.engine.waitUntilIdle(f.id)
        await run(f, "twice")
        XCTAssertEqual(f.tools.calls.count, 2)
        XCTAssertEqual(f.settings.allowedTools.map(\.tool), ["change"])

        var other = f.tools.availableTools[1]
        XCTAssertFalse(ToolPolicy.needsApproval(other, allowed: f.settings.allowedTools))
        other.serverID = UUID()
        XCTAssertTrue(ToolPolicy.needsApproval(other, allowed: f.settings.allowedTools))
    }

    func testAnswersKeepTheirModelAndTimeWithoutTheApprovalWait() async throws {
        let f = Fixture()
        f.ollama.ask("change")
        f.ollama.say("바꿨습니다")
        f.engine.send("change it", in: f.id)
        XCTAssertNotNil(f.engine.elapsed(f.id))
        try await eventually("approval") { f.engine.pendingApprovals[f.id] != nil }
        try await Task.sleep(for: .seconds(2))
        f.engine.respond(to: try XCTUnwrap(f.engine.pendingApprovals[f.id]), with: .allow)
        await f.engine.waitUntilIdle(f.id)
        XCTAssertNil(f.engine.elapsed(f.id))
        // Only the message that ends the answer carries the time.
        XCTAssertNil(f.messages[1].duration)
        let answer = try XCTUnwrap(f.messages.last)
        XCTAssertEqual(answer.model, "test-model")
        XCTAssertGreaterThan(try XCTUnwrap(answer.duration), 0)
        XCTAssertLessThan(try XCTUnwrap(answer.duration), 2)
        // It is saved with the conversation.
        f.store.save()
        f.store.flush()
        let saved = ChatStore(url: f.url, settings: f.settings)
        XCTAssertEqual(saved[f.id]?.messages.last?.duration, answer.duration)
    }

    func testAnswerTimes() {
        XCTAssertEqual(AnswerTime.text(4.13), "4.1s")
        XCTAssertEqual(AnswerTime.text(59.96), "1m 0s")
        XCTAssertEqual(AnswerTime.text(64.6), "1m 5s")
        XCTAssertEqual(AnswerTime.whole(2.9), "2s")
    }

    func testMessagesSavedWithoutATimeStillOpen() throws {
        var old = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(Message(role: .assistant, content: "네"))) as? [String: Any])
        old["model"] = nil
        old["duration"] = nil
        let message = try JSONDecoder().decode(Message.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(message.duration)
        XCTAssertEqual(message.content, "네")
    }

    func testStopKeepsThePartialAnswer() async throws {
        let f = Fixture()
        f.ollama.add(.init(chunks: [FakeOllama.line(content: "부분 "), FakeOllama.line(content: "답변")], hangs: true))
        f.engine.send("긴 질문", in: f.id)
        try await eventually("text") { f.messages.last?.content == "부분 답변" }
        XCTAssertFalse(f.engine.send("another", in: f.id))
        f.engine.stop(f.id)
        XCTAssertFalse(f.engine.isGenerating(f.id))
        XCTAssertEqual(f.messages.last?.content, "부분 답변")
        XCTAssertEqual(f.messages.last?.state, .stopped)
    }

    func testStopWhileWaitingForApproval() async throws {
        let f = Fixture()
        f.ollama.ask("change")
        f.engine.send("change", in: f.id)
        try await eventually("approval") { f.engine.pendingApprovals[f.id] != nil }
        f.engine.stop(f.id)
        XCTAssertNil(f.engine.pendingApprovals[f.id])
        XCTAssertTrue(f.tools.calls.isEmpty)
        XCTAssertEqual(f.messages.map(\.role), [.user, .assistant, .tool])
        XCTAssertEqual(f.messages[1].toolCalls.first?.state, .failed)
    }

    func testOfflineFailureKeepsTheQuestion() async {
        let f = Fixture()
        f.ollama.isDown = true
        await run(f, "hello")
        XCTAssertEqual(f.engine.failures[f.id], .notRunning)
        XCTAssertEqual(f.messages.map(\.role), [.user])
        XCTAssertEqual(f.models.status(of: "test-model"), .offline)
    }

    func testContinuingCarriesTheSummaryAndFailureKeepsTheOriginal() async {
        let f = Fixture()
        f.ollama.say("answer")
        await run(f, "question")
        let original = f.id

        f.ollama.add(.init(chunks: [Data("{\"error\":\"boom\"}\n".utf8)]))
        await f.engine.continueInNewConversation(from: original)
        XCTAssertEqual(f.id, original)
        XCTAssertEqual(f.engine.failures[original], .server("boom"))
        XCTAssertEqual(f.store.history.count, 1)

        f.ollama.say("요약입니다")
        await f.engine.continueInNewConversation(from: original)
        XCTAssertNotEqual(f.id, original)
        XCTAssertEqual(f.store.selected.summary, "요약입니다")
        XCTAssertTrue(f.engine.history(of: f.store.selected)[0].content.contains("요약입니다"))
        XCTAssertEqual(f.store.history.count, 2)
    }

    func testAConversationsOwnPromptReplacesTheDefault() async throws {
        let f = Fixture()
        f.settings.systemPrompt = "DEFAULT"
        f.store.update(f.id) { $0.systemPrompt = "OWN" }
        f.ollama.say("answer")
        await run(f, "question")
        let sent = f.engine.history(of: f.store.selected)[0].content
        XCTAssertTrue(sent.hasPrefix("OWN\n\nToday is "))
        XCTAssertFalse(sent.contains("DEFAULT"))

        // Kept on disk, and by the conversation that continues this one.
        f.store.flush()
        XCTAssertEqual(ChatStore(url: f.url, settings: f.settings)[f.id]?.systemPrompt, "OWN")
        f.ollama.say("summary")
        await f.engine.continueInNewConversation(from: f.id)
        XCTAssertEqual(f.store.selected.summary, "summary")
        XCTAssertEqual(f.store.selected.systemPrompt, "OWN")

        // Blank means the default.
        f.store.update(f.id) { $0.systemPrompt = " \n" }
        XCTAssertTrue(f.engine.history(of: f.store.selected)[0].content.hasPrefix("DEFAULT"))

        // A new conversation starts with the default, also when it reuses the empty one.
        f.store.newConversation()
        XCTAssertNil(f.store.selected.systemPrompt)
        f.store.update(f.id) { $0.systemPrompt = "OWN" }
        f.store.newConversation()
        XCTAssertNil(f.store.selected.systemPrompt)
    }

    func testStoppingBeforeTheFirstReplyClearsTheLoadingState() async throws {
        let f = Fixture()
        f.ollama.add(.init(chunks: [], hangs: true))
        f.engine.send("q", in: f.id)
        try await eventually("request") { f.ollama.chatRequests.count == 1 }
        XCTAssertEqual(f.models.status(of: "test-model"), .loading)
        f.engine.stop(f.id)
        XCTAssertEqual(f.models.status(of: "test-model"), .idle)

        // Stopped before the request even left.
        f.engine.send("again", in: f.id)
        f.engine.stop(f.id)
        XCTAssertEqual(f.models.status(of: "test-model"), .idle)
    }

    func testCancelledSummaryClearsTheLoadingState() async throws {
        let f = Fixture()
        f.ollama.say("a")
        await run(f, "q")
        await f.models.unload("test-model")
        f.ollama.add(.init(chunks: [], hangs: true))
        let id = f.id
        let summary = Task { await f.engine.continueInNewConversation(from: id) }
        try await eventually("request") { f.ollama.chatRequests.count == 2 }
        XCTAssertEqual(f.models.status(of: "test-model"), .loading)
        f.engine.stop(id)
        await summary.value
        XCTAssertEqual(f.models.status(of: "test-model"), .idle)
    }

    func testAWarmUpInProgressStaysLoading() async throws {
        let f = Fixture()
        f.ollama.delay = .milliseconds(200)
        f.ollama.add(.init(chunks: [], hangs: true))
        let warmUp = Task { await f.models.warmUp("test-model", contextSize: 8192) }
        try await eventually("warm-up") { f.models.status(of: "test-model") == .loading }
        f.engine.send("q", in: f.id)
        f.engine.stop(f.id)
        XCTAssertEqual(f.models.status(of: "test-model"), .loading)
        await warmUp.value
        XCTAssertEqual(f.models.status(of: "test-model"), .loaded)
    }

    func testRetryDoesNotRepeatTheQuestionOrTheTools() async {
        let f = Fixture()
        f.ollama.ask("look")
        f.ollama.add(.init(chunks: [FakeOllama.line(content: "half"), Data("{\"error\":\"boom\"}\n".utf8)]))
        await run(f, "q")
        XCTAssertEqual(f.engine.failures[f.id], .server("boom"))
        XCTAssertEqual(f.messages.last?.state, .failed)

        f.ollama.say("whole")
        XCTAssertTrue(f.engine.retry(f.id))
        await f.engine.waitUntilIdle(f.id)
        XCTAssertNil(f.engine.failures[f.id])
        XCTAssertEqual(f.messages.map(\.role), [.user, .assistant, .tool, .assistant])
        XCTAssertEqual(f.messages.last?.content, "whole")
        XCTAssertEqual(f.tools.calls.count, 1)
        XCTAssertFalse(f.engine.retry(f.id))
    }

    func testRetryAfterOllamaWasOff() async {
        let f = Fixture()
        f.ollama.isDown = true
        await run(f, "hello")
        f.ollama.isDown = false
        f.ollama.say("hi")
        XCTAssertTrue(f.engine.retry(f.id))
        await f.engine.waitUntilIdle(f.id)
        XCTAssertEqual(f.messages.map(\.content), ["hello", "hi"])
    }

    func testLongToolResultsAreCut() {
        let cut = ToolResultLimit.apply(String(repeating: "a", count: 20_000))
        XCTAssertLessThan(cut.count, 12_100)
        XCTAssertNotEqual(cut.last, "a")
    }
}
