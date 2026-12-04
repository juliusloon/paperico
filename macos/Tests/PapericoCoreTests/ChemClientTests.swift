import XCTest
@testable import PapericoCore

private final class ChemTransportProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url!.host!
        var status = 200
        var headers: [String: String] = [:]
        let body: String
        switch host {
        case "quota.test":
            status = 403
            body = #"{"error":{"code":"quota_exceeded","message":"quota exceeded https://upload.test/?signature=secret sk-never-print-this"}}"#
        case "busy.test":
            status = 429
            headers["Retry-After"] = "17"
            body = #"{"error":{"code":"rate_limit_exceeded"}}"#
        case "gateway.test":
            body = #"{"success":false,"msgCode":"A0211","msg":"expired"}"#
        case "upload.test":
            let valid = request.httpMethod == "PUT"
                && request.value(forHTTPHeaderField: "Content-Type") == "application/octet-stream"
                && request.value(forHTTPHeaderField: "X-Upload") == "signed-value"
                && request.value(forHTTPHeaderField: "Authorization") == nil
            status = valid ? 204 : 403
            body = ""
        case "result.test":
            status = request.value(forHTTPHeaderField: "Authorization") == nil ? 200 : 403
            body = #"{"smiles_expanded":"CCO","missing_abbrs":[],"error":null}"#
        default:
            if request.httpMethod == "POST" {
                status = 202
                body = #"{"task_id":"job_123","status":"waiting-file","files":[{"upload":{"url":"https://upload.test/a","headers":{"Content-Type":"application/octet-stream","X-Upload":"signed-value"}}}]}"#
            } else {
                body = #"{"task_id":"job_123","state":"completed","apicall_mol_url":"https://result.test/a"}"#
            }
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class ChemClientTests: XCTestCase {
    private var session: URLSession!

    override func setUp() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ChemTransportProtocol.self]
        session = URLSession(configuration: configuration)
    }

    override func tearDown() { session.invalidateAndCancel() }

    private func client(_ host: String = "api.test") -> ChemClient {
        ChemClient(configuration: .init(baseURL: "https://\(host)", token: "test-token"), session: session)
    }

    func testAcceptedCreationSignedUploadAndCDNWithoutToken() async throws {
        let client = client()
        let receipt = try await client.create(type: .pdf, fileName: "a.pdf", data: Data("%PDF-sample".utf8))
        XCTAssertEqual(receipt.taskId, "job_123")
        let upload = try XCTUnwrap(receipt.files?.first?.upload)
        try await client.upload(Data("%PDF-sample".utf8), receipt: upload)
        let status = try await client.status(taskId: receipt.taskId)
        XCTAssertTrue(status.isTerminal)
        let result = try await client.result(at: XCTUnwrap(status.apicallMolUrl))
        XCTAssertEqual(result.molecules.first?.smilesExpanded, "CCO")
    }

    func testFullTextAndFlatResultsPreserveDifferentShapes() throws {
        let full = Data(#"{"molecules":[{"mol_id":"mol_1","mol_idt":"1a","page_idx":0,"bbox_normalized":[0.1,0.2,0.3,0.4],"smiles_expanded":"CCO","unknown":"kept in raw"}]}"#.utf8)
        let result = try ChemClient.parseResult(full)
        XCTAssertEqual(result.molecules.first?.molIdt, "1a")
        XCTAssertEqual(result.molecules.first?.bboxNormalized, [0.1, 0.2, 0.3, 0.4])
        XCTAssertEqual(result.rawData, full)
        XCTAssertEqual(try ChemClient.parseResult(Data(#"{"molecules":[]}"#.utf8)).molecules.count, 0)
        let flat = try ChemClient.parseResult(Data(#"{"error":"unrecognized","missing_abbrs":["PG"]}"#.utf8))
        XCTAssertEqual(flat.molecules.first?.error, "unrecognized")
        XCTAssertEqual(flat.molecules.first?.missingAbbrs, ["PG"])
        XCTAssertThrowsError(try ChemClient.parseResult(Data("{}".utf8)))
    }

    func testErrorsKeepRetryInformationAndRedactSecrets() async throws {
        do {
            _ = try await client("quota.test").status(taskId: "job_1")
            XCTFail("Quota rejection must be surfaced")
        } catch let error as ChemAPIError {
            XCTAssertEqual(error.code, "quota_exceeded")
            XCTAssertFalse(error.localizedDescription.contains("signature"))
            XCTAssertFalse(error.localizedDescription.contains("sk-never"))
        }
        do {
            _ = try await client("busy.test").status(taskId: "job_1")
            XCTFail("Rate limit must retain its retry delay")
        } catch let error as ChemAPIError { XCTAssertEqual(error.retryAfter, 17) }
        do {
            _ = try await client("gateway.test").status(taskId: "job_1")
            XCTFail("Business-level authentication errors must be surfaced")
        } catch let error as ChemAPIError { XCTAssertEqual(error.code, "A0211") }
    }
}
