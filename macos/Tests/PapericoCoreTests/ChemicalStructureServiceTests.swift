import XCTest
import AppKit
@testable import PapericoCore

final class ChemicalStructureServiceTests: XCTestCase {
    @MainActor
    private func makeService() -> ChemicalStructureService {
        _ = NSApplication.shared
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let resources = package.appendingPathComponent("Paperico/Resources/Chemistry")
        return ChemicalStructureService(resourceDirectory: resources)
    }

    @MainActor
    func testBundledWASMComputesInWebKitWithoutExternalService() async throws {
        let service = makeService()
        let molecule = try await service.analyze("CCO")
        XCTAssertEqual(molecule.formula, "C2H6O")
        XCTAssertEqual(molecule.canonicalSmiles, "CCO")
        XCTAssertEqual(molecule.heavyAtomCount, 3)
        XCTAssertEqual(molecule.inchiKey, "LFQSCWFLJHTTHZ-UHFFFAOYSA-N")
        let atoms = try await service.substructure("CO", in: "CCO")
        XCTAssertEqual(atoms.count, 2)
    }

    @MainActor
    func testColonAromaticSunitinibAndAzaindoleRecoverFromMolBlock() async throws {
        let service = makeService()
        let trueSunitinib = "CCN(CC)CCNC(=O)c1c(C)[nH]c(/C=C2\\C(=O)Nc3ccc(F)cc32)c1C"
        let reference = try await service.analyze(trueSunitinib)
        let molBlock = try XCTUnwrap(reference.molBlock)

        let badSmiles = "CCN(CC)CCNC(=O)C1C(C)NC(C=C2C(=O)Nc3ccc(F)cc32)C1C"
        let colonUnexpanded = "CCN(CC)CCNC(=O)C1:C(C):N:C(/C=C2\\C(=O)Nc3ccc(F)cc32):C1C"
        let recovered = try await service.analyzeCandidate(
            smiles: badSmiles,
            molBlock: molBlock,
            smilesUnexpanded: colonUnexpanded
        )

        XCTAssertTrue(recovered.computable)
        XCTAssertEqual(recovered.canonicalSmiles, trueSunitinib)
        XCTAssertEqual(recovered.molecularWeight ?? 0, 398.482, accuracy: 0.02)
        XCTAssertEqual(recovered.aromaticRings, 2)
        XCTAssertEqual(recovered.unspecifiedStereoCenters, 0)
        XCTAssertEqual(recovered.inchiKey, "WINHZLLDWRZWRT-ATVHPVEESA-N")
        XCTAssertEqual(recovered.structureSource, "mol_block")
        XCTAssertNil(recovered.structureConflict)

        let azaindoleRef = try await service.analyze("Clc1ccnc2[nH]ccc12")
        let azaindoleRecovered = try await service.analyzeCandidate(
            smiles: "ClC1CCNC2NCCC12",
            molBlock: try XCTUnwrap(azaindoleRef.molBlock),
            smilesUnexpanded: "ClC1:C:C:N:C2:N:C:C:C12"
        )
        XCTAssertEqual(azaindoleRecovered.canonicalSmiles, "Clc1ccnc2[nH]ccc12")
        XCTAssertEqual(azaindoleRecovered.aromaticRings, 2)
        XCTAssertEqual(azaindoleRecovered.structureSource, "mol_block")
        XCTAssertNil(azaindoleRecovered.structureConflict)

        let mismatch = try await service.analyzeCandidate(
            smiles: "c1ccccc1",
            molBlock: try XCTUnwrap(azaindoleRef.molBlock),
            smilesUnexpanded: "c1ccccc1"
        )
        XCTAssertEqual(mismatch.structureConflict, "mol_block_mismatch")
    }

