import XCTest
@testable import PapericoCore

final class PDFEvidenceGeometryTests: XCTestCase {
    func testCoordinatesIncludePageOriginAndInvertAllPageRotations() throws {
        let box = CGRect(x: 10, y: 20, width: 200, height: 100)
        let region = try EvidenceRegion(pageIndex: 0, bounds: [0.1, 0.2, 0.4, 0.6])
        let expected: [(Int, CGRect)] = [
            (0, CGRect(x: 30, y: 60, width: 60, height: 40)),
            (90, CGRect(x: 50, y: 30, width: 80, height: 30)),
            (180, CGRect(x: 130, y: 40, width: 60, height: 40)),
            (270, CGRect(x: 90, y: 80, width: 80, height: 30))
        ]
        for (angle, rectangle) in expected {
            let actual = try XCTUnwrap(PDFEvidenceGeometry.rectangle(for: region, mediaBox: box, rotation: angle))
            XCTAssertEqual(actual.minX, rectangle.minX, accuracy: 0.00001)
            XCTAssertEqual(actual.minY, rectangle.minY, accuracy: 0.00001)
            XCTAssertEqual(actual.width, rectangle.width, accuracy: 0.00001)
            XCTAssertEqual(actual.height, rectangle.height, accuracy: 0.00001)
        }
    }
}
