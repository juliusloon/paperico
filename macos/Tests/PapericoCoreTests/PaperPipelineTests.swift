import Foundation
import XCTest
@testable import PapericoCore

@MainActor
private final class MockPipelineSettings: PipelineSettingsProviding {
    var loading = false
    var readingCredentials = false
    var credentialsNeedAuthorization = false
    var llm: AnalysisEngine.LLMConfig
    var mineru: MinerUClient.Config

    init(
        llm: AnalysisEngine.LLMConfig = AnalysisEngine.LLMConfig(
            baseURL: "https://pipeline-test.local/v1",
            apiKey: "test-key",
            model: "test-model",
            reasoningEffort: "low",
            temperature: 0.3,
            maxTokens: 4096,
            streaming: false,
            supportsTools: nil
        ),
        mineru: MinerUClient.Config = MinerUClient.Config(
            mode: "cloud",
            baseUrl: "https://mineru.test/api/v4",
            localUrl: "http://127.0.0.1:7860",
            token: "mineru-token",
            options: MinerUDefaultOptions()
        )
    ) {
        self.llm = llm
        self.mineru = mineru
    }

    func readSavedCredentials(allowInteraction: Bool) async {}
    func llmConfig(for role: LLMRole) -> AnalysisEngine.LLMConfig { llm }
    func mineruClientConfig() -> MinerUClient.Config { mineru }
    func invalidateTools(for config: AnalysisEngine.LLMConfig) {}
}

private final class PipelineStubProtocol: URLProtocol {
    static let lock = NSLock()
    static var statusCode = 500
    static var body = #"{"error":{"message":"transient failure"}}"#
    static var requestCount = 0

