import XCTest
@testable import PapericoCore

private final class ChemistryModelProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let content: String
        switch request.url!.host! {
        case "recommend.test":
            content = #"{"decision":"recommend","reasons":["图注含结构"],"blockIds":["b1","invented"],"suggestedPages":[1,999,0]}"#
        case "relations.test":
            content = #"{"relations":[{"fromPaperId":"p1","toPaperId":"p2","explanation":"明确方法应用","fromBlockIds":["b1","fake"],"toBlockIds":["b2"]},{"fromPaperId":"p1","toPaperId":"missing","explanation":"无端点","fromBlockIds":["b1"],"toBlockIds":["b2"]}]}"#
        default:
            content = #"{"experiments":[{"id":"e1","title":"计算评测","kind":"computational","description":"RMSE","conditions":{"模型":"PNA"},"outcomes":{"RMSE":"0.4"},"blockIds":["b1","fake"],"moleculeIds":["m1","invented"],"reaction":"must be discarded"},{"id":"e2","title":"无依据记录","kind":"chemical","description":"bad","conditions":{},"outcomes":{},"blockIds":["fake"],"moleculeIds":[],"reaction":null}]}"#
        }
        let body = try! JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": content]]]])
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class ChemistryWorkflowTests: XCTestCase {
    private func block(_ id: String, page: Int = 0) -> Block {
        Block(id: id, order: 0, kind: "figure", pageIdx: page, bbox: nil, sectionTitle: "Results",
              textOriginal: "PNA model benchmark RMSE 0.4", textZh: "", oneLiner: "", keywords: [], roleInNarrative: "",
              imagePath: "", captionOriginal: "Representative molecule structures", captionZh: "", figureType: "",
              coreTakeaways: [], dataReadingNotes: "", tableHtml: "", latex: "", plainExplanation: "", entityRefs: [])
    }
    private func source() -> SourceDocument {
        SourceDocument(id: "main-p1", paperId: "p1", role: .main, originalFileName: "a.pdf", relativePath: "pdfs/p1.pdf", contentHash: "hash", revision: "hash", createdAt: "now")
    }
    private func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ChemistryModelProtocol.self]
        return URLSession(configuration: config)
    }
    private func config(_ host: String) -> AnalysisEngine.LLMConfig {
        .init(baseURL: "https://\(host)/v1", apiKey: "test-only", model: "fixture-model", streaming: false)
    }
    func testAccountIdentityIsStableAndNeverContainsCredential() {
        let a = ChemClient.Configuration(token: "fixture-credential-a")
        let b = ChemClient.Configuration(token: "fixture-credential-b")
        XCTAssertEqual(a.accountIdentity, ChemClient.Configuration(token: "fixture-credential-a").accountIdentity)
        XCTAssertNotEqual(a.accountIdentity, b.accountIdentity)
        XCTAssertFalse(a.accountIdentity.contains(a.token))
    }

    func testPageRangesAreNormalizedAndInvalidRangesNeverExpand() throws {
        XCTAssertEqual(try ChemistryPageSelection.parse("3,1-2,2，5", pageCount: 8), [0,1,2,4])
        for invalid in ["0", "-1", "4-2", "2-99", "1,", "1--2", "abc"] {
            XCTAssertThrowsError(try ChemistryPageSelection.parse(invalid, pageCount: 8), invalid)
        }
    }
    func testRecommendationRejectsInventedReferencesAndPages() async throws {
        let result = try await ChemistryAnalysis.recommendation(document: source(), blocks: [block("b1")], title: "test", config: config("recommend.test"), session: session())
        XCTAssertEqual(result.blockIds, ["b1"])
        XCTAssertEqual(result.suggestedPages, [0])
        XCTAssertEqual(result.model, "fixture-model")
    }
    func testComputationalExperimentsCannotBecomeReactionsOrUseInventedLinks() async throws {
        let molecule = MoleculeOccurrence(id: "m1", documentId: "main-p1", documentRevision: "hash", providerJobId: "j", providerMoleculeId: nil,
            label: "1a", smilesExpanded: "CCO", smilesUnexpanded: "", molBlock: "", evidenceId: "ev")
        let result = try await ChemistryAnalysis.experiments(document: source(), blocks: [block("b1")], molecules: [molecule], config: config("experiments.test"), session: session())
        XCTAssertEqual(result.experiments.count, 1)
        XCTAssertEqual(result.experiments.first?.blockIds, ["b1"])
        XCTAssertEqual(result.experiments.first?.moleculeIds, ["m1"])
        XCTAssertNil(result.experiments.first?.reaction)
        XCTAssertEqual(result.experiments.first?.reviewState, .unreviewed)
    }
    func testUpstreamRelationsRequireBothRealEndpointsAndEvidence() async throws {
        let p1 = PaperDetail(paper: .empty(id: "p1"), blocks: [block("b1")], entities: [])
        let p2 = PaperDetail(paper: .empty(id: "p2"), blocks: [block("b2")], entities: [])
        let result = try await ChemistryAnalysis.relations(paper: p1, candidates: [p2], config: config("relations.test"), session: session())
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.fromBlockIds, ["b1"])
        XCTAssertEqual(result.first?.toBlockIds, ["b2"])
        XCTAssertTrue(result.first?.inferred ?? false)
        XCTAssertNotEqual(PaperLibrary.relationId("p1", "p2", kind: .upstream), PaperLibrary.relationId("p2", "p1", kind: .upstream))
        XCTAssertEqual(PaperLibrary.relationId("p1", "p2", kind: .molecule), PaperLibrary.relationId("p2", "p1", kind: .molecule))
    }
    func testInterruptedCreationCannotBeAutomaticallyResubmitted() throws {
        let consent = ChemistryConsent(id: "c", scope: .init(documentId: "d", documentRevision: "r", payloadHash: "h", originalPages: [7], serviceOrigin: "https://mineru.net", credentialRevision: "a"), enrichExperiments: true, confirmedAt: "now")
        var job = ChemistryJob(id: "j", paperId: "p1", consent: consent, state: .creating, createdAt: "now", updatedAt: "now")
        XCTAssertFalse(job.recoveredAfterInterruption().canResume)
        XCTAssertEqual(job.recoveredAfterInterruption().state, .submissionUnknown)
        job.taskId = "remote-original"
        XCTAssertEqual(job.recoveredAfterInterruption().taskId, "remote-original")
        XCTAssertTrue(job.recoveredAfterInterruption().canResume)
        job.state = .stopped
        XCTAssertTrue(job.canResume)
        job.state = .failed
        job.remoteTerminalFailure = true
        XCTAssertFalse(job.canResume)
    }
    func testAssociationsRequireRealMoleculesAndOnlyAffectedExperimentsBecomeStale() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = PaperLibrary(root: root); try await library.load()
        let paper = try await library.importPDF(fileData: Data("%PDF-1.7 associations".utf8), fileName: "a.pdf", projectId: nil)
        let sources = try await library.sourceDocuments(paperId: paper.id)
        let doc = try XCTUnwrap(sources.first)
        let evidence = SourceEvidence(id: "ev", paperId: paper.id, documentId: doc.id, documentRevision: doc.revision,
            region: try EvidenceRegion(pageIndex: 0), quote: "", quoteHash: "")
        let molecule = MoleculeOccurrence(id: "m", documentId: doc.id, documentRevision: doc.revision,
            providerJobId: "j", providerMoleculeId: nil, label: "A1", smilesExpanded: "CCO", smilesUnexpanded: "", molBlock: "", evidenceId: "ev")
        var revision = ChemistryRevision(id: "r1", documentId: doc.id, documentRevision: doc.revision, providerJobId: "j",
            molecules: [molecule], reactions: [], experiments: [], evidence: [evidence], createdAt: "now")
        try await library.saveChemistryRevision(revision, rawData: Data("{}".utf8), paperId: paper.id)
        let linked = PaperExperiment(id: "e1", title: "linked", kind: .computational, description: "", conditions: [:], outcomes: [:], blockIds: ["b"], moleculeIds: [], reviewState: .accepted)
        var other = linked; other.id = "e2"
        try await library.saveExperimentAnalysis(.init(documentId: doc.id, documentRevision: doc.revision, model: "fixture", experiments: [linked, other], createdAt: "now"), paperId: paper.id)
        do {
            try await library.setExperimentMolecules(paperId: paper.id, documentId: doc.id, experimentId: "e1", moleculeIds: ["invented"])
            XCTFail("Invented associations must not be published")
        } catch {}
        try await library.setExperimentMolecules(paperId: paper.id, documentId: doc.id, experimentId: "e1", moleculeIds: ["m"])
        let search = try await library.readingIndex(paper.id)
        XCTAssertEqual(search.molecules.first?.document, doc.id)
        XCTAssertTrue(search.matches(paper, query: "a.pdf A1 linked"))
        XCTAssertFalse(search.matches(paper, query: "a.pdf unlisted"))
        revision.id = "r2"; revision.molecules = []; revision.evidence = []
        try await library.saveChemistryRevision(revision, rawData: Data("{}".utf8), paperId: paper.id)
        let analysis = try await library.experimentAnalysis(paperId: paper.id, documentId: doc.id)
        let updatedSearch = try await library.readingIndex(paper.id)
        XCTAssertFalse(updatedSearch.matches(paper, query: "CCO"))
        XCTAssertTrue(updatedSearch.matches(paper, query: "linked"))
        XCTAssertEqual(analysis?.experiments.first { $0.id == "e1" }?.reviewState, .stale)
        XCTAssertEqual(analysis?.experiments.first { $0.id == "e2" }?.reviewState, .accepted)
    }

    func testJournalPreservesConsentAndTaskIdentityAcrossLibraryReload() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = PaperLibrary(root: root); try await library.load()
        let paper = try await library.importPDF(fileData: Data("%PDF-1.7 test".utf8), fileName: "a.pdf", projectId: nil)
        let documents = try await library.sourceDocuments(paperId: paper.id)
        let source = try XCTUnwrap(documents.first)
        let consent = ChemistryConsent(id: "consent", scope: .init(documentId: source.id, documentRevision: source.revision, payloadHash: "payload", originalPages: [7], serviceOrigin: "https://mineru.net", credentialRevision: "account-1", taskType: .molecule, cropBounds: [0.1,0.1,0.3,0.4]), enrichExperiments: false, confirmedAt: "now")
        let job = ChemistryJob(id: "journal", paperId: paper.id, consent: consent, taskId: "remote-original", state: .running, createdAt: "now", updatedAt: "now")
        try await library.saveChemistryJob(job)
        let reopened = PaperLibrary(root: root); try await reopened.load()
        let loaded = try await reopened.chemistryJobs(paperId: paper.id)
        XCTAssertEqual(loaded.first?.taskId, "remote-original")
        XCTAssertEqual(loaded.first?.consent.scope, consent.scope)
        XCTAssertFalse(try XCTUnwrap(loaded.first).consent.enrichExperiments)
    }
    func testReviewedRelationsSurviveReloadAndTrashIsExcluded() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = PaperLibrary(root: root); try await library.load()
        let a = try await library.importPDF(fileData: Data("%PDF-1.7 a".utf8), fileName: "a.pdf", projectId: nil)
        let b = try await library.importPDF(fileData: Data("%PDF-1.7 b".utf8), fileName: "b.pdf", projectId: nil)
        let relation = LiteratureRelation(id: "edge", fromPaperId: a.id, toPaperId: b.id, kind: .upstream, explanation: "fixture", fromBlockIds: [], toBlockIds: [], inferred: true, reviewState: .rejected)
        XCTAssertEqual(relation.counterpart(of: a.id), b.id)
        XCTAssertEqual(relation.counterpart(of: b.id), a.id)
        XCTAssertNil(relation.counterpart(of: "another"))
        try await library.saveLiteratureRelations([relation])
        let reopened = PaperLibrary(root: root); try await reopened.load()
        let loaded = try await reopened.literatureRelations()
        XCTAssertEqual(loaded.first?.reviewState, .rejected)
        try await reopened.deletePaper(id: b.id)
        let filtered = try await reopened.literatureRelations()
        XCTAssertTrue(filtered.isEmpty)
    }
}

