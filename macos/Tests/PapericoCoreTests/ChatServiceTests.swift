import Foundation
import XCTest
@testable import PapericoCore

private final class ChatNoteMockProtocol: URLProtocol {
    static let lock = NSLock()
    static var mode = "plain"

    static func setMode(_ value: String) {
        lock.lock(); defer { lock.unlock() }
        mode = value
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let mode = Self.mode
        let host = request.url?.host ?? ""
        Self.lock.unlock()

        if host == "timeout.test" {
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }
        if host == "server500.test" {
            respond(status: 500, data: Data(#"{"error":{"message":"backend busy"}}"#.utf8))
            return
        }
        if host == "reject400.test" {
            respond(status: 400, data: Data(#"{"error":{"message":"tools unsupported"}}"#.utf8))
            return
        }
        if host == "emptyargs.test" {
            let payload: [String: Any] = [
                "choices": [[
                    "message": [
                        "role": "assistant",
                        "tool_calls": [[
                            "id": "call_1",
                            "type": "function",
                            "function": ["name": "paperico_capability_probe", "arguments": ""]
                        ]]
                    ],
                    "finish_reason": "tool_calls"
                ]]
            ]
            respond(status: 200, data: try! JSONSerialization.data(withJSONObject: payload))
            return
        }

        if mode == "truncated" {
            let partial = "## 核心结论\n\n这是一段足够长的被截断笔记草稿，包含关键方法 [[MethodA]] 与实验条件说明，确保超过五十个字符的阈值。"
            let sse = "data: " + AnalysisEngine.jsonString(["choices": [["delta": ["content": partial]]]]) + "\n\n"
                + "data: " + AnalysisEngine.jsonString(["choices": [["delta": [:], "finish_reason": "length"]]]) + "\n\n"
                + "data: [DONE]\n\n"
            respond(status: 200, data: Data(sse.utf8), type: "text/event-stream")
            return
        }
        if mode == "continue" {
            let cont = "\n\n## 个人笔记\n\n- 后续需补测不同配体组合。"
            let sse = "data: " + AnalysisEngine.jsonString(["choices": [["delta": ["content": cont]]]]) + "\n\n"
                + "data: " + AnalysisEngine.jsonString(["choices": [["delta": [:], "finish_reason": "stop"]]]) + "\n\n"
                + "data: [DONE]\n\n"
            respond(status: 200, data: Data(sse.utf8), type: "text/event-stream")
            return
        }
        let bodyText = "## 核心结论\n\n本研究提出高效反应预测方法。\n\n## 实验细节\n\n收率为 92%。"
        let sse = "data: " + AnalysisEngine.jsonString(["choices": [["delta": ["content": bodyText]]]]) + "\n\n"
            + "data: " + AnalysisEngine.jsonString(["choices": [["delta": [:], "finish_reason": "stop"]]]) + "\n\n"
            + "data: [DONE]\n\n"
        respond(status: 200, data: Data(sse.utf8), type: "text/event-stream")
    }

    private func respond(status: Int, data: Data, type: String = "application/json") {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": type])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class ChatServiceTests: XCTestCase {
    func testTitleDecoderHandlesSplitTagsAndPreservesOrdinaryAnswers() {
        let wire = "\n<paperico-title> 活性悬崖 机制 </paperico-title>\n\n证据 [b001]"
        var decoder = ChatTitleDecoder(enabled: true)
        var answer = "", title: String?
        for character in wire {
            let decoded = decoder.append(String(character))
            title = decoded.title ?? title; answer += decoded.content
        }
        answer += decoder.finish()
        XCTAssertEqual(title, "活性悬崖 机制")
        XCTAssertEqual(answer.trimmingCharacters(in: .whitespacesAndNewlines), "证据 [b001]")

        for text in ["普通回答", "<p>回答</p>", "\n回答 **保留格式**"] {
            var fallback = ChatTitleDecoder(enabled: true)
            let result = fallback.append(text)
            XCTAssertNil(result.title)
            XCTAssertEqual(result.content + fallback.finish(), text)
        }
        for partial in ["<paperico-title>未完成", "\n<paperico-ti"] {
            var interrupted = ChatTitleDecoder(enabled: true)
            XCTAssertEqual(interrupted.append(partial).content, "")
            XCTAssertEqual(interrupted.finish(), "")
        }
        var existing = ChatTitleDecoder(enabled: false)
        XCTAssertEqual(existing.append(wire).content, wire)
    }

    @MainActor
    func testTitleGeneratedAlongsideAnswerIsPersistedAndOnlyRequestedForFirstTurn() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = PaperLibrary(root: root)
        try await library.load()
        let paper = try await library.importPDF(fileData: Data("%PDF-1.7\ntest".utf8), fileName: "test.pdf", projectId: nil)
        let config = AnalysisEngine.LLMConfig(baseURL: "https://example.invalid", apiKey: "test", model: "fixture", reasoningEffort: nil)
        let first = ChatService.send(paperId: paper.id, content: "解释研究", sessionId: nil, attachedContext: nil,
                                     library: library, llm: config, response: { messages, _ in
            XCTAssertTrue((messages.first?["content"] as? String)?.contains("<paperico-title>") == true)
            return AsyncThrowingStream {
                $0.yield("<paperico-ti"); $0.yield("tle>模型机制</paperico-title>\n正文回答"); $0.finish()
            }
        })
        var sessionId: String?, title: String?, answer = ""
        for try await event in first {
            sessionId = event.sessionId ?? sessionId; title = event.sessionTitle ?? title
            answer += event.content ?? ""
        }
        let id = try XCTUnwrap(sessionId)
        XCTAssertEqual(title, "模型机制"); XCTAssertEqual(answer, "正文回答")
        let saved = try await library.chatSession(paperId: paper.id, sessionId: id)
        XCTAssertEqual(saved?.title, "模型机制")
        XCTAssertEqual(saved?.messages.last?.content, "正文回答")
        let next = ChatService.send(paperId: paper.id, content: "追问", sessionId: id, attachedContext: nil,
                                    library: library, llm: config, response: { messages, _ in
            XCTAssertFalse((messages.first?["content"] as? String)?.contains("<paperico-title>") == true)
            return AsyncThrowingStream { $0.yield("后续回答"); $0.finish() }
        })
        for try await _ in next {}
        let continued = try await library.chatSession(paperId: paper.id, sessionId: id)
        XCTAssertEqual(continued?.title, "模型机制")
        XCTAssertEqual(continued?.messages.count, 4)
    }

    @MainActor
    func testStoppingStreamPersistsPartialAnswerAndReturnsCanonicalSession() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = PaperLibrary(root: root)
        try await library.load()
        let paper = try await library.importPDF(fileData: Data("%PDF-1.7\ntest".utf8), fileName: "test.pdf", projectId: nil)
        let config = AnalysisEngine.LLMConfig(baseURL: "https://example.invalid", apiKey: "test", model: "fixture", reasoningEffort: nil)
        var generation: Task<Void, Never>?
        var sessionId: String?
        var received = ""
        let stream = ChatService.send(paperId: paper.id, content: "解释研究", sessionId: nil, attachedContext: nil,
                                      library: library, llm: config, response: { _, _ in
            AsyncThrowingStream { continuation in
                let producer = Task {
                    continuation.yield("<paperico-title>研究问题</paperico-title>已生成的部分")
                    do { try await Task.sleep(for: .seconds(20)); continuation.yield("不应继续"); continuation.finish() }
                    catch { continuation.finish(throwing: error) }
                }
                continuation.onTermination = { _ in producer.cancel() }
            }
        }, onTask: { generation = $0 })
        do {
            for try await event in stream {
                if let id = event.sessionId { sessionId = id }
                if let text = event.content { received += text; generation?.cancel() }
            }
            XCTFail("Stopped generation must finish with cancellation")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(received, "已生成的部分")
        let id = try XCTUnwrap(sessionId)
        let saved = try await library.chatSession(paperId: paper.id, sessionId: id)
        XCTAssertEqual(saved?.messages.map(\.role), ["user", "assistant"])
        XCTAssertEqual(saved?.messages.last?.content, "已生成的部分")
        XCTAssertEqual(saved?.messages.last?.generationState, "stopped")
        XCTAssertEqual(saved?.title, "研究问题")
    }

    @MainActor
    func testCompletedStreamPersistsOnceAndMissingConfigRetainsQuestion() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = PaperLibrary(root: root)
        try await library.load()
        let paper = try await library.importPDF(fileData: Data("%PDF-1.7\ntest".utf8), fileName: "test.pdf", projectId: nil)
        let config = AnalysisEngine.LLMConfig(baseURL: "https://example.invalid", apiKey: "test", model: "fixture", reasoningEffort: nil)
        let complete = ChatService.send(paperId: paper.id, content: "问题", sessionId: nil, attachedContext: nil,
                                       library: library, llm: config, response: { _, _ in
            AsyncThrowingStream { $0.yield("回答"); $0.finish() }
        })
        var sessionId: String?
        for try await event in complete { sessionId = event.sessionId ?? sessionId }
        let id = try XCTUnwrap(sessionId)
        let saved = try await library.chatSession(paperId: paper.id, sessionId: id)
        XCTAssertEqual(saved?.messages.count, 2)
        XCTAssertNil(saved?.messages.last?.generationState)

        let missing = AnalysisEngine.LLMConfig(baseURL: "", apiKey: "", model: "", reasoningEffort: nil)
        let failure = ChatService.send(paperId: paper.id, content: "保留此问题", sessionId: id, attachedContext: nil,
                                      library: library, llm: missing, response: { _, _ in
            XCTFail("Unconfigured service must never call a model"); return AsyncThrowingStream { $0.finish() }
        })
        do { for try await _ in failure {}; XCTFail("Missing configuration must fail") }
        catch { XCTAssertEqual((error as? PipelineError)?.errorCode, .llmNotConfigured) }
        let retained = try await library.chatSession(paperId: paper.id, sessionId: id)
        XCTAssertEqual(retained?.messages.last?.content, "保留此问题")
        XCTAssertEqual(retained?.messages.last?.role, "user")
    }

    private func mockSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [ChatNoteMockProtocol.self]
        return URLSession(configuration: cfg)
    }

    @MainActor
    func testSynthesizeNotePrependsFrontmatterWithoutOverwritingBody() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = PaperLibrary(root: root)
        try await library.load()
        let paper = try await library.importPDF(
            fileData: Data("%PDF-1.7\ntest".utf8),
            fileName: "test.pdf",
            projectId: nil,
            metadata: .init(title: #"Title with "Quotes""#)
        )
        let messageId = PaperLibrary.newId()
        let session = ChatSession(
            id: PaperLibrary.newId(),
            paperId: paper.id,
            title: "测试会话",
            messages: [ChatMessage(id: messageId, sessionId: "s", role: "assistant", content: "模型结论 [b001]", attachedContext: nil, citedBlockIds: nil, createdAt: PaperLibrary.now())],
            createdAt: PaperLibrary.now()
        )
        try await library.saveChatSession(paperId: paper.id, session: session)

        ChatNoteMockProtocol.setMode("plain")
        let llm = AnalysisEngine.LLMConfig(baseURL: "https://note.test/v1", apiKey: "k", model: "m", reasoningEffort: "high", streaming: true)
        let note = try await ChatService.synthesizeNote(paperId: paper.id, title: "实验笔记", messageIds: [messageId], library: library, llm: llm, session: mockSession())
        XCTAssertTrue(note.markdownContent.hasPrefix("---\n"))
        XCTAssertTrue(note.markdownContent.contains(#"title: "Title with \"Quotes\"""#))
        XCTAssertTrue(note.markdownContent.contains("## 核心结论"))
        XCTAssertTrue(note.markdownContent.contains("收率为 92%。"))
        XCTAssertNil(note.isTruncated)
    }

    @MainActor
    func testSynthesizeNotePersistsTruncatedDraftAndContinueNoteCompletes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = PaperLibrary(root: root)
        try await library.load()
        let paper = try await library.importPDF(fileData: Data("%PDF-1.7\ntest".utf8), fileName: "test.pdf", projectId: nil)
        let messageId = PaperLibrary.newId()
        let chatSession = ChatSession(
            id: PaperLibrary.newId(),
            paperId: paper.id,
            title: "长笔记",
            messages: [ChatMessage(id: messageId, sessionId: "s", role: "assistant", content: "完整分析", attachedContext: nil, citedBlockIds: nil, createdAt: PaperLibrary.now())],
            createdAt: PaperLibrary.now()
        )
        try await library.saveChatSession(paperId: paper.id, session: chatSession)

        ChatNoteMockProtocol.setMode("truncated")
        let llm = AnalysisEngine.LLMConfig(baseURL: "https://note.test/v1", apiKey: "k", model: "m", reasoningEffort: "high", streaming: true)
        let draft = try await ChatService.synthesizeNote(paperId: paper.id, title: "合成草稿", messageIds: [messageId], library: library, llm: llm, session: mockSession())
        XCTAssertEqual(draft.isTruncated, true)
        XCTAssertEqual(draft.title, "合成草稿（未完成）")
        XCTAssertTrue(draft.markdownContent.hasPrefix("---\n"))
        XCTAssertTrue(draft.markdownContent.contains("[[MethodA]]"))
        let storedDrafts = try await library.notes(paperId: paper.id)
        XCTAssertEqual(storedDrafts.count, 1)
        XCTAssertEqual(storedDrafts.first?.isTruncated, true)

        ChatNoteMockProtocol.setMode("continue")
        let completed = try await ChatService.continueNote(paperId: paper.id, note: draft, library: library, llm: llm, session: mockSession())
        XCTAssertNil(completed.isTruncated)
        XCTAssertEqual(completed.title, "合成草稿")
        XCTAssertTrue(completed.markdownContent.contains("[[MethodA]]"))
        XCTAssertTrue(completed.markdownContent.contains("## 个人笔记"))
        let storedAfter = try await library.notes(paperId: paper.id)
        XCTAssertEqual(storedAfter.count, 1)
        XCTAssertNil(storedAfter.first?.isTruncated)
    }

    func testProbeToolsDistinguishesTransientFailuresFromExplicitRejection() async {
        let session = mockSession()
        let emptyArgs = await LLMProbe.probeTools(base: "https://emptyargs.test/v1", apiKey: "k", model: "m", session: session)
        let server500 = await LLMProbe.probeTools(base: "https://server500.test/v1", apiKey: "k", model: "m", session: session)
        let timedOut = await LLMProbe.probeTools(base: "https://timeout.test/v1", apiKey: "k", model: "m", session: session)
        let rejected = await LLMProbe.probeTools(base: "https://reject400.test/v1", apiKey: "k", model: "m", session: session)
        XCTAssertEqual(emptyArgs, true)
        XCTAssertNil(server500)
        XCTAssertNil(timedOut)
        XCTAssertEqual(rejected, false)
    }

    @MainActor
    func testChatServiceSendProbesToolsAtRuntimeWhenNil() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = PaperLibrary(root: root)
        try await library.load()
        let paper = try await library.importPDF(fileData: Data("%PDF-1.7\ntest".utf8), fileName: "test.pdf", projectId: nil)
        let llm = AnalysisEngine.LLMConfig(baseURL: "https://emptyargs.test/v1", apiKey: "k", model: "m", reasoningEffort: nil, supportsTools: nil)
        var agentCalled = false
        var answer = ""
        for try await event in ChatService.send(
            paperId: paper.id,
            content: "跨文献检索测试",
            sessionId: nil,
            attachedContext: nil,
            library: library,
            llm: llm,
            allowLibraryContext: true,
            agentResponse: { _, tools, _ in
                agentCalled = true
                XCTAssertFalse(tools.isEmpty)
                return AsyncThrowingStream {
                    $0.yield(.content("工具代理回答"))
                    $0.yield(.finishReason("stop"))
                    $0.finish()
                }
            },
            probeTools: { _ in true }
        ) {
            answer += event.content ?? ""
        }
        XCTAssertTrue(agentCalled)
        XCTAssertEqual(answer, "工具代理回答")
    }

    @MainActor
    func testNoToolsFallbackRetrievesRawBlocksFromErrorSiblingPaper() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = PaperLibrary(root: root)
        try await library.load()

        let current = try await library.importPDF(fileData: Data("%PDF-1.7\ncurrent".utf8), fileName: "current.pdf", projectId: nil)
        let failedSibling = try await library.importPDF(
            fileData: Data("%PDF-1.7\nsibling".utf8),
            fileName: "sibling.pdf",
            projectId: nil,
            metadata: .init(title: "Unfinished Analysis Paper")
        )
        let siblingBlock = Block(
            id: PaperLibrary.blockId(paperId: failedSibling.id, order: 0),
            order: 0, kind: "paragraph", pageIdx: 0, bbox: nil, sectionTitle: "Results",
            textOriginal: "Buchwald-Hartwig coupling with BrettPhos ligand gave 94% yield in dioxane.",
            textZh: "", oneLiner: "", keywords: [], roleInNarrative: "",
            imagePath: "", captionOriginal: "", captionZh: "", figureType: "", coreTakeaways: [],
            dataReadingNotes: "", tableHtml: "", latex: "", plainExplanation: "", entityRefs: []
        )
        try await library.writeBlocks(paperId: failedSibling.id, blocks: [siblingBlock])
        try await library.setStatus(paperId: failedSibling.id, status: "error", errorMessage: "JSON parse failed", errorCode: "JSON_PARSE_FAILED")

        let llm = AnalysisEngine.LLMConfig(baseURL: "https://example.invalid", apiKey: "k", model: "m", reasoningEffort: nil, supportsTools: false)
        var sentPrompt = ""
        for try await _ in ChatService.send(
            paperId: current.id,
            content: "BrettPhos dioxane yield",
            sessionId: nil,
            attachedContext: nil,
            library: library,
            llm: llm,
            response: { messages, _ in
                sentPrompt = messages.first?["content"] as? String ?? ""
                return AsyncThrowingStream { $0.yield("依据 [s002] 收率为 94%。"); $0.finish() }
            },
            allowLibraryContext: true
        ) {}
        XCTAssertTrue(sentPrompt.contains("BrettPhos ligand gave 94% yield"))
        let saved = try await library.chatSessions(paperId: current.id).first
        let refs = saved?.messages.last?.sourceRefs ?? []
        XCTAssertTrue(refs.contains { $0.paperId == failedSibling.id && $0.blockId == siblingBlock.id })
    }

    @MainActor
    func testEmptyFailedAssistantTurnIsExcludedFromNextTurnHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = PaperLibrary(root: root)
        try await library.load()
        let paper = try await library.importPDF(fileData: Data("%PDF-1.7\nretry".utf8), fileName: "retry.pdf", projectId: nil)

        let existing = ChatSession(
            id: PaperLibrary.newId(), paperId: paper.id, title: "对话",
            messages: [
                ChatMessage(id: "u1", sessionId: "s", role: "user", content: "第一问", attachedContext: nil, citedBlockIds: nil, createdAt: PaperLibrary.now()),
                ChatMessage(id: "a1", sessionId: "s", role: "assistant", content: "", attachedContext: nil, citedBlockIds: nil, createdAt: PaperLibrary.now(), generationState: "failed")
            ],
            createdAt: PaperLibrary.now()
        )
        try await library.saveChatSession(paperId: paper.id, session: existing)

        var capturedMessages: [[String: Any]] = []
        let llm = AnalysisEngine.LLMConfig(baseURL: "https://example.invalid", apiKey: "k", model: "m", reasoningEffort: "low")
        for try await _ in ChatService.send(
            paperId: paper.id, content: "第二问", sessionId: existing.id, attachedContext: nil,
            library: library, llm: llm, response: { messages, _ in
                capturedMessages = messages
                return AsyncThrowingStream { $0.yield("正常回答"); $0.finish() }
            }
        ) {}
        let historyRoles = capturedMessages.dropFirst().map { $0["role"] as? String ?? "" }
        XCTAssertEqual(historyRoles, ["user", "user"])
    }
}