    static func reset(statusCode: Int = 500, body: String = #"{"error":{"message":"transient failure"}}"#) {
        lock.lock(); defer { lock.unlock() }
        self.statusCode = statusCode
        self.body = body
        self.requestCount = 0
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.requestCount += 1
        let status = Self.statusCode
        let payload = Data(Self.body.utf8)
        Self.lock.unlock()

        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
final class PaperPipelineTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        PipelineStubProtocol.reset()
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    func testRecommendedRecoveryModeMatrix() {
        XCTAssertEqual(
            PaperPipeline.recommendedRecoveryMode(
                status: "error", errorCode: ErrorCode.jsonParseFailed.rawValue,
                hasContentList: true, hasBlocks: true, hasRawResponse: true
            ),
            .resumeLocalResponse
        )
        XCTAssertEqual(
            PaperPipeline.recommendedRecoveryMode(
                status: "error", errorCode: ErrorCode.llmCallFailed.rawValue,
                hasContentList: true, hasBlocks: true, hasRawResponse: false
            ),
            .resumeAnalysis
        )
        XCTAssertEqual(
            PaperPipeline.recommendedRecoveryMode(
                status: "error", errorCode: ErrorCode.interruptedByRestart.rawValue,
                hasContentList: true, hasBlocks: false, hasRawResponse: false
            ),
            .resumeAnalysis
        )
        XCTAssertEqual(
            PaperPipeline.recommendedRecoveryMode(
                status: "error", errorCode: ErrorCode.parseEmpty.rawValue,
                hasContentList: true, hasBlocks: false, hasRawResponse: false
            ),
            .reparse
        )
        XCTAssertEqual(
            PaperPipeline.recommendedRecoveryMode(
                status: "error", errorCode: ErrorCode.pdfMissing.rawValue,
                hasContentList: false, hasBlocks: false, hasRawResponse: false
            ),
            .reparse
        )
        XCTAssertEqual(
            PaperPipeline.recommendedRecoveryMode(
                status: "ready", errorCode: nil,
                hasContentList: false, hasBlocks: false, hasRawResponse: false
            ),
            .retranslate
        )
    }

    func testContinueAnalysisPreservesExistingSinglePassLogOnFailure() async throws {
        let library = PaperLibrary(root: root)
        try await library.load()
        let paper = try await library.importPDF(fileData: Data("%PDF-1.7\nresume test".utf8),
                                                fileName: "resume.pdf", projectId: nil)
        let block = Block(
            id: PaperLibrary.blockId(paperId: paper.id, order: 0), order: 0, kind: "paragraph",
            pageIdx: 0, bbox: nil, sectionTitle: "Intro", textOriginal: "Original catalyst paragraph.",
            textZh: "", oneLiner: "", keywords: [], roleInNarrative: "", imagePath: "",
            captionOriginal: "", captionZh: "", figureType: "", coreTakeaways: [],
            dataReadingNotes: "", tableHtml: "", latex: "", plainExplanation: "", entityRefs: []
        )
        try await library.writeBlocks(paperId: paper.id, blocks: [block])

        let inputPayload: [[String: Any]] = [[
            "id": block.id, "kind": block.kind, "text_original": block.textOriginal,
            "caption_original": block.captionOriginal, "latex": block.latex,
            "table_html": block.tableHtml, "section_title": block.sectionTitle
        ]]
        let savedCheckpoint: [String: Any] = [
            "mode": "bounded_batches",
            "state": "batch_failed",
            "input_fingerprint": AnalysisEngine.inputFingerprint(inputPayload),
            "completed_nodes_by_id": [
                block.id: [
                    "id": block.id,
                    "source_start": block.textOriginal,
                    "zh": "催化剂段落",
                    "note": "说明",
                    "role": "引入"
                ]
            ]
        ]
        try await library.writeAnalysisRaw(paperId: paper.id, name: "single_pass.json", data: savedCheckpoint)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PipelineStubProtocol.self]
        let session = URLSession(configuration: config)
        PipelineStubProtocol.reset(statusCode: 500, body: #"{"error":{"message":"server down"}}"#)

        let pipeline = PaperPipeline(library: library, settings: MockPipelineSettings(), session: session)
        pipeline.continueAnalysis(paperId: paper.id)

        let deadline = ContinuousClock.now + .seconds(5)
        while pipeline.isProcessing(paper.id) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertFalse(pipeline.isProcessing(paper.id))

        let logURL = await library.analysesDir(paper.id).appendingPathComponent("single_pass.json")
        let data = try Data(contentsOf: logURL)
        let after = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNotEqual(after["state"] as? String, "starting")
        let preserved = try XCTUnwrap(after["completed_nodes_by_id"] as? [String: Any])
        XCTAssertNotNil(preserved[block.id])
    }

    func testContinueAnalysisWithUnconfiguredLLMLeavesSavedCheckpointIntact() async throws {
        let library = PaperLibrary(root: root)
        try await library.load()
        let paper = try await library.importPDF(fileData: Data("%PDF-1.7\nunconfigured test".utf8),
                                                fileName: "unconfigured.pdf", projectId: nil)
        let block = Block(
            id: PaperLibrary.blockId(paperId: paper.id, order: 0), order: 0, kind: "paragraph",
            pageIdx: 0, bbox: nil, sectionTitle: "Intro", textOriginal: "Original catalyst paragraph.",
            textZh: "", oneLiner: "", keywords: [], roleInNarrative: "", imagePath: "",
            captionOriginal: "", captionZh: "", figureType: "", coreTakeaways: [],
            dataReadingNotes: "", tableHtml: "", latex: "", plainExplanation: "", entityRefs: []
        )
        try await library.writeBlocks(paperId: paper.id, blocks: [block])
        let savedCheckpoint: [String: Any] = [
            "mode": "bounded_batches",
            "state": "batch_failed",
            "completed_nodes_by_id": [block.id: ["zh": "译文"]]
        ]
        try await library.writeAnalysisRaw(paperId: paper.id, name: "single_pass.json", data: savedCheckpoint)

        let unconfigured = MockPipelineSettings(
            llm: AnalysisEngine.LLMConfig(
                baseURL: "", apiKey: "", model: "", reasoningEffort: nil,
                temperature: 0.3, maxTokens: 4096, streaming: false, supportsTools: nil
            )
        )
        let pipeline = PaperPipeline(library: library, settings: unconfigured)
        pipeline.continueAnalysis(paperId: paper.id)

        let deadline = ContinuousClock.now + .seconds(5)
        while pipeline.isProcessing(paper.id) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertFalse(pipeline.isProcessing(paper.id))

        let logURL = await library.analysesDir(paper.id).appendingPathComponent("single_pass.json")
        let data = try Data(contentsOf: logURL)
        let after = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(after["state"] as? String, "batch_failed")
        let preserved = try XCTUnwrap(after["completed_nodes_by_id"] as? [String: Any])
        XCTAssertNotNil(preserved[block.id])
    }

    func testRetranslateBlocksCancellationReleasesGateDeterministically() async throws {
        let library = PaperLibrary(root: root)
        try await library.load()
        let paper = try await library.importPDF(fileData: Data("%PDF-1.7\ngate test".utf8),
                                                fileName: "gate.pdf", projectId: nil)
        let block = Block(
            id: PaperLibrary.blockId(paperId: paper.id, order: 0), order: 0, kind: "paragraph",
            pageIdx: 0, bbox: nil, sectionTitle: "Intro", textOriginal: "Sample sentence.",
            textZh: "", oneLiner: "", keywords: [], roleInNarrative: "", imagePath: "",
            captionOriginal: "", captionZh: "", figureType: "", coreTakeaways: [],
            dataReadingNotes: "", tableHtml: "", latex: "", plainExplanation: "", entityRefs: []
        )

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PipelineStubProtocol.self]
        let session = URLSession(configuration: config)
        let pipeline = PaperPipeline(library: library, settings: MockPipelineSettings(), session: session)

        // Cancel several permits in a row (limit is 2) and ensure the next call still acquires without hanging.
        for _ in 0..<3 {
            let task = Task {
                try await pipeline.retranslateBlocks(
                    paperId: paper.id, title: "Title", targets: [block], contextBefore: nil, contextAfter: nil
                )
            }
            task.cancel()
            _ = try? await task.value
        }

        PipelineStubProtocol.reset(statusCode: 400, body: #"{"error":{"message":"bad request"}}"#)
        do {
            _ = try await pipeline.retranslateBlocks(
                paperId: paper.id, title: "Title", targets: [block], contextBefore: nil, contextAfter: nil
            )
            XCTFail("Expected HTTP 400 error after acquiring gate permit")
        } catch is CancellationError {
            XCTFail("Should have acquired permit and reached HTTP response")
        } catch {
            XCTAssertGreaterThanOrEqual(PipelineStubProtocol.requestCount, 1)
        }
    }
}
