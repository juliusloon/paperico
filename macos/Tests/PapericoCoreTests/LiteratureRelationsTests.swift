import XCTest
@testable import PapericoCore

final class LiteratureRelationsTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testMethodAliasCanonicalizationAndInchiKeyConnectivitySaltMatching() async throws {
        let library = PaperLibrary(root: root)
        try await library.load()

        let p1 = try await library.importPDF(fileData: Data("%PDF-1.7\np1".utf8), fileName: "p1.pdf", projectId: nil)
        let p2 = try await library.importPDF(fileData: Data("%PDF-1.7\np2".utf8), fileName: "p2.pdf", projectId: nil)

        try await library.writeEntities(paperId: p1.id, entities: [
            MethodEntity(id: "e1", canonicalKey: "ecfp", name: "ECFP", category: "分子表征", definitionZh: "", blockRefs: ["b1"]),
            MethodEntity(id: "e2", canonicalKey: "tdc", name: "TDC", category: "基准数据集", definitionZh: "", blockRefs: ["b1"])
        ])
        try await library.writeEntities(paperId: p2.id, entities: [
            MethodEntity(id: "e3", canonicalKey: "ecfp2", name: "ECFP2", category: "分子表征", definitionZh: "", blockRefs: ["b2"]),
            MethodEntity(id: "e4", canonicalKey: "therapeutics_data_commons", name: "Therapeutics Data Commons", category: "基准数据集", definitionZh: "", blockRefs: ["b2"])
        ])

        let docs1 = try await library.sourceDocuments(paperId: p1.id)
        let docs2 = try await library.sourceDocuments(paperId: p2.id)
        let doc1 = try XCTUnwrap(docs1.first)
        let doc2 = try XCTUnwrap(docs2.first)

        let freeBase = ChemicalStructure(
            computable: true, version: "2026.09.3",
            canonicalSmiles: "C[C@@H](N)O", formula: "C2H7NO",
            inchiKey: "UJPKMTDFFUTLGM-REOHCLBHSA-N"
        )
        let hbrSalt = ChemicalStructure(
            computable: true, version: "2026.09.3",
            canonicalSmiles: "Br.C[C@@H](N)O", formula: "C2H8BrNO",
            fragmentCount: 2, isMultiCoreMixture: false,
            parentCanonicalSmiles: "C[C@@H](N)O",
            parentInchiKey: "UJPKMTDFFUTLGM-REOHCLBHSA-N"
        )
        let conflictedMixture = ChemicalStructure(
            computable: true, version: "2026.09.3",
            canonicalSmiles: "c1ccc2ncccc2c1.c1ccccc1", formula: "C15H13N",
            inchiKey: "FAKEKEY1234567-UHFFFAOYSA-N",
            fragmentCount: 2, isMultiCoreMixture: true
        )

        let ev1 = SourceEvidence(id: "ev1", paperId: p1.id, documentId: doc1.id, documentRevision: doc1.revision,
            region: try EvidenceRegion(pageIndex: 0), quote: "", quoteHash: "")
        let ev2 = SourceEvidence(id: "ev2", paperId: p2.id, documentId: doc2.id, documentRevision: doc2.revision,
            region: try EvidenceRegion(pageIndex: 0), quote: "", quoteHash: "")
        let evBad1 = SourceEvidence(id: "evb1", paperId: p1.id, documentId: doc1.id, documentRevision: doc1.revision,
            region: try EvidenceRegion(pageIndex: 0), quote: "", quoteHash: "")
        let evBad2 = SourceEvidence(id: "evb2", paperId: p2.id, documentId: doc2.id, documentRevision: doc2.revision,
            region: try EvidenceRegion(pageIndex: 0), quote: "", quoteHash: "")

        let mol1 = MoleculeOccurrence(id: "m1", documentId: doc1.id, documentRevision: doc1.revision,
            providerJobId: "j1", providerMoleculeId: nil, label: "1a", smilesExpanded: "C[C@@H](N)O",
            smilesUnexpanded: "", molBlock: "", evidenceId: ev1.id, computedStructure: freeBase)
        let bad1 = MoleculeOccurrence(id: "mb1", documentId: doc1.id, documentRevision: doc1.revision,
            providerJobId: "j1", providerMoleculeId: nil, label: "Mix", smilesExpanded: "c1ccc2ncccc2c1.c1ccccc1",
            smilesUnexpanded: "", molBlock: "", evidenceId: evBad1.id, computedStructure: conflictedMixture,
            reviewState: .conflict, fragmentCount: 2, isMultiCoreMixture: true)

        let mol2 = MoleculeOccurrence(id: "m2", documentId: doc2.id, documentRevision: doc2.revision,
            providerJobId: "j2", providerMoleculeId: nil, label: "1a·HBr", smilesExpanded: "Br.C[C@@H](N)O",
            smilesUnexpanded: "", molBlock: "", evidenceId: ev2.id, computedStructure: hbrSalt,
            fragmentCount: 2, isMultiCoreMixture: false,
            parentCanonicalSmiles: "C[C@@H](N)O", parentInchiKey: "UJPKMTDFFUTLGM-REOHCLBHSA-N")
        let bad2 = MoleculeOccurrence(id: "mb2", documentId: doc2.id, documentRevision: doc2.revision,
            providerJobId: "j2", providerMoleculeId: nil, label: "Mix", smilesExpanded: "c1ccc2ncccc2c1.c1ccccc1",
            smilesUnexpanded: "", molBlock: "", evidenceId: evBad2.id, computedStructure: conflictedMixture,
            reviewState: .conflict, fragmentCount: 2, isMultiCoreMixture: true)

        try await library.saveChemistryRevision(
            ChemistryRevision(id: "rev1", documentId: doc1.id, documentRevision: doc1.revision,
                              providerJobId: "j1", molecules: [mol1, bad1],
                              reactions: [], experiments: [], evidence: [ev1, evBad1], createdAt: "now"),
            rawData: Data("{}".utf8), paperId: p1.id
        )
        try await library.saveChemistryRevision(
            ChemistryRevision(id: "rev2", documentId: doc2.id, documentRevision: doc2.revision,
                              providerJobId: "j2", molecules: [mol2, bad2],
                              reactions: [], experiments: [], evidence: [ev2, evBad2], createdAt: "now"),
            rawData: Data("{}".utf8), paperId: p2.id
        )

        let relations = try await library.literatureRelations()
        let methodEdge = relations.first { $0.kind == .method }
        XCTAssertNotNil(methodEdge)
        XCTAssertTrue(methodEdge?.explanation.contains("ECFP") == true)

        let moleculeEdge = relations.first { $0.kind == .molecule }
        XCTAssertNotNil(moleculeEdge)
        XCTAssertTrue(moleculeEdge?.explanation.contains("含盐/溶剂或互变异构差异") == true)
        XCTAssertFalse(moleculeEdge?.explanation.contains("Mix") == true)
    }
}