    @MainActor
    func testMultiFragmentSaltsVsCollisionsAndPlaceholders() async throws {
        let service = makeService()
        let salt = try await service.analyze("Br.C[C@H](O)N")
        XCTAssertTrue(salt.computable)
        XCTAssertEqual(salt.fragmentCount, 2)
        XCTAssertEqual(salt.isMultiCoreMixture, false)
        XCTAssertEqual(salt.parentCanonicalSmiles, "C[C@@H](N)O")
        XCTAssertNotNil(salt.parentInchiKey)

        let mixture = try await service.analyze("c1ccc2ncccc2c1.CCN(CC)C(=O)c1ccccc1")
        XCTAssertTrue(mixture.computable)
        XCTAssertEqual(mixture.fragmentCount, 2)
        XCTAssertEqual(mixture.isMultiCoreMixture, true)

        let ralpha = try await service.analyze("NC1CC[CH]([Rα])C1")
        XCTAssertFalse(ralpha.computable)
        XCTAssertEqual(ralpha.hasPlaceholderAtom, true)

        let star = try await service.analyze("*c1ccccc1")
        XCTAssertFalse(star.computable)
        XCTAssertEqual(star.hasPlaceholderAtom, true)

        let rhodium = try await service.analyze("[Rh+].Cl[Rh]")
        XCTAssertTrue(rhodium.computable)
        XCTAssertEqual(rhodium.hasPlaceholderAtom, false)
    }

    @MainActor
    func testDescriptorsQEDAlertsReactionSvgAndMCSDiff() async throws {
        let service = makeService()
        let aspirin = try await service.analyze("CC(=O)Oc1ccccc1C(=O)O")
        XCTAssertEqual(aspirin.heavyAtomCount, 13)
        XCTAssertNotNil(aspirin.fsp3)
        XCTAssertEqual(aspirin.aromaticRings, 1)
        XCTAssertEqual(aspirin.heteroatoms, 4)
        XCTAssertEqual(aspirin.qed ?? 0, 0.550, accuracy: 0.01)

        let caffeine = try await service.analyze("Cn1cnc2c1c(=O)n(C)c(=O)n2C")
        XCTAssertEqual(caffeine.qed ?? 0, 0.538, accuracy: 0.01)

        let nitroAldehyde = try await service.analyze("O=Cc1ccc([N+](=O)[O-])cc1")
        XCTAssertTrue((nitroAldehyde.structuralAlerts ?? []).contains("醛基"))
        XCTAssertTrue((nitroAldehyde.structuralAlerts ?? []).contains("硝基"))

        let rxnSvg = try await service.renderReactionSvg("CCO>>CC=O")
        XCTAssertTrue(rxnSvg?.contains("<svg") == true)

        let split = try await service.splitFragments("Br.C[C@H](O)N")
        XCTAssertTrue(split.computable)
        XCTAssertEqual(split.fragmentCount, 2)
        XCTAssertEqual(split.fragments.filter(\.isSaltOrSolvent).count, 1)

        let mcs = try await service.computeMCSDiff("c1ccccc1C", "c1ccccc1OC")
        XCTAssertTrue(mcs.computable)
        XCTAssertNotNil(mcs.svgA)
        XCTAssertNotNil(mcs.svgB)
        XCTAssertEqual(mcs.deltaMW ?? 0, 15.999, accuracy: 0.05)
    }

    @MainActor
    func testInlineChemistryExtractorAndCatalystDictionary() async throws {
        let service = makeService()
        let schreiner = "FC(F)(F)c1cc(NC(=S)Nc2cc(C(F)(F)F)cc(C(F)(F)F)c2)cc(C(F)(F)F)c1"
        let block = Block(
            id: "b482d47-0027", order: 0, kind: "paragraph", pageIdx: 3, bbox: nil,
            sectionTitle: "Methods",
            textOriginal: "We evaluated Schreiner's catalyst (\(schreiner)) at https://example.org/test.json and DOI 10.1038/s42256-024-00832-8 with AcOH.",
            textZh: "", oneLiner: "", keywords: [], roleInNarrative: "",
            imagePath: "", captionOriginal: "", captionZh: "", figureType: "",
            coreTakeaways: [], dataReadingNotes: "", tableHtml: "", latex: "",
            plainExplanation: "", entityRefs: []
        )
        let candidates = try await InlineChemistryExtractor.extract(
            from: [block],
            existingMolecules: [],
            engine: service,
            includeCatalystDictionary: false
        )
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(candidates.first?.blockId, "b482d47-0027")
        XCTAssertEqual(candidates.first?.structure.formula, "C17H8F12N2S")

        let brettPhos = CatalystDictionary.lookup("BrettPhos")
        XCTAssertNotNil(brettPhos)
        let ruPhos = CatalystDictionary.lookup("RuPhos")
        XCTAssertNotNil(ruPhos)
    }
}
