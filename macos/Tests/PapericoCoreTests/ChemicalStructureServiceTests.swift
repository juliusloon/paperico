import XCTest
import AppKit
@testable import PapericoCore

final class ChemicalStructureServiceTests: XCTestCase {
    @MainActor
    func testBundledWASMComputesInWebKitWithoutExternalService() async throws {
        _ = NSApplication.shared
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let resources = package.appendingPathComponent("Paperico/Resources/Chemistry")
        let service = ChemicalStructureService(resourceDirectory: resources)
        let molecule = try await service.analyze("CCO")
        XCTAssertEqual(molecule.formula, "C2H6O")
        XCTAssertEqual(molecule.canonicalSmiles, "CCO")
        let atoms = try await service.substructure("CO", in: "CCO")
        XCTAssertEqual(atoms.count, 2)
    }
}
