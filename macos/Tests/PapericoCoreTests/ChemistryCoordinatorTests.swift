import Foundation
import XCTest
@testable import PapericoCore

@MainActor
private final class MockChemistrySettings: ChemistrySettingsProviding {
    var credentialsNeedAuthorization = false
    var chemistryCredentialConfigured = false
    var chemistryCredentialRevision = "rev-1"
    var llm: AnalysisEngine.LLMConfig

    init(llm: AnalysisEngine.LLMConfig) {
        self.llm = llm
    }

    func readSavedCredentials(allowInteraction: Bool) async {}
    func llmConfig(for role: LLMRole) -> AnalysisEngine.LLMConfig { llm }
    func chemistryClientConfig() -> ChemClient.Configuration {
        ChemClient.Configuration(baseURL: "https://chem-coordinator-test.local", token: "")
    }
}

private final class ChemCoordinatorURLProtocol: URLProtocol {
    static let lock = NSLock()
    static var callCount = 0

    static func reset() {
        lock.lock(); defer { lock.unlock() }
        callCount = 0
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "chem-coordinator-test.local"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.callCount += 1
        Self.lock.unlock()

        let json: String = """
        {
          "choices": [{
            "index": 0,
            "finish_reason": "stop",
            "message": {
              "role": "assistant",
              "content": "{\\"reactions\\":[{\\"title\\":\\"钯催化交叉偶联\\",\\"reactionType\\":\\"交叉偶联\\",\\"direction\\":\\"synthesis\\",\\"summary\\":\\"模型在文本催化筛选中报道了高收率偶联反应。\\",\\"participants\\":[{\\"moleculeId\\":null,\\"label\\":\\"Pd(OAc)2\\",\\"name\\":\\"Pd(OAc)2\\",\\"role\\":\\"catalyst\\",\\"stoichiometry\\":\\"5 mol%\\"}],\\"conditions\\":{\\"solvent\\":\\"THF\\"},\\"yieldText\\":\\"92%\\",\\"procedureSummary\\":\\"THF中反应\\",\\"blockIds\\":[\\"b123456-0001\\"]}],\\"moleculeEnrichments\\":[]}"
            }
          }]
        }
        """
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
final class ChemistryCoordinatorTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        ChemCoordinatorURLProtocol.reset()
        URLProtocol.registerClass(ChemCoordinatorURLProtocol.self)
    }

    override func tearDownWithError() throws {
        URLProtocol.unregisterClass(ChemCoordinatorURLProtocol.self)
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    func testEnrichLibrarySynthesizesReactionsForTextOnlyRecommendedPaperWithoutChemRevisions() async throws {
        let library = PaperLibrary(root: root)
        try await library.load()
        let paper = try await library.importPDF(fileData: Data("%PDF-1.7\nhte catalysis".utf8),
                                                fileName: "hte.pdf", projectId: nil)
        let docs = try await library.sourceDocuments(paperId: paper.id)
        let source = try XCTUnwrap(docs.first)
        let blockId = "b123456-0001"
        let block = Block(
            id: blockId, order: 0, kind: "table", pageIdx: 1, bbox: nil,
            sectionTitle: "Results and Experimental Catalysis",
            textOriginal: "Catalyst screening with Pd(OAc)2 (5 mol%) in THF gave 92% yield.",
            textZh: "在 THF 中使用 5 mol% Pd(OAc)2 获得 92% 产率。",
            oneLiner: "HTE 催化剂筛选表", keywords: ["Pd(OAc)2", "THF"],
            roleInNarrative: "实验结果", imagePath: "", captionOriginal: "Table 1. Catalysis screening in THF",
            captionZh: "表1 催化筛选", figureType: "", coreTakeaways: [],
            dataReadingNotes: "", tableHtml: "<table><tr><td>Pd(OAc)2</td><td>THF</td><td>92%</td></tr></table>",
            latex: "", plainExplanation: "", entityRefs: []
        )
        try await library.writeBlocks(paperId: paper.id, blocks: [block])
        try await library.setStatus(paperId: paper.id, status: "ready")

        let rec = ChemistryRecommendation(
            documentId: source.id,
            documentRevision: source.revision,
            decision: .recommend,
            reasons: ["Contains catalysis screening table"],
            blockIds: [blockId],
            suggestedPages: [1],
            model: "test-chem",
            createdAt: PaperLibrary.now()
        )
        try await library.saveChemistryRecommendation(rec, paperId: paper.id)

        let settings = MockChemistrySettings(
            llm: AnalysisEngine.LLMConfig(
                baseURL: "https://chem-coordinator-test.local/v1",
                apiKey: "test-key",
                model: "test-chem",
                reasoningEffort: "low",
                temperature: 0.2,
                maxTokens: 4096,
                streaming: false,
                supportsTools: nil
            )
        )
        let coordinator = ChemistryCoordinator(library: library, settings: settings)
        await coordinator.enrichLibrary(paperIds: [paper.id], includeMolecules: false, inferRelations: false)

        let analysis = try await library.reactionAnalysis(paperId: paper.id, documentId: source.id)
        XCTAssertNotNil(analysis)
        XCTAssertEqual(analysis?.reactions.count, 1)
        XCTAssertEqual(analysis?.reactions.first?.title, "钯催化交叉偶联")
        XCTAssertGreaterThanOrEqual(ChemCoordinatorURLProtocol.callCount, 1)
    }
}
