import XCTest
@testable import PapericoCore

final class BodyEditTests: XCTestCase {
    private func makeBlock(
        id: String,
        order: Int,
        kind: String = "paragraph",
        textOriginal: String = "",
        textZh: String = "",
        imagePath: String = "",
        tableHtml: String = "",
        keywords: [String] = []
    ) -> Block {
        Block(
            id: id,
            order: order,
            kind: kind,
            pageIdx: 0,
            bbox: nil,
            sectionTitle: "",
            textOriginal: textOriginal,
            textZh: textZh,
            oneLiner: "",
            keywords: keywords,
            roleInNarrative: "",
            imagePath: imagePath,
            captionOriginal: "",
            captionZh: "",
            figureType: "",
            coreTakeaways: [],
            dataReadingNotes: "",
            tableHtml: tableHtml,
            latex: "",
            plainExplanation: "",
            entityRefs: []
        )
    }

    func testFieldEditUndoMergeSplitHeadingAndDelete() {
        var draft = BodyEditDraft()
        let b1 = makeBlock(id: "b123456-0001", order: 0, textOriginal: "Cross-cou-", textZh: "交叉偶联反应。")
        let b2 = makeBlock(id: "b123456-0002", order: 1, textOriginal: "pling proceeds smoothly.", textZh: "在温和条件下顺利进行。", keywords: ["Pd"])
        let b3 = makeBlock(id: "b123456-0003", order: 2, textOriginal: "Second sentence. Third sentence.", textZh: "第二句。第三句。")
        draft.load([b1, b2, b3])
        XCTAssertFalse(draft.isDirty)

        XCTAssertTrue(draft.updateField(blockId: b3.id, field: .textZh, value: "修改后第二句。修改后第三句。"))
        XCTAssertTrue(draft.isDirty)
        XCTAssertTrue(draft.canUndo)
        XCTAssertTrue(draft.undo())
        XCTAssertFalse(draft.isDirty)

        // Merge hyphenated first two blocks (respecting order & smart-joining Chinese + English hyphenation)
        let mergedId = draft.mergeBlocks(paperId: "123456abcdef", firstId: b2.id, secondId: b1.id)
        XCTAssertEqual(mergedId, b1.id)
        XCTAssertEqual(draft.blocks.count, 2)
        XCTAssertEqual(draft.blocks[0].textOriginal, "Cross-coupling proceeds smoothly.")
        XCTAssertEqual(draft.blocks[0].textZh, "交叉偶联反应。在温和条件下顺利进行。")
        XCTAssertEqual(draft.blocks[0].keywords, ["Pd"])
        XCTAssertEqual(draft.remappedBlockIds[b2.id], b1.id)
        XCTAssertEqual(draft.blocks.map(\.order), [0, 1])

        // Split third block cleanly into two blocks with unique IDs
        let splitResult = draft.splitBlock(paperId: "123456abcdef", blockId: b3.id)
        XCTAssertNotNil(splitResult)
        XCTAssertEqual(draft.blocks.count, 3)
        XCTAssertEqual(draft.blocks[1].textOriginal, "Second sentence.")
        XCTAssertEqual(draft.blocks[2].textOriginal, "Third sentence.")
        XCTAssertEqual(draft.blocks.map(\.order), [0, 1, 2])
        XCTAssertNotEqual(splitResult?.0, splitResult?.1)

        // Toggle heading / paragraph
        XCTAssertTrue(draft.toggleHeading(blockId: splitResult!.1))
        XCTAssertEqual(draft.blocks[2].kind, "section_heading")
        XCTAssertEqual(draft.blocks[2].headingLevel, 2)
        XCTAssertTrue(draft.toggleHeading(blockId: splitResult!.1))
        XCTAssertEqual(draft.blocks[2].kind, "paragraph")
        XCTAssertNil(draft.blocks[2].headingLevel)

        // Refuse deleting all blocks, allow deleting subset
        XCTAssertFalse(draft.deleteBlocks(ids: Set(draft.blocks.map(\.id))))
        XCTAssertTrue(draft.deleteBlocks(ids: [splitResult!.1]))
        XCTAssertEqual(draft.blocks.count, 2)

        // Undo reverts back cleanly
        XCTAssertTrue(draft.undo())
        XCTAssertEqual(draft.blocks.count, 3)
    }

    func testCannotMergeTwoImages() {
        let fig1 = makeBlock(id: "b1", order: 0, kind: "figure", imagePath: "a.png")
        let fig2 = makeBlock(id: "b2", order: 1, kind: "figure", imagePath: "b.png")
        let text = makeBlock(id: "b3", order: 2, textOriginal: "Caption continuation.")
        XCTAssertFalse(BodyEditDraft.canMerge(fig1, fig2))
        XCTAssertTrue(BodyEditDraft.canMerge(fig1, text))
    }

    func testSaveEditedBlocksRemapsEntitiesAnnotationsChemistryAndReactions() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = PaperLibrary(root: root)
        try await library.load()

