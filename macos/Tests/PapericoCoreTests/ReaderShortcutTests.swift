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

    func testWideWindowOutlineVisibilityAndOptionLTarget() {
        for (shellWidth, rightFootprint) in [(760.0, 0.0), (1000.0, 334.0), (1200.0, 394.0), (1470.0, 394.0)] {
            let readingWidth = shellWidth - rightFootprint
            XCTAssertTrue(
                ReaderOutlineLayout.isOutlineVisible(
                    shellWidth: shellWidth,
                    readingWidth: readingWidth,
                    leftPanelCollapsed: false,
                    compactOutlineExpanded: false
                ),
                "Expected outline visible at shellWidth=\(shellWidth), readingWidth=\(readingWidth)"
            )
            XCTAssertEqual(
                ReaderOutlineLayout.shortcutTarget(shellWidth: shellWidth, isPDF: false, outlineVisible: true),
                .marginOutline
            )
            XCTAssertEqual(
                ReaderOutlineLayout.shortcutTarget(shellWidth: shellWidth, isPDF: true, outlineVisible: true),
                .directoryMenu
            )
        }
    }

    func testWideOverlapWindowAutoYieldsAndOptionLReexpands() {
        let shellWidth: CGFloat = 850
        let rightFootprint: CGFloat = 334
        let readingWidth = shellWidth - rightFootprint // 516 < 560

        XCTAssertFalse(
            ReaderOutlineLayout.isOutlineVisible(
                shellWidth: shellWidth,
                readingWidth: readingWidth,
                leftPanelCollapsed: false,
                compactOutlineExpanded: false
            )
        )
        XCTAssertEqual(
            ReaderOutlineLayout.shortcutTarget(shellWidth: shellWidth, isPDF: false, outlineVisible: false),
            .marginOutline
        )

        let expand = ReaderOutlineLayout.toggledState(
            shellWidth: shellWidth,
            inlineInspectorVisible: true,
            rightPanelFootprint: rightFootprint,
            leftPanelCollapsed: false,
            compactOutlineExpanded: false
        )
        XCTAssertEqual(
            expand,
            ReaderOutlineToggleResult(
                leftPanelCollapsed: false,
                compactOutlineExpanded: false,
                shouldHideInspector: true,
                shouldDismissDirectory: true,
                shouldDismissInspectorOverlay: false
            )
        )
        XCTAssertTrue(
            ReaderOutlineLayout.isOutlineVisible(
                shellWidth: shellWidth,
                readingWidth: shellWidth,
                leftPanelCollapsed: expand.leftPanelCollapsed,
                compactOutlineExpanded: expand.compactOutlineExpanded
            )
        )

        let collapse = ReaderOutlineLayout.toggledState(
            shellWidth: shellWidth,
            inlineInspectorVisible: false,
            rightPanelFootprint: rightFootprint,
            leftPanelCollapsed: expand.leftPanelCollapsed,
            compactOutlineExpanded: expand.compactOutlineExpanded
        )
        XCTAssertTrue(collapse.leftPanelCollapsed)
    }

    func testNarrowWindowAutoCollapsesAndSupportsExplicitExpandCollapse() {
        let shellWidth: CGFloat = 633

        XCTAssertFalse(
            ReaderOutlineLayout.isOutlineVisible(
                shellWidth: shellWidth,
                readingWidth: shellWidth,
                leftPanelCollapsed: false,
                compactOutlineExpanded: false
            )
        )
        XCTAssertEqual(
            ReaderOutlineLayout.shortcutTarget(shellWidth: shellWidth, isPDF: false, outlineVisible: false),
            .directoryMenu
        )

        let expand = ReaderOutlineLayout.toggledState(
            shellWidth: shellWidth,
            inlineInspectorVisible: false,
            rightPanelFootprint: 334,
            leftPanelCollapsed: false,
            compactOutlineExpanded: false
        )
        XCTAssertEqual(
            expand,
            ReaderOutlineToggleResult(
                leftPanelCollapsed: false,
                compactOutlineExpanded: true,
                shouldHideInspector: false,
                shouldDismissDirectory: true,
                shouldDismissInspectorOverlay: true
            )
        )
        XCTAssertTrue(
            ReaderOutlineLayout.isOutlineVisible(
                shellWidth: shellWidth,
                readingWidth: shellWidth,
                leftPanelCollapsed: expand.leftPanelCollapsed,
                compactOutlineExpanded: expand.compactOutlineExpanded
            )
        )
        XCTAssertEqual(
            ReaderOutlineLayout.effectiveOutlineWidth(preferred: 288, readingWidth: shellWidth, visible: true),
            273
        )
        XCTAssertEqual(
            ReaderOutlineLayout.shortcutTarget(shellWidth: shellWidth, isPDF: false, outlineVisible: true),
            .marginOutline
        )

        let collapse = ReaderOutlineLayout.toggledState(
            shellWidth: shellWidth,
            inlineInspectorVisible: false,
            rightPanelFootprint: 334,
            leftPanelCollapsed: expand.leftPanelCollapsed,
            compactOutlineExpanded: expand.compactOutlineExpanded
        )
        XCTAssertFalse(collapse.compactOutlineExpanded)
    }
}
