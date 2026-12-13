import XCTest
@testable import PapericoCore

final class ChatCitationTests: XCTestCase {
    func testInlineCitationsRetainPositionsAndRepeatedReferences() {
        let text = "依据 🔬 [bf349f7-0003]，再对照 [bf349f7-0013] 与 [bf349f7-0003]。"
        let matches = ChatCitation.matches(in: text, validIds: ["bf349f7-0003", "bf349f7-0013"])
        XCTAssertEqual(matches.map(\.blockId), ["bf349f7-0003", "bf349f7-0013", "bf349f7-0003"])
        for match in matches { XCTAssertEqual((text as NSString).substring(with: match.range), "[" + match.blockId + "]") }
    }
    func testUnvalidatedOrPartialIdsRemainOrdinaryText() {
        XCTAssertEqual(ChatCitation.matches(in: "[missing] [b001] [b002", validIds: ["b001", "b002"]).map(\.blockId), ["b001"])
        XCTAssertTrue(ChatCitation.matches(in: "[b001]", validIds: []).isEmpty)
    }

    func testCommaSeparatedCitationGroupsAndCodeNumericFiltering() {
        let text = "详见 [b5f5a81-0019,b5f5a81-0020] 与 [s001, s008]，参考 [1, 2] 及 `[b5f5a81-0019, s001]`。\n```\n[b5f5a81-0020]\n```"
        let valid: Set<String> = ["b5f5a81-0019", "b5f5a81-0020", "s001", "s008", "1", "2"]
        let groups = ChatCitation.groups(in: text, validIds: valid)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual((text as NSString).substring(with: groups[0].range), "[b5f5a81-0019,b5f5a81-0020]")
        XCTAssertEqual(groups[0].matches.map(\.blockId), ["b5f5a81-0019", "b5f5a81-0020"])
        XCTAssertEqual((text as NSString).substring(with: groups[1].range), "[s001, s008]")
        XCTAssertEqual(groups[1].matches.map(\.blockId), ["s001", "s008"])
        XCTAssertEqual(ChatCitation.matches(in: text, validIds: valid).map(\.blockId), ["b5f5a81-0019", "b5f5a81-0020", "s001", "s008"])

        var registry = ChatSourceRegistry()
        let t1 = registry.register(kind: .block, paperId: "p1", blockId: "b5f5a81-0019", token: "s001")
        let t2 = registry.register(kind: .block, paperId: "p1", blockId: "b5f5a81-0020", token: "s008")
        XCTAssertEqual(t1, "s001")
        XCTAssertEqual(t2, "s008")
        XCTAssertEqual(registry.validatedSources(in: "引用 [s001,s008]").map(\.token), ["s001", "s008"])
    }

    func testExp4RealChatTurnMultiCitationCapture() {
        let exp4Chat0 = "本论文讨论的是 KPGT：一个基于 LiGhT 图 Transformer 与知识引导预训练的分子表征学习框架 [b5f5a81-0019,b5f5a81-0020,b5f5a81-0096]。"
        let exp4Chat2 = "它整合了 18 个化学专家工具 [s001,s008]，并在下游任务评估中表现优异 [s022,s023,s024,s026,s027,s028,s029]。参考文献列表 [1, 2] 应忽略。"
        let valid0: Set<String> = ["b5f5a81-0019", "b5f5a81-0020", "b5f5a81-0096"]
        XCTAssertEqual(ChatCitation.matches(in: exp4Chat0, validIds: valid0).map(\.blockId), ["b5f5a81-0019", "b5f5a81-0020", "b5f5a81-0096"])

        let valid2: Set<String> = ["s001", "s008", "s022", "s023", "s024", "s026", "s027", "s028", "s029"]
        let groups2 = ChatCitation.groups(in: exp4Chat2, validIds: valid2)
        XCTAssertEqual(groups2.count, 2)
        XCTAssertEqual(groups2[0].blockIds, ["s001", "s008"])
        XCTAssertEqual(groups2[1].blockIds, ["s022", "s023", "s024", "s026", "s027", "s028", "s029"])
    }
}