extension ChemistryWorkflowTests {
    func testReaderLinksUseDistinctMentionsAndOverlappingFiguresOnly() throws {
        let doc = source()
        var first = block("mention")
        first.textOriginal = "A1 and P1"
        var other = block("not-a-match")
        other.textOriginal = "A12, XA1, CHEMBL12345."
        other.bbox = [0, 0, 190, 190]
        var figure = block("structure")
        figure.bbox = [300, 200, 740, 670]
        let origin = SourceEvidence(id: "origin", paperId: doc.paperId, documentId: doc.id, documentRevision: doc.revision,
            region: try EvidenceRegion(pageIndex: 0, bounds: [0.32, 0.24, 0.5, 0.4]), quote: "", quoteHash: "")
        let molecule = MoleculeOccurrence(id: "m", documentId: doc.id, documentRevision: doc.revision, providerJobId: "job",
            providerMoleculeId: nil, label: "A1", smilesExpanded: "", smilesUnexpanded: "", molBlock: "", svg: nil,
            evidenceId: origin.id, entityId: nil, entityRevision: nil)
        var revision = ChemistryRevision(id: "rev", documentId: doc.id, documentRevision: doc.revision, providerJobId: "job",
            molecules: [molecule], reactions: [], experiments: [], evidence: [origin], createdAt: "now")
        func records() -> [ReaderEvidence] {
            ReaderEvidence.project(blocks: [first, other, figure], source: doc, revision: revision, analysis: nil)
        }
        XCTAssertEqual(records().first?.blocks, ["mention", "structure"])
        revision.evidence[0].region = try EvidenceRegion(pageIndex: 0)
        XCTAssertEqual(records().first?.blocks, ["mention"])
        revision.molecules[0].reviewState = .rejected
        XCTAssertTrue(records().isEmpty)
    }

    func testReaderExperimentsPreserveOrderAndDontAttachSupplementToBody() {
        var doc = source()
        let record = PaperExperiment(id: "one", title: "Example", kind: .computational, description: "",
            conditions: [:], outcomes: [:], blockIds: ["b", "a", "a", "unknown"], moleculeIds: [], reviewState: .unreviewed)
        var analysis = PaperExperimentAnalysis(documentId: doc.id, documentRevision: doc.revision, model: "",
            experiments: [record], createdAt: "")
        func records() -> [ReaderEvidence] {
            ReaderEvidence.project(blocks: [block("a"), block("b")], source: doc, revision: nil, analysis: analysis)
        }
        XCTAssertEqual(records().first?.blocks, ["a", "b"])
        doc.role = .supplement
        XCTAssertEqual(records().first?.blocks, [])
        analysis.documentRevision = "stale"
        XCTAssertTrue(records().isEmpty)
    }
}
