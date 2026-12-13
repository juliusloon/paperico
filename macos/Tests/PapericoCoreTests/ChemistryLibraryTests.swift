import XCTest
@testable import PapericoCore

final class ChemistryLibraryTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func testMembershipsAreUniqueAndScopeIncludesDescendantsAfterReload() async throws {
        let library = PaperLibrary(root: root)
        try await library.load()
        let domain = try await library.createProject(name: "合成", description: "", kind: .domain)
        let project = try await library.createProject(name: "项目", description: "", parentId: domain.id)
        let other = try await library.createProject(name: "其他", description: "")
        let paper = try await library.importPDF(fileData: Data("%PDF-1.7\nfirst".utf8), fileName: "a.pdf", projectId: project.id)
        _ = try await library.addPapers(paperIds: [paper.id, paper.id], toProject: other.id)
        _ = try await library.addPapers(paperIds: [paper.id], toProject: domain.id)
        let reopened = PaperLibrary(root: root)
        try await reopened.load()
        let papers = await reopened.listPapers(projectId: domain.id)
        let groups = await reopened.listProjects()
        XCTAssertEqual(papers.map(\.id), [paper.id])
        XCTAssertEqual(groups.first { $0.id == domain.id }?.paperCount, 1)
        let all = await reopened.listPapers()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all.first?.additionalProjectIds.count, 2)
    }

    func testDeletingCollectionCleansRetainedMembershipsAndReparentsChildren() async throws {
        let library = PaperLibrary(root: root)
        try await library.load()
        let parent = try await library.createProject(name: "父", description: "")
        let child = try await library.createProject(name: "子", description: "", parentId: parent.id)
        let paper = try await library.importPDF(fileData: Data("%PDF-1.7\na".utf8), fileName: "a.pdf", projectId: parent.id)
        _ = try await library.addPapers(paperIds: [paper.id], toProject: child.id)
        try await library.deletePaper(id: paper.id)
        try await library.deleteProject(id: parent.id)
        try await library.restorePaper(id: paper.id)
        let restored = await library.paper(id: paper.id)
        let groups = await library.listProjects()
        XCTAssertNil(restored?.projectId)
        XCTAssertEqual(restored?.additionalProjectIds, [child.id])
        XCTAssertNil(groups.first { $0.id == child.id }?.parentId)
    }

    func testCollectionCycleAndMovingDeepSubtreeAreRejected() async throws {
        let library = PaperLibrary(root: root)
        try await library.load()
        let a = try await library.createProject(name: "A", description: "")
        let b = try await library.createProject(name: "B", description: "", parentId: a.id)
        let c = try await library.createProject(name: "C", description: "", parentId: b.id)
        do {
            try await library.configureProject(id: a.id, kind: .project, parentId: c.id, topicTags: [])
            XCTFail("A descendant cannot become the parent")
        } catch {}
        let d = try await library.createProject(name: "D", description: "")
        do {
            try await library.configureProject(id: a.id, kind: .project, parentId: d.id, topicTags: [])
            XCTFail("Moving the subtree would exceed three levels")
        } catch {}
        let groups = await library.listProjects()
        XCTAssertNil(groups.first { $0.id == a.id }?.parentId)
    }

    func testLegacyGroupAndV2LibraryMigrateWithoutLosingMetadata() async throws {
        let paper = PaperListItem.empty(id: "legacy")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let rawPaper = try JSONSerialization.jsonObject(with: encoder.encode(paper))
        let object: [String: Any] = ["schema_version": 2, "papers": [rawPaper], "projects": [
            ["id": "group", "name": "已有", "description": "", "color_tag": "", "paper_count": 0,
             "created_at": "2026-01-01T00:00:00.000Z"]]]
        try JSONSerialization.data(withJSONObject: object).write(to: root.appendingPathComponent("library.json"))
        let library = PaperLibrary(root: root)
        try await library.load()
        let groups = await library.listProjects()
        XCTAssertEqual(groups.first?.kind, .project)
        XCTAssertEqual(groups.first?.topicTags, [])
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertEqual(files.filter { $0.hasPrefix("library.json.bak-v2-") }.count, 1)
    }

    func testSupplementRegistrationDeduplicatesAndHistoricalSourceSurvivesReparse() async throws {
        let library = PaperLibrary(root: root)
        try await library.load()
        let bytes = Data("%PDF-1.7\nsource".utf8)
        let paper = try await library.importPDF(fileData: bytes, fileName: "a.pdf", projectId: nil)
        let si = try await library.addSourceDocument(paperId: paper.id, fileName: "SI.pdf", data: Data("%PDF-1.7\nSI".utf8))
        let again = try await library.addSourceDocument(paperId: paper.id, fileName: "renamed.pdf", data: Data("%PDF-1.7\nSI".utf8))
        XCTAssertEqual(si.id, again.id)
        let documents = try await library.sourceDocuments(paperId: paper.id)
        let main = try XCTUnwrap(documents.first { $0.role == .main })
        let snapshot = try await library.snapshotDocument(paperId: paper.id, documentId: main.id, blocks: [])
        let located = try await library.snapshotURL(paperId: paper.id, documentId: main.id,
            documentRevision: main.revision, parseRevision: snapshot.parseRevision)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(located)), bytes)
        try await library.deletePaper(id: paper.id)
        do {
            _ = try await library.snapshotURL(paperId: paper.id, documentId: main.id,
                documentRevision: main.revision, parseRevision: snapshot.parseRevision)
            XCTFail("Retained history is unavailable through active-library queries")
        } catch {}
    }

    func testInvalidEvidenceCoordinatesAreRejectedEvenWhenDecoded() throws {
        XCTAssertThrowsError(try EvidenceRegion(pageIndex: 0, bounds: [0.5, 0, 0.2, 1]))
        XCTAssertThrowsError(try EvidenceRegion(pageIndex: -1))
        let invalid = Data(#"{"pageIndex":0,"bounds":[0,0,1000,1000]}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(EvidenceRegion.self, from: invalid))
        XCTAssertEqual(try EvidenceRegion(pageIndex: 0, bounds: [0, 0, 1, 1]).pageIndex, 0)
    }

    func testReviewPublishesNewRevisionAndDanglingEvidenceCannotReplaceIt() async throws {
        let library = PaperLibrary(root: root)
        try await library.load()
        let paper = try await library.importPDF(fileData: Data("%PDF-1.7\nrevision".utf8), fileName: "a.pdf", projectId: nil)
        let documents = try await library.sourceDocuments(paperId: paper.id)
        let source = try XCTUnwrap(documents.first)
        let evidence = SourceEvidence(id: "evidence-1", paperId: paper.id, documentId: source.id,
            documentRevision: source.revision, region: try EvidenceRegion(pageIndex: 0), quote: "", quoteHash: "")
        let molecule = MoleculeOccurrence(id: "molecule-1", documentId: source.id,
            documentRevision: source.revision, providerJobId: "job-1", providerMoleculeId: "mol_1",
            label: "1a", smilesExpanded: "CCO", smilesUnexpanded: "CCO", molBlock: "",
            evidenceId: evidence.id)
        let raw = Data(#"{"molecules":[{"smiles_expanded":"CCO"}]}"#.utf8)
        let revision = ChemistryRevision(id: "first-result", documentId: source.id,
            documentRevision: source.revision, providerJobId: "job-1", molecules: [molecule],
            reactions: [], experiments: [], evidence: [evidence], createdAt: "2026-12-04T00:00:00.000Z")
        try await library.saveChemistryRevision(revision, rawData: raw, paperId: paper.id)
        try await library.setMoleculeReview(paperId: paper.id, occurrenceId: molecule.id, state: .accepted)
        let current = try await library.chemistryRevisions(paperId: paper.id)
        XCTAssertNotEqual(current.first?.id, revision.id)
        XCTAssertEqual(current.first?.molecules.first?.reviewState, .accepted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root
            .appendingPathComponent("papers/\(paper.id)/chem/revisions/first-result/manifest.json").path))
        var invalid = revision
        invalid.id = "invalid-result"
        invalid.evidence = []
        do {
            try await library.saveChemistryRevision(invalid, rawData: raw, paperId: paper.id)
            XCTFail("An invalid candidate must not replace the current revision")
        } catch {}
        let after = try await library.chemistryRevisions(paperId: paper.id)
        XCTAssertEqual(after.first?.id, current.first?.id)
        try await library.setMoleculeIdentity(paperId: paper.id, occurrenceId: molecule.id, label: "A1", name: "CHEMBL-test")
        let renamed = try await library.chemistryRevisions(paperId: paper.id)
        XCTAssertEqual(renamed.first?.molecules.first?.label, "A1")
        XCTAssertEqual(renamed.first?.molecules.first?.name?.value, "CHEMBL-test")
        XCTAssertEqual(renamed.first?.molecules.first?.name?.origin, .manual)
        XCTAssertEqual(renamed.first?.molecules.first?.reviewState, .unreviewed)
        XCTAssertNotEqual(renamed.first?.id, after.first?.id)
    }

    func testConflictMixtureAndPlaceholderMoleculesAreExcludedFromEntitiesAndRAG() async throws {
        let library = PaperLibrary(root: root)
        try await library.load()
        let paper = try await library.importPDF(fileData: Data("%PDF-1.7\nfirewall".utf8), fileName: "a.pdf", projectId: nil)
        let docs = try await library.sourceDocuments(paperId: paper.id)
        let source = try XCTUnwrap(docs.first)

        let mixture = ChemicalStructure(
            computable: true, version: "2026.09.3",
            canonicalSmiles: "CCN(CC)C(=O)c1ccccc1.c1ccc2ncccc2c1",
            formula: "C20H22N2O", molecularWeight: 306.4,
            fragmentCount: 2, isMultiCoreMixture: true
        )
        let regMixture = try await library.registerChemicalStructure(mixture)
        XCTAssertNil(regMixture)

        let placeholder = ChemicalStructure(
            computable: false, reason: "placeholder", version: "2026.09.3",
            hasPlaceholderAtom: true
        )
        let regPlaceholder = try await library.registerChemicalStructure(placeholder)
        XCTAssertNil(regPlaceholder)

        let valid = ChemicalStructure(
            computable: true, version: "2026.09.3",
            canonicalSmiles: "CCO", formula: "C2H6O", molecularWeight: 46.07
        )
        let entity = try await library.registerChemicalStructure(valid)
        XCTAssertNotNil(entity)

        let evGood = SourceEvidence(id: "ev-good", paperId: paper.id, documentId: source.id,
            documentRevision: source.revision, region: try EvidenceRegion(pageIndex: 0), quote: "", quoteHash: "")
        let evConflict = SourceEvidence(id: "ev-bad", paperId: paper.id, documentId: source.id,
            documentRevision: source.revision, region: try EvidenceRegion(pageIndex: 0), quote: "", quoteHash: "")
        let goodMol = MoleculeOccurrence(id: "m-good", documentId: source.id, documentRevision: source.revision,
            providerJobId: "j1", providerMoleculeId: nil, label: "1a", smilesExpanded: "CCO",
            smilesUnexpanded: "CCO", molBlock: "", evidenceId: evGood.id,
            entityId: entity?.id, entityRevision: entity?.revision, computedStructure: valid)
        let badMol = MoleculeOccurrence(id: "m-bad", documentId: source.id, documentRevision: source.revision,
            providerJobId: "j1", providerMoleculeId: nil, label: "1b",
            smilesExpanded: "CCN(CC)C(=O)c1ccccc1.c1ccc2ncccc2c1", smilesUnexpanded: "", molBlock: "",
            evidenceId: evConflict.id, computedStructure: mixture, reviewState: .conflict,
            fragmentCount: 2, isMultiCoreMixture: true)

        let block = Block(id: "b1", order: 0, kind: "paragraph", pageIdx: 0, bbox: nil, sectionTitle: "Results",
            textOriginal: "Compound 1a and 1b.", textZh: "", oneLiner: "", keywords: [], roleInNarrative: "",
            imagePath: "", captionOriginal: "", captionZh: "", figureType: "", coreTakeaways: [],
            dataReadingNotes: "", tableHtml: "", latex: "", plainExplanation: "", entityRefs: [])
        try await library.writeBlocks(paperId: paper.id, blocks: [block])
        try await library.saveChemistryRevision(
            ChemistryRevision(id: "rev-1", documentId: source.id, documentRevision: source.revision,
                              providerJobId: "j1", molecules: [goodMol, badMol],
                              reactions: [], experiments: [], evidence: [evGood, evConflict], createdAt: "now"),
            rawData: Data("{}".utf8),
            paperId: paper.id
        )

        let context = try await library.chemistryContext(paperId: paper.id)
        XCTAssertTrue(context.contains("1a"))
        XCTAssertFalse(context.contains("1b"))
        XCTAssertFalse(context.contains("c1ccc2ncccc2c1"))

        let cleanSplit = ChemicalStructure(
            computable: true, version: "2026.09.3",
            canonicalSmiles: "CCN(CC)C(=O)c1ccccc1", formula: "C11H15NO", molecularWeight: 177.25,
            fragmentCount: 1, isMultiCoreMixture: false
        )
        try await library.splitMoleculeOccurrence(
            paperId: paper.id, occurrenceId: badMol.id,
            keptSmiles: "CCN(CC)C(=O)c1ccccc1", structure: cleanSplit
        )
        let updated = try await library.chemistryRevisions(paperId: paper.id).first
        let splitMol = updated?.molecules.first { $0.id == badMol.id }
        XCTAssertEqual(splitMol?.reviewState, .unreviewed)
        XCTAssertEqual(splitMol?.isMultiCoreMixture, false)
        XCTAssertEqual(splitMol?.structureSource, "manual_split")
    }
}