        let paper = try await library.importPDF(fileData: Data("%PDF-1.7\ntest".utf8), fileName: "chem.pdf", projectId: nil)
        let prefix = String(paper.id.prefix(6))
        let b1Id = "b\(prefix)-0001"
        let b2Id = "b\(prefix)-0002"
        let b1 = makeBlock(id: b1Id, order: 0, textOriginal: "Part A", textZh: "第一部分")
        let b2 = makeBlock(id: b2Id, order: 1, textOriginal: "Part B", textZh: "第二部分")
        try await library.writeBlocks(paperId: paper.id, blocks: [b1, b2])

        let entity = MethodEntity(id: "m1", canonicalKey: "suzuki", name: "Suzuki", category: "reaction", definitionZh: "偶联", blockRefs: [b1Id, b2Id])
        try await library.writeEntities(paperId: paper.id, entities: [entity])

        try await library.saveReaderAnnotations(paperId: paper.id, annotations: [
            b1Id: ReaderNodeAnnotation(title: "首段", note: "笔记 A"),
            b2Id: ReaderNodeAnnotation(title: nil, note: "笔记 B")
        ])

        let docs = try await library.sourceDocuments(paperId: paper.id)
        let mainDoc = try XCTUnwrap(docs.first)
        let evidence1 = SourceEvidence(id: "ev1", paperId: paper.id, documentId: mainDoc.id, documentRevision: mainDoc.revision,
                                       parseRevision: nil, region: try EvidenceRegion(pageIndex: 0), blockId: b2Id,
                                       quote: "Cat 1", tableId: nil, rowIndex: nil, column: nil, quoteHash: "h1")
        let mol = MoleculeOccurrence(id: "mol1", documentId: mainDoc.id, documentRevision: mainDoc.revision,
                                     providerJobId: "job1", providerMoleculeId: "pm1", label: "1a",
                                     smilesExpanded: "CCO", smilesUnexpanded: "CCO", molBlock: "", svg: nil,
                                     evidenceId: "ev1", entityId: nil, entityRevision: nil,
                                     handlingBlockIds: [b2Id])
        let rev = ChemistryRevision(id: "rev1", documentId: mainDoc.id, documentRevision: mainDoc.revision,
                                    providerJobId: "job1", molecules: [mol], reactions: [], experiments: [],
                                    evidence: [evidence1], createdAt: "2026-01-01T00:00:00Z")
        try await library.saveChemistryRevision(rev, rawData: Data("{}".utf8), paperId: paper.id)

        let rxn = ChemicalReaction(id: "rxn1", title: "Coupling", reactionType: "C-N", summary: "Summary",
                                   participants: [], conditions: [:], blockIds: [b2Id])
        try await library.saveReactionAnalysis(PaperReactionAnalysis(documentId: mainDoc.id, documentRevision: mainDoc.revision,
                                                                   model: "test", reactions: [rxn], createdAt: "2026-01-01T00:00:00Z"),
                                               paperId: paper.id)

        var draft = BodyEditDraft()
        draft.load([b1, b2])
        XCTAssertEqual(draft.mergeBlocks(paperId: paper.id, firstId: b1Id, secondId: b2Id), b1Id)
        try await library.saveEditedBlocks(paperId: paper.id, blocks: draft.blocks, remappedBlockIds: draft.remappedBlockIds)

        let savedBlocks = try await library.readBlocks(paperId: paper.id)
        XCTAssertEqual(savedBlocks.count, 1)
        XCTAssertEqual(savedBlocks[0].textOriginal, "Part A Part B")

        let savedEntities = try await library.readEntities(paperId: paper.id)
        XCTAssertEqual(savedEntities.first?.blockRefs, [b1Id])

        let savedAnnotations = try await library.readerAnnotations(paperId: paper.id)
        XCTAssertEqual(savedAnnotations[b1Id]?.note, "笔记 A\n\n笔记 B")
        XCTAssertNil(savedAnnotations[b2Id])

        let savedRevs = try await library.chemistryRevisions(paperId: paper.id)
        XCTAssertEqual(savedRevs.first?.evidence.first?.blockId, b1Id)
        XCTAssertEqual(savedRevs.first?.molecules.first?.handlingBlockIds, [b1Id])

        let savedReactions = try await library.reactionAnalysis(paperId: paper.id, documentId: mainDoc.id)
        XCTAssertEqual(savedReactions?.reactions.first?.blockIds, [b1Id])
    }

    func testDecodeBlockTranslationsSupportsKeyedFencedAndSingleFallback() throws {
        let keyed = """
        ```json
        {"nodes":{"b1":{"zh":"中文译文","note":"核心要点","role":"方法阐述"}}}
        ```
        """
        let decoded = try AnalysisEngine.decodeBlockTranslations(keyed, targetIds: ["b1"])
        XCTAssertEqual(decoded["b1"], AnalysisEngine.BlockTranslationUpdate(zh: "中文译文", note: "核心要点", role: "方法阐述"))

        let singleFallback = #"{"zh":"单段译文","note":"单段要点","role":"结论"}"#
        let fallbackDecoded = try AnalysisEngine.decodeBlockTranslations(singleFallback, targetIds: ["b9"])
        XCTAssertEqual(fallbackDecoded["b9"]?.zh, "单段译文")
    }
}
