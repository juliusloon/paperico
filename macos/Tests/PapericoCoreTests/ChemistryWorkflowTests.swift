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
        case "synthesis-aliases.test":
            content = #"{"moleculeEnrichments":[{"moleculeId":"m1","name":"Ethanol","role":"substrate","experimentalHandling":80,"blockIds":["b1"]}],"reactions":[{"title":"C-N 偶联","reactionType":"C-N","summary":"Test","participants":[{"moleculeId":"m1","label":"1a","name":"Ethanol","role":"substrate","stoichiometry":1},{"moleculeId":null,"label":"KOtBu","name":"Potassium tert-butoxide","role":"base"}],"conditions":{"温度":80,"配体":["JohnPhos","XPhos"],"备注":null},"yieldText":95,"blockIds":["b1"]}]}"#
        case "synthesis-hte.test":
            content = #"{"moleculeEnrichments":[],"reactions":[{"title":"Buchwald-Hartwig HTE 筛选","reactionType":"C-N 偶联","summary":"使用 BrettPhos 配体在甲苯中催化偶联","participants":[{"moleculeId":null,"label":"BrettPhos","name":"BrettPhos","role":"ligand"},{"moleculeId":null,"label":"K3PO4","name":"K3PO4","role":"base"}],"conditions":{"配体":"BrettPhos","溶剂":"甲苯","温度":"100 °C"},"yieldText":"86%","blockIds":["b1"]}]}"#
        case "synthesis-retro.test":
            let bodyData: Data? = {
                if let body = request.httpBody { return body }
                guard let stream = request.httpBodyStream else { return nil }
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    data.append(buffer, count: count)
                }
                return data
            }()
            let pageIndex = bodyData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            var enrichments: [[String: Any]] = []
            for i in 1...65 {
                let id = "mol-\(i)"
                if pageIndex.contains(id) {
                    enrichments.append(["moleculeId": id, "name": "Comp-\(i)", "role": "底物", "blockIds": ["b1"]])
                }
            }
            let obj: [String: Any] = [
                "moleculeEnrichments": enrichments,
                "reactions": [[
                    "title": "目标分子逆合成步",
                    "reactionType": "逆合成切断",
                    "summary": "逆合成分析第 1 步",
                    "direction": "retrosynthesis",
                    "routeId": "R1",
                    "stepOrder": 1,
                    "modelRank": 1,
                    "confidenceText": "Top-1 (0.91)",
                    "participants": [["moleculeId": "mol-1", "label": "1", "name": "Product", "role": "product"]],
                    "conditions": ["温度": "80 °C", "催化剂": "Pd(PPh3)4"],
                    "blockIds": ["b1"]
                ]]
            ]
            content = String(data: try! JSONSerialization.data(withJSONObject: obj), encoding: .utf8)!
        default:
            content = #"{"moleculeEnrichments":[{"moleculeId":"m1","name":"Ethanol","role":"底物","experimentalHandling":"Heated at 80 C","blockIds":["b1","fake"]}],"reactions":[{"title":"乙醇酯化","reactionType":"Esterification","summary":"Ethanol conversion","participants":[{"moleculeId":"m1","label":"1a","name":"Ethanol","role":"reactant","stoichiometry":"1.0 equiv"},{"moleculeId":"invented","label":"2a","name":"Fake","role":"product"}],"conditions":{"温度":"80 C"},"yieldText":"92%","procedureSummary":"Stirred 4 h","blockIds":["b1","fake"]},{"title":"无依据记录","reactionType":"Unknown","summary":"bad","participants":[],"conditions":{},"blockIds":["fake"]}]}"#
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
    func testChemistrySynthesisGroundsRealMoleculesAndAssemblesReactionSmiles() async throws {
        let structure = ChemicalStructure(computable: true, version: "2026.09.3", canonicalSmiles: "CCO", formula: "C2H6O")
        let molecule = MoleculeOccurrence(id: "m1", documentId: "main-p1", documentRevision: "hash", providerJobId: "j", providerMoleculeId: nil,
            label: "1a", smilesExpanded: "CCO", smilesUnexpanded: "", molBlock: "", evidenceId: "ev", computedStructure: structure)
        let result = try await ChemistryAnalysis.synthesizeChemistry(
            document: source(), blocks: [block("b1")], molecules: [molecule],
            moleculePages: ["m1": 0], config: config("synthesis.test"), session: session()
        )
        XCTAssertEqual(result.moleculeEnrichments.count, 1)
        XCTAssertEqual(result.moleculeEnrichments.first?.blockIds, ["b1"])
        XCTAssertEqual(result.reactionAnalysis.reactions.count, 1)
        let reaction = try XCTUnwrap(result.reactionAnalysis.reactions.first)
        XCTAssertEqual(reaction.blockIds, ["b1"])
        XCTAssertEqual(reaction.linkedMoleculeIds, ["m1"])
        XCTAssertEqual(reaction.yieldText, "92%")
        XCTAssertEqual(reaction.reviewState, .unreviewed)
    }

    func testChemistrySynthesisToleratesRoleAliasesAndNonStringConditions() async throws {
        let structure = ChemicalStructure(computable: true, version: "2026.09.3", canonicalSmiles: "CCO", formula: "C2H6O")
        let molecule = MoleculeOccurrence(id: "m1", documentId: "main-p1", documentRevision: "hash", providerJobId: "j", providerMoleculeId: nil,
            label: "1a", smilesExpanded: "CCO", smilesUnexpanded: "", molBlock: "", evidenceId: "ev", computedStructure: structure)
        let result = try await ChemistryAnalysis.synthesizeChemistry(
            document: source(), blocks: [block("b1")], molecules: [molecule],
            moleculePages: ["m1": 0], config: config("synthesis-aliases.test"), session: session()
        )
        XCTAssertEqual(result.moleculeEnrichments.first?.experimentalHandling, "80")
        let reaction = try XCTUnwrap(result.reactionAnalysis.reactions.first)
        XCTAssertEqual(reaction.participants.first?.role, .reactant)
        XCTAssertEqual(reaction.participants.first?.stoichiometry, "1")
        XCTAssertEqual(reaction.participants.last?.role, .additive)
        XCTAssertEqual(reaction.conditions["温度"], "80")
        XCTAssertEqual(reaction.conditions["配体"], "JohnPhos, XPhos")
        XCTAssertNil(reaction.conditions["备注"])
        XCTAssertEqual(reaction.yieldText, "95")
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
        let participant = ReactionParticipantLink(id: "p1", moleculeId: nil, label: "A1", name: "Ethanol", role: .reactant)
        let linked = ChemicalReaction(id: "r1", title: "linked reaction", reactionType: "Coupling", summary: "",
                                      participants: [participant], conditions: ["温度": "80 C"], blockIds: ["b"], reviewState: .accepted)
        var other = linked; other.id = "r2"
        try await library.saveReactionAnalysis(.init(documentId: doc.id, documentRevision: doc.revision, model: "fixture", reactions: [linked, other], createdAt: "now"), paperId: paper.id)
        do {
            try await library.setReactionParticipantMolecule(paperId: paper.id, documentId: doc.id, reactionId: "r1", participantId: "p1", moleculeId: "invented")
            XCTFail("Invented associations must not be published")
        } catch {}
        try await library.setReactionParticipantMolecule(paperId: paper.id, documentId: doc.id, reactionId: "r1", participantId: "p1", moleculeId: "m")
        let search = try await library.readingIndex(paper.id)
        XCTAssertEqual(search.molecules.first?.document, doc.id)
        XCTAssertTrue(search.matches(paper, query: "a.pdf A1 Coupling"))
        XCTAssertFalse(search.matches(paper, query: "a.pdf unlisted"))
        revision.id = "r2"; revision.molecules = []; revision.evidence = []
        try await library.saveChemistryRevision(revision, rawData: Data("{}".utf8), paperId: paper.id)
        let analysis = try await library.reactionAnalysis(paperId: paper.id, documentId: doc.id)
        let updatedSearch = try await library.readingIndex(paper.id)
        XCTAssertFalse(updatedSearch.matches(paper, query: "CCO"))
        XCTAssertTrue(updatedSearch.matches(paper, query: "Coupling"))
        XCTAssertEqual(analysis?.reactions.first { $0.id == "r1" }?.reviewState, .stale)
        XCTAssertEqual(analysis?.reactions.first { $0.id == "r2" }?.reviewState, .accepted)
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

    func testReaderReactionsPreserveOrderAndDontAttachSupplementToBody() {
        var doc = source()
        let record = ChemicalReaction(id: "one", title: "Coupling", reactionType: "C-N", summary: "",
            participants: [], conditions: [:], blockIds: ["b", "a", "a", "unknown"], reviewState: .unreviewed)
        var analysis = PaperReactionAnalysis(documentId: doc.id, documentRevision: doc.revision, model: "",
            reactions: [record], createdAt: "")
        func records() -> [ReaderEvidence] {
            ReaderEvidence.project(blocks: [block("a"), block("b")], source: doc, revision: nil, analysis: analysis)
        }
        XCTAssertEqual(records().first?.blocks, ["a", "b"])
        XCTAssertEqual(records().first?.kind, .reaction)
        doc.role = .supplement
        XCTAssertEqual(records().first?.blocks, [])
        analysis.documentRevision = "stale"
        XCTAssertTrue(records().isEmpty)
    }

    func testTanimotoSimilarityAndRawReactionParsing() throws {
        XCTAssertEqual(ChemicalStructure.tanimoto("1100", "1100") ?? -1, 1.0, accuracy: 0.001)
        XCTAssertEqual(ChemicalStructure.tanimoto("1100", "0011") ?? -1, 0.0, accuracy: 0.001)
        XCTAssertEqual(ChemicalStructure.tanimoto("1110", "1101") ?? -1, 0.5, accuracy: 0.001)
        XCTAssertNil(ChemicalStructure.tanimoto("110", "1100"))
        XCTAssertNil(ChemicalStructure.tanimoto("", ""))

        let payload = """
        {"molecules":[{"mol_id":"m1","smiles_expanded":"CCO"}],"reaction_summary_list":[{"reaction_id":"rxn1","scheme_index":1,"reactants":[{"molecule_ref":"m1","label":"1a"}],"products":[],"yield_text":"88%"}]}
        """
        let parsed = try ChemClient.parseResult(Data(payload.utf8))
        XCTAssertEqual(parsed.molecules.count, 1)
        XCTAssertEqual(parsed.reactions.count, 1)
        XCTAssertEqual(parsed.reactions.first?.yieldText, "88%")
    }

    func testChemistryScopeMatchesRequestIgnoresNonDeterministicPayloadHash() {
        let base = ChemistryScope(
            documentId: "main-p1",
            documentRevision: "rev-1",
            payloadHash: "hash-a",
            originalPages: [0, 2, 4],
            serviceOrigin: "https://mineru.net",
            credentialRevision: "cred-1",
            taskType: nil,
            cropBounds: nil
        )
        let repeatedPDFExport = ChemistryScope(
            documentId: "main-p1",
            documentRevision: "rev-1",
            payloadHash: "hash-b",
            originalPages: [0, 2, 4],
            serviceOrigin: "https://mineru.net",
            credentialRevision: "cred-1",
            taskType: .pdf,
            cropBounds: nil
        )
        XCTAssertTrue(base.matchesRequest(repeatedPDFExport))
        XCTAssertTrue(repeatedPDFExport.matchesRequest(base))

        var differentPages = repeatedPDFExport
        differentPages.originalPages = [0, 2]
        XCTAssertFalse(base.matchesRequest(differentPages))

        var differentRevision = repeatedPDFExport
        differentRevision.documentRevision = "rev-2"
        XCTAssertFalse(base.matchesRequest(differentRevision))

        var differentCred = repeatedPDFExport
        differentCred.credentialRevision = "cred-2"
        XCTAssertFalse(base.matchesRequest(differentCred))

        var cropScope = repeatedPDFExport
        cropScope.taskType = .molecule
        cropScope.cropBounds = [0.1, 0.2, 0.5, 0.6]
        XCTAssertFalse(base.matchesRequest(cropScope))

        var differentBounds = cropScope
        differentBounds.cropBounds = [0.1, 0.2, 0.5, 0.7]
        XCTAssertFalse(cropScope.matchesRequest(differentBounds))
    }

    func testTextOnlyHTESynthesisWorksWithEmptyMoleculesAndEnrichesOver60MoleculesAcrossBatches() async throws {
        var hteBlock = block("b1", page: 0)
        hteBlock.textOriginal = "Buchwald-Hartwig coupling with BrettPhos ligand and K3PO4 in toluene at 100 °C gave 86% yield."
        let hteResult = try await ChemistryAnalysis.synthesizeChemistry(
            document: source(), blocks: [hteBlock], molecules: [],
            moleculePages: [:], config: config("synthesis-hte.test"), session: session()
        )
        XCTAssertEqual(hteResult.reactionAnalysis.reactions.count, 1)
        XCTAssertEqual(hteResult.reactionAnalysis.reactions.first?.conditions["配体"], "BrettPhos")
        XCTAssertNil(hteResult.reactionAnalysis.reactions.first?.conditions["未披露溶剂"])

        var blocks: [Block] = []
        var mols: [MoleculeOccurrence] = []
        var pages: [String: Int] = [:]
        let baseStructure = ChemicalStructure(computable: true, version: "2026.09.3", canonicalSmiles: "CCO", formula: "C2H6O")
        for p in 0..<4 {
            var b = block("b1", page: p)
            if p > 0 { b.id = "b\(p + 1)" }
            b.textOriginal = "Route R1 step 1 at 80 °C."
            blocks.append(b)
        }
        for i in 1...65 {
            let page = (i - 1) / 20
            let id = "mol-\(i)"
            pages[id] = page
            mols.append(MoleculeOccurrence(
                id: id, documentId: "main-p1", documentRevision: "hash",
                providerJobId: "j", providerMoleculeId: nil, label: "C\(i)",
                smilesExpanded: "CCO", smilesUnexpanded: "", molBlock: "",
                evidenceId: "ev-\(i)", computedStructure: baseStructure
            ))
        }
        let multiResult = try await ChemistryAnalysis.synthesizeChemistry(
            document: source(), blocks: blocks, molecules: mols,
            moleculePages: pages, config: config("synthesis-retro.test"), session: session()
        )
        XCTAssertGreaterThan(multiResult.moleculeEnrichments.count, 30)
        let retro = try XCTUnwrap(multiResult.reactionAnalysis.reactions.first)
        XCTAssertEqual(retro.direction, .retrosynthesis)
        XCTAssertEqual(retro.routeId, "R1")
        XCTAssertEqual(retro.stepOrder, 1)
        XCTAssertEqual(retro.modelRank, 1)
        XCTAssertTrue((retro.unverifiedConditions ?? []).contains("催化剂"))
        XCTAssertFalse((retro.unverifiedConditions ?? []).contains("温度"))
    }
}
