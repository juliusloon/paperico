import XCTest
@testable import PapericoCore

private final class MinerUPollProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var submissions = 0
    private static var queuePolls = 0
    private let stateLock = NSLock()
    private var stopped = false

    static func reset() { lock.lock(); defer { lock.unlock() }; submissions = 0; queuePolls = 0 }
    static func submissionCount() -> Int { lock.lock(); defer { lock.unlock() }; return submissions }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if request.url?.host == "slow.test" {
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.respond(#"{"code":0,"data":{"extract_result":[{"state":"running"}]}}"#)
            }
        } else if request.url?.path == "/file-urls/batch" {
            Self.lock.lock(); Self.submissions += 1; Self.lock.unlock()
            respond(#"{"code":0,"data":{"batch_id":"saved-batch","file_urls":["https://upload.test/paper.pdf"]}}"#)
        } else if request.url?.host == "upload.test" {
            respond("{}")
        } else if request.url?.host == "invalid.test" {
            respond(#"{"code":0,"data":{"unexpected":"response"}}"#)
        } else if request.url?.path == "/gradio_api/upload" {
            respond(#"["/tmp/paper.pdf"]"#)
        } else if request.url?.path == "/gradio_api/call/convert_to_markdown_stream" {
            respond(#"{"event_id":"evt-slow"}"#)
        } else if request.url?.path == "/gradio_api/call/convert_to_markdown_stream/evt-slow" {
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.respond("event: complete\ndata: [null, {\"url\": \"/file=result.zip\"}]\n\n", type: "text/event-stream")
            }
        } else if request.url?.host == "failed.test" {
            respond(#"{"code":0,"data":{"extract_result":[{"state":"failed","err_msg":"quota exhausted"}]}}"#)
        } else if request.url?.host == "queued.test" {
            Self.lock.lock(); Self.queuePolls += 1; let count = Self.queuePolls; Self.lock.unlock()
            if count == 1 {
                respond(#"{"code":0,"trace_id":"queue-trace","data":{"extract_result":[{"state":"pending"}]}}"#)
            } else {
                respond(#"{"code":0,"trace_id":"failure-trace","data":{"extract_result":[{"state":"failed","err_msg":"actual provider failure"}]}}"#)
            }
        } else {
            respond(#"{"code":0,"data":{"extract_result":[{"state":"running","extract_progress":{"extracted_pages":2,"total_pages":12}}]}}"#)
        }
    }

    private func respond(_ body: String, type: String = "application/json") {
        stateLock.lock(); defer { stateLock.unlock() }
        guard !stopped else { return }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": type])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { stateLock.lock(); stopped = true; stateLock.unlock() }
}

private actor MinerUProgressMessages {
    var messages: [String] = []
    func append(_ message: String) { messages.append(message) }
}

final class MinerUPollingTests: XCTestCase {
    private var root: URL!
    private var session: URLSession!
    private let submitted = MinerUClient.SubmitResult(taskId: "", batchId: "saved-batch", pollType: "batch")

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MinerUPollProtocol.self]
        session = URLSession(configuration: configuration)
        MinerUPollProtocol.reset()
    }

    override func tearDownWithError() throws {
        session.invalidateAndCancel()
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    private func config(_ host: String) -> MinerUClient.Config {
        MinerUClient.Config(mode: "cloud", baseUrl: "https://\(host)", localUrl: "", token: "test", options: MinerUDefaultOptions())
    }

    func testDeadlineIncludesSlowNetworkRequest() async throws {
        let start = ContinuousClock.now
        do {
            _ = try await MinerUClient.waitForResult(submit: submitted, config: config("slow.test"), session: session,
                                                     pollInterval: 0.01, maxWait: 0.03)
            XCTFail("A slow request must not extend the deadline")
        } catch { XCTAssertEqual((error as? MinerUServiceError)?.errorCode, .mineruTimeout) }
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(500))
    }

    func testInvalidResponseFailsInsteadOfSilentlyWaiting() async throws {
        do {
            _ = try await MinerUClient.waitForResult(submit: submitted, config: config("invalid.test"), session: session, maxWait: 1)
            XCTFail("Malformed responses must not be treated as pending tasks")
        } catch { XCTAssertEqual((error as? MinerUServiceError)?.errorCode, .mineruParseFailed) }
    }

    func testTimeoutRetryResumesBatchAndReportsPageProgress() async throws {
        let messages = MinerUProgressMessages()
        for _ in 0..<2 {
            do {
                _ = try await MinerUClient.runFullPipeline(fileData: Data("%PDF-test".utf8), fileName: "test.pdf", pdfURL: nil,
                                                          config: config("running.test"), outputDir: root,
                                                          pollInterval: 0.01, maxWait: 0.03, session: session,
                                                          progress: { await messages.append($0) })
                XCTFail("Running task should time out")
            } catch { XCTAssertEqual((error as? MinerUServiceError)?.errorCode, .mineruTimeout) }
        }
        XCTAssertEqual(MinerUPollProtocol.submissionCount(), 1)
        let progress = await messages.messages
        XCTAssertTrue(progress.contains("正在继续已有的 MinerU 云端任务"))
        XCTAssertTrue(progress.contains("MinerU 正在解析：2 / 12 页"))
    }

    func testForcedReparseSubmitsNewTaskAndTerminalFailureClearsCheckpoint() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: root.appendingPathComponent("old_content_list.json"))
        for force in [false, true] {
            do {
                _ = try await MinerUClient.runFullPipeline(fileData: Data("%PDF-test".utf8), fileName: "test.pdf", pdfURL: nil,
                                                          config: config("running.test"), outputDir: root,
                                                          pollInterval: 0.01, maxWait: 0.02, forceNewTask: force, session: session)
            } catch { XCTAssertEqual((error as? MinerUServiceError)?.errorCode, .mineruTimeout) }
        }
        XCTAssertEqual(MinerUPollProtocol.submissionCount(), 2)
        XCTAssertNil(MinerUClient.findContentList(in: root), "An unfinished reparse must supersede old content")
        do {
            _ = try await MinerUClient.runFullPipeline(fileData: Data("%PDF-test".utf8), fileName: "test.pdf", pdfURL: nil,
                                                      config: config("failed.test"), outputDir: root, session: session)
            XCTFail("Terminal failures must be surfaced")
        } catch {
            XCTAssertEqual((error as? MinerUServiceError)?.errorCode, .mineruParseFailed)
            XCTAssertTrue(error.localizedDescription.contains("quota exhausted"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("cloud-task.json").path))
    }

    func testLatestDownloadIsPreferredOverOldShallowResult() throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("result-new"), withIntermediateDirectories: true)
        let old = root.appendingPathComponent("old_content_list.json")
        let latest = root.appendingPathComponent("result-new/new_content_list.json")
        try Data("[]".utf8).write(to: old)
        try Data("[]".utf8).write(to: latest)
        try Data("result-new/new_content_list.json".utf8).write(to: root.appendingPathComponent("latest-content-list.txt"))
        XCTAssertEqual(MinerUClient.findContentList(in: root)?.standardizedFileURL, latest.standardizedFileURL)
    }

    func testQueueObservationTimeoutContinuesSameJobUntilActualProviderFailure() async throws {
        let messages = MinerUProgressMessages()
        let states = MinerUProgressMessages()
        do {
            _ = try await MinerUClient.runFullPipeline(fileData: Data("%PDF-test".utf8), fileName: "test.pdf", pdfURL: nil,
                                                      config: config("queued.test"), outputDir: root, pollInterval: 0.01,
                                                      maxWait: 0.02, session: session, waitForQueuedTask: true,
                                                      queuedRetryInterval: 0.001, stateChanged: { await states.append($0) },
                                                      progress: { await messages.append($0) })
            XCTFail("An actual provider failure must still surface")
        } catch {
            XCTAssertEqual((error as? MinerUServiceError)?.errorCode, .mineruParseFailed)
            XCTAssertTrue(error.localizedDescription.contains("actual provider failure"))
        }
        XCTAssertEqual(MinerUPollProtocol.submissionCount(), 1, "Queue observation must never resubmit the PDF")
        let progress = await messages.messages
        XCTAssertTrue(progress.contains("MinerU 云端仍在排队，尚未开始解析；将自动继续等待"))
        let cloudStates = await states.messages
        XCTAssertEqual(cloudStates, ["pending", "failed"])
        let data = try Data(contentsOf: root.appendingPathComponent("cloud-status.json"))
        let log = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        XCTAssertEqual(log["state"] as? String, "failed")
        XCTAssertEqual(log["trace_id"] as? String, "failure-trace")
        XCTAssertNil(log["token"])
    }

    func testParseContentListRetainsCaptionlessFiguresLinksCaptionsAndSkipsTinyIcons() throws {
        let mineruDir = root.appendingPathComponent("papers/p1/mineru")
        try FileManager.default.createDirectory(at: mineruDir.appendingPathComponent("images"), withIntermediateDirectories: true)
        let contentListURL = mineruDir.appendingPathComponent("doc_content_list.json")
        let items: [[String: Any]] = [
            // Tiny decorative icon (<25x25) without caption: should be skipped.
            ["type": "image", "page_idx": 0, "bbox": [63, 336, 85, 351], "img_path": "images/icon.jpg", "image_caption": []],
            // Captionless structure image on page 4: should be retained with empty caption.
            ["type": "image", "page_idx": 4, "bbox": [290, 279, 448, 345], "img_path": "images/struct.jpg", "image_caption": []],
            // Captionless figure followed by paragraph caption "Fig. 4 | ...": should be retained and linked.
            ["type": "image", "page_idx": 5, "bbox": [132, 58, 870, 884], "img_path": "images/fig4.jpg", "image_caption": []],
            ["type": "text", "page_idx": 5, "bbox": [60, 892, 480, 943], "text": "Fig. 4 | Ligand space visualization."],
            // Multi-panel figure group on page 10 ("a", empty, empty, "d Fig. 7 | ..."): all 4 retained and middle panels linked.
            ["type": "image", "page_idx": 10, "bbox": [151, 60, 836, 183], "img_path": "images/fig7a.jpg", "image_caption": ["a"]],
            ["type": "image", "page_idx": 10, "bbox": [151, 181, 811, 362], "img_path": "images/fig7b.jpg", "image_caption": []],
            ["type": "image", "page_idx": 10, "bbox": [147, 365, 858, 536], "img_path": "images/fig7c.jpg", "image_caption": []],
            ["type": "image", "page_idx": 10, "bbox": [157, 546, 855, 700], "img_path": "images/fig7d.jpg", "image_caption": ["d", "Fig. 7 | Multistep retrosynthesis predictions."]]
        ]
        try JSONSerialization.data(withJSONObject: items).write(to: contentListURL)

        let blocks = try MinerUClient.parseContentList(at: contentListURL, dataRoot: root)
        let figures = blocks.filter { ($0["kind"] as? String) == "figure" }
        XCTAssertEqual(figures.count, 6)
        XCTAssertFalse(figures.contains { ($0["image_path"] as? String ?? "").contains("icon.jpg") })
        XCTAssertEqual(figures[0]["caption_original"] as? String, "")
        XCTAssertEqual(figures[1]["caption_original"] as? String, "Fig. 4")
        XCTAssertEqual(figures[2]["caption_original"] as? String, "a")
        XCTAssertEqual(figures[3]["caption_original"] as? String, "Fig. 7b")
        XCTAssertEqual(figures[4]["caption_original"] as? String, "Fig. 7c")
        XCTAssertTrue((figures[5]["caption_original"] as? String ?? "").contains("Fig. 7"))
    }

    func testParseContentListIngestsV2ChartAndMarkdownDetailsTables() throws {
        let mineruDir = root.appendingPathComponent("papers/p1/mineru")
        try FileManager.default.createDirectory(at: mineruDir.appendingPathComponent("images"), withIntermediateDirectories: true)
        let contentListURL = mineruDir.appendingPathComponent("exp1_content_list.json")
        let v1Items: [[String: Any]] = [
            ["type": "chart", "page_idx": 1, "bbox": [137, 70, 467, 318], "img_path": "images/chart1.jpg"]
        ]
        try JSONSerialization.data(withJSONObject: v1Items).write(to: contentListURL)

        let v2Pages: [[[String: Any]]] = [
            [],
            [
                [
                    "type": "chart",
                    "sub_type": "bar",
                    "bbox": [137, 70, 467, 318],
                    "content": [
                        "image_source": ["path": "images/chart1.jpg"],
                        "content": "| Category | Value |\n| :--- | :--- |\n| Hydrogenation | ~5200 |"
                    ]
                ]
            ]
        ]
        try JSONSerialization.data(withJSONObject: v2Pages).write(to: mineruDir.appendingPathComponent("exp1_content_list_v2.json"))

        let md = """
        <details>
        <summary>flowchart</summary>

        ```mermaid
        graph TD
          A --> B
        ```
        </details>

        <details>
        <summary>bar</summary>

        | Category | Value |
        | :--- | :--- |
        | Hydrogenation | ~5200 |
        </details>

        <details>
        <summary>bar_stacked</summary>

        | Coupling Type | Catalyst/Reagent | Z-score |
        | :--- | :--- | :--- |
        | Buchwald-Hartwig couplings | OMs RuPhos Pd G3 | Above-average (Red) |
        </details>
        """
        try Data(md.utf8).write(to: mineruDir.appendingPathComponent("exp1.md"))

        let blocks = try MinerUClient.parseContentList(at: contentListURL, dataRoot: root)
        let tables = blocks.filter { ($0["kind"] as? String) == "table" }
        XCTAssertEqual(tables.count, 2)
        XCTAssertTrue((tables[0]["table_html"] as? String ?? "").contains("Hydrogenation"))
        XCTAssertTrue((tables[0]["image_path"] as? String ?? "").contains("chart1.jpg"))
        XCTAssertTrue((tables[1]["table_html"] as? String ?? "").contains("OMs RuPhos Pd G3"))
    }

    func testSanitizeTableHTMLFixesColspanDriftAndStripsScripts() {
        let dirty = """
        <table><script>alert(1)</script><tr><td rowspan="2"></td><td colspan="4">5HT1B</td><td colspan="3">5HT2B</td><td colspan="2">ACM2</td></tr><tr><td>Top-1(↓)</td><td>Top-100(↓)</td><td>IntDiv(↑)</td><td>Top-1(↓)</td><td>Top-100(↓)</td><td>IntDiv(↑)</td><td>Top-1(↓)</td><td>Top-100(↓)</td><td>IntDiv(↑)</td></tr></table>
        """
        let clean = MinerUClient.sanitizeTableHTML(dirty)
        XCTAssertFalse(clean.contains("<script>"))
        XCTAssertTrue(clean.contains(#"<td colspan="3">5HT1B</td><td colspan="3">5HT2B</td><td colspan="3">ACM2</td>"#))
    }

    func testRunLocalPipelineHonorsCancellationWithInjectedSession() async throws {
        let localConfig = MinerUClient.Config(mode: "local", baseUrl: "", localUrl: "https://local.test", token: "", options: MinerUDefaultOptions())
        let task = Task {
            try await MinerUClient.runLocalPipeline(fileData: Data("%PDF-test".utf8), fileName: "test.pdf", config: localConfig, outputDir: root, session: session)
        }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled local MinerU task must throw CancellationError")
        } catch is CancellationError {
            // Expected
        }
    }
}
