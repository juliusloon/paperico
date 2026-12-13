import XCTest
import AppKit
@testable import PapericoCore

final class ChemistryExporterTests: XCTestCase {
    @MainActor
    func testSDFExportRoundTripsThroughRDKitAndExcludesConflictedOrRejected() async throws {
        _ = NSApplication.shared
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let service = ChemicalStructureService(resourceDirectory: package.appendingPathComponent("Paperico/Resources/Chemistry"))

        let aspirin = try await service.analyze("CC(=O)Oc1ccccc1C(=O)O")
        let caffeine = try await service.analyze("Cn1cnc2c1c(=O)n(C)c(=O)n2C")
        let mixture = try await service.analyze("c1ccc2ncccc2c1.CCN(CC)C(=O)c1ccccc1")

        let records: [ChemistryExportMoleculeRecord] = [
            ChemistryExportMoleculeRecord(
                paperTitle: "Paper A", paperDOI: "10.1000/a", pageIndex: 0,
                molecule: MoleculeOccurrence(
                    id: "m1", documentId: "d1", documentRevision: "r1", providerJobId: "j1",
                    providerMoleculeId: nil, label: "Aspirin", smilesExpanded: "CC(=O)Oc1ccccc1C(=O)O",
                    smilesUnexpanded: "", molBlock: aspirin.molBlock ?? "", evidenceId: "e1",
                    computedStructure: aspirin,
                    name: ChemicalField(value: "Aspirin", rawValue: "Aspirin", origin: .manual, evidenceIds: ["e1"]),
                    reviewState: .accepted
                )
            ),
            ChemistryExportMoleculeRecord(
                paperTitle: "Paper A", paperDOI: "10.1000/a", pageIndex: 1,
                molecule: MoleculeOccurrence(
                    id: "m2", documentId: "d1", documentRevision: "r1", providerJobId: "j1",
                    providerMoleculeId: nil, label: "Caffeine", smilesExpanded: "Cn1cnc2c1c(=O)n(C)c(=O)n2C",
                    smilesUnexpanded: "", molBlock: caffeine.molBlock ?? "", evidenceId: "e2",
                    computedStructure: caffeine, reviewState: .unreviewed
                )
            ),
            ChemistryExportMoleculeRecord(
                paperTitle: "Paper A", paperDOI: "10.1000/a", pageIndex: 2,
                molecule: MoleculeOccurrence(
                    id: "m3", documentId: "d1", documentRevision: "r1", providerJobId: "j1",
                    providerMoleculeId: nil, label: "Mixture", smilesExpanded: "c1ccc2ncccc2c1.CCN(CC)C(=O)c1ccccc1",
                    smilesUnexpanded: "", molBlock: mixture.molBlock ?? "", evidenceId: "e3",
                    computedStructure: mixture, reviewState: .conflict, fragmentCount: 2, isMultiCoreMixture: true
                )
            ),
            ChemistryExportMoleculeRecord(
                paperTitle: "Paper A", paperDOI: "10.1000/a", pageIndex: 3,
                molecule: MoleculeOccurrence(
                    id: "m4", documentId: "d1", documentRevision: "r1", providerJobId: "j1",
                    providerMoleculeId: nil, label: "Rejected", smilesExpanded: "CCO",
                    smilesUnexpanded: "", molBlock: aspirin.molBlock ?? "", evidenceId: "e4",
                    computedStructure: aspirin, reviewState: .rejected
                )
            )
        ]

        let sdf = ChemistryExportFormatter.sdf(records)
        let blocks = sdf.components(separatedBy: "$$$$").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        XCTAssertEqual(blocks.count, 2)
        XCTAssertTrue(sdf.contains("> <INCHIKEY>"))
        XCTAssertFalse(sdf.contains("Mixture"))
        XCTAssertFalse(sdf.contains("Rejected"))

        let parsed0 = try await service.analyze(blocks[0])
        let parsed1 = try await service.analyze(blocks[1])
        XCTAssertEqual(parsed0.canonicalSmiles, aspirin.canonicalSmiles)
        XCTAssertEqual(parsed0.inchiKey, aspirin.inchiKey)
        XCTAssertEqual(parsed1.canonicalSmiles, caffeine.canonicalSmiles)
        XCTAssertEqual(parsed1.inchiKey, caffeine.inchiKey)
    }

    func testCSVFormulaInjectionEscapingAndReactionJSON() throws {
        XCTAssertEqual(ChemistryExportFormatter.sanitizeSpreadsheetCell("=CMD('calc')"), "'=CMD('calc')")
        XCTAssertEqual(ChemistryExportFormatter.sanitizeSpreadsheetCell("+1+1"), "'+1+1")
        XCTAssertEqual(ChemistryExportFormatter.sanitizeSpreadsheetCell("-2+3"), "'-2+3")
        XCTAssertEqual(ChemistryExportFormatter.sanitizeSpreadsheetCell("@SUM(A1:A2)"), "'@SUM(A1:A2)")

        let mol = MoleculeOccurrence(
            id: "m1", documentId: "d1", documentRevision: "r1", providerJobId: "j1",
            providerMoleculeId: nil, label: "=1a", smilesExpanded: "CCO",
            smilesUnexpanded: "", molBlock: "", evidenceId: "e1",
            computedStructure: ChemicalStructure(computable: true, version: "2026.09.3", canonicalSmiles: "CCO", formula: "C2H6O")
        )
        let csv = ChemistryExportFormatter.moleculesCSV([
            ChemistryExportMoleculeRecord(paperTitle: "+Malicious", paperDOI: "10.1/x", pageIndex: 0, molecule: mol)
        ])
        XCTAssertTrue(csv.contains("'=1a"))
        XCTAssertTrue(csv.contains("'+Malicious"))

        let rxn = ChemicalReaction(
            id: "r1", title: "Retro Step", reactionType: "Disconnection", summary: "Step 1",
            participants: [], conditions: ["溶剂": "THF"], blockIds: ["b1"],
            direction: .retrosynthesis, routeId: "R1", stepOrder: 1, modelRank: 1
        )
        let jsonData = try ChemistryExportFormatter.reactionsJSON([
            ChemistryExportReactionRecord(paperTitle: "Paper", paperDOI: "10.1/y", reaction: rxn)
        ])
        let jsonText = String(data: jsonData, encoding: .utf8) ?? ""
        XCTAssertTrue(jsonText.contains("retrosynthesis"))
        XCTAssertTrue(jsonText.contains("\"route_id\" : \"R1\""))
    }
}
