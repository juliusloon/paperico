import XCTest
@testable import PapericoCore

final class ReaderShortcutTests: XCTestCase {
    func testDefaultReaderKeys() {
        let keys = ReaderShortcuts()
        XCTAssertEqual(keys.action(for: ReaderKey("l")), .outline)
        XCTAssertEqual(keys.action(for: ReaderKey("r")), .inspector)
        XCTAssertEqual(keys.action(for: ReaderKey("2")), .document)
        XCTAssertEqual(keys.action(for: ReaderKey("1")), .language)
        XCTAssertNil(keys.action(for: ReaderKey("1", option: false, command: true)))
    }

    func testRebindingRejectsCollisionsAndRestores() throws {
        var keys = ReaderShortcuts()
        XCTAssertFalse(keys.assign(ReaderKey("R"), to: .outline))
        XCTAssertFalse(keys.assign(ReaderKey("R", option: false), to: .outline))
        XCTAssertFalse(keys.assign(ReaderKey("2", option: false, command: true), to: .outline))
        let key = ReaderKey("p", shift: true)
        XCTAssertTrue(keys.assign(key, to: .outline))
        let saved = ReaderShortcuts(data: keys.data)
        XCTAssertEqual(saved.action(for: key), .outline)
        XCTAssertNil(saved.action(for: ReaderKey("L")))
        let invalid = try JSONEncoder().encode([ReaderAction.outline: ReaderKey("R")])
        XCTAssertEqual(ReaderShortcuts(data: invalid)[.outline], ReaderKey("L"))
        XCTAssertEqual(ReaderShortcuts(data: Data())[.outline], ReaderKey("L"))
    }
}
