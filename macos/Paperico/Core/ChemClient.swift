import Foundation
import CryptoKit

struct ChemAPIError: LocalizedError, Sendable {
    let statusCode: Int
    let code: String
    let retryAfter: TimeInterval?
    let message: String
    var errorDescription: String? { "化学服务请求失败（\(statusCode)，\(code)）。\(message)" }
}

/// MinerU.Chem v1 is separate from the general v4 document parser.
struct ChemClient: Sendable {
    enum TaskType: String, Codable, Hashable, Sendable {
        case pdf = "pdf_fullpipeline"
        case molecule = "mol_rec"
    }

    struct Configuration: Sendable {
        var baseURL = "https://mineru.net"
        var token: String

        var accountIdentity: String {
            guard !token.isEmpty else { return "unconfigured" }
            return "account-" + SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
        }

        func endpoint(_ path: String) throws -> URL {
            let root = try ServiceURL.endpoint(base: baseURL, path: "")
            guard root.user == nil, root.password == nil, root.query == nil, root.fragment == nil,
                  root.path.isEmpty || root.path == "/" else {
                throw PipelineError("化学服务地址应填写服务根地址，例如 https://mineru.net。")
            }
            return try ServiceURL.endpoint(base: baseURL, path: path)
        }
    }

    struct Upload: Codable, Sendable {
        let url: URL
        let headers: [String: String]?
        let expiresAt: Double?
    }

    struct FileReceipt: Codable, Sendable {
        let fileId: String?
        let fileName: String?
        let status: String?
        let upload: Upload?
    }

    struct CreatedTask: Codable, Sendable {
        let taskId: String
        let status: String?
        let files: [FileReceipt]?
    }

    struct RemoteFailure: Codable, Sendable {
        let code: String?
        let message: String?
    }

    struct TaskStatus: Codable, Sendable {
        let taskId: String
        let state: String
        let apicallMolUrl: URL?
        let error: RemoteFailure?

        var isTerminal: Bool { ["completed", "failed", "canceled"].contains(state) }
    }

    struct Molecule: Codable, Hashable, Sendable {
        var molId: String?
        var molIdt: String?
        var pageIdx: Int?
        var bboxNormalized: [Double]?
        var smilesExpanded: String?
        var smilesUnexpanded: String?
        var molBlock: String?
        var svg: String?
        var missingAbbrs: [String]?
        var molvisAvailable: Bool?
        var error: String?
    }

    struct RawReactionComponent: Codable, Hashable, Sendable {
        var moleculeRef: String?
        var molId: String?
        var label: String?
        var role: String?
    }

    struct RawReaction: Codable, Hashable, Sendable {
        var reactionId: String?
        var schemeIndex: Int?
        var pageIdx: Int?
        var bboxNormalized: [Double]?
        var reactants: [RawReactionComponent]?
        var products: [RawReactionComponent]?
        var conditions: [String: String]?
        var yieldText: String?
    }

    struct Result: Sendable {
        let molecules: [Molecule]
        let reactions: [RawReaction]
        let rawData: Data
        init(molecules: [Molecule], reactions: [RawReaction] = [], rawData: Data) {
            self.molecules = molecules
            self.reactions = reactions
            self.rawData = rawData
        }
    }

    struct Probe: Sendable {
        let authenticated: Bool
        let accessLevel: String
        let pagesProcessed: Int?
        let filesProcessed: Int?
        let jobsCreated: Int?
        let maxConcurrentJobs: Int?
    }

    let configuration: Configuration
    var session: URLSession = .shared

    func probe() async throws -> Probe {
        let data = try await apiRequest(path: "/api/v1/usage")
        struct Current: Decodable {
            let pagesProcessed: Int?
            let filesProcessed: Int?
            let jobsCreated: Int?
        }
        struct Limits: Decodable { let maxConcurrentJobs: Int? }
        struct Usage: Decodable {
            let accessLevel: String
            let current: Current?
            let limits: Limits?
        }
        let usage = try Self.decoder().decode(Usage.self, from: data)
        return Probe(authenticated: usage.accessLevel == "registered", accessLevel: usage.accessLevel,
            pagesProcessed: usage.current?.pagesProcessed, filesProcessed: usage.current?.filesProcessed,
            jobsCreated: usage.current?.jobsCreated, maxConcurrentJobs: usage.limits?.maxConcurrentJobs)
    }

    /// Consent is enforced by the task coordinator before this transport is invoked.
    func create(type: TaskType, fileName: String, data: Data, pageRange: String? = nil) async throws -> CreatedTask {
        guard !data.isEmpty else { throw PipelineError("所选化学解析文件为空。") }
        guard type != .molecule || pageRange == nil else {
            throw PipelineError("结构图片识别不支持页码范围。")
        }
        struct File: Encodable {
            let fileName: String
            let bytes: Int
            let sha256sum: String
            let pageRange: String?
        }
        struct Payload: Encodable { let type: TaskType; let files: [File] }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let file = File(fileName: URL(fileURLWithPath: fileName).lastPathComponent,
            bytes: data.count, sha256sum: hash, pageRange: pageRange)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let body = try encoder.encode(Payload(type: type, files: [file]))
        let response = try await apiRequest(path: "/api/v1/chem/tasks", method: "POST", body: body)
        let created = try Self.decoder().decode(CreatedTask.self, from: response)
        guard !created.taskId.isEmpty else { throw PipelineError("化学服务未返回任务 ID。", .mineruSubmitFailed) }
        return created
    }

    func upload(_ data: Data, receipt: Upload) async throws {
        try Task.checkCancellation()
        guard receipt.url.scheme == "https", receipt.url.host != nil else {
            throw PipelineError("化学服务返回的上传地址无效。", .mineruSubmitFailed)
        }
        if let deadline = receipt.expiresAt, Date().timeIntervalSince1970 >= deadline {
            throw PipelineError("化学文件上传窗口已过期。", .mineruSubmitFailed)
        }
        var request = URLRequest(url: receipt.url)
        request.httpMethod = "PUT"
        request.timeoutInterval = 600
        for (header, value) in receipt.headers ?? [:] {
            // Only provider-supplied upload headers belong on the presigned request.
            request.setValue(value, forHTTPHeaderField: header)
        }
        request.httpBody = data
        let (_, response) = try await session.data(for: request)
        try Self.validate(response, body: Data())
    }

    func status(taskId: String) async throws -> TaskStatus {
        guard !taskId.isEmpty, taskId.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }) else { throw PipelineError("化学任务 ID 无效。") }
        let data = try await apiRequest(path: "/api/v1/chem/tasks/\(taskId)")
        return try Self.decoder().decode(TaskStatus.self, from: data)
    }

    func result(at url: URL) async throws -> Result {
        guard url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else {
            throw PipelineError("化学结果地址无效。", .mineruParseFailed)
        }
        // CDN requests are deliberately constructed independently of apiRequest.
        var request = URLRequest(url: url)
        request.timeoutInterval = 120
        let (data, response) = try await session.data(for: request)
        try Self.validate(response, body: data)
        return try Self.parseResult(data)
    }

    static func parseResult(_ data: Data) throws -> Result {
        let object = try JSONSerialization.jsonObject(with: data)
        guard let dictionary = object as? [String: Any] else {
            throw PipelineError("化学结果应为 JSON 对象。", .jsonParseFailed)
        }
        let molecules: [Molecule]
        if dictionary["molecules"] != nil {
            struct FullText: Decodable { let molecules: [Molecule] }
            molecules = try decoder().decode(FullText.self, from: data).molecules
        } else {
            let supported = ["smiles_expanded", "smiles_unexpanded", "mol_block", "svg", "missing_abbrs", "error"]
            guard supported.contains(where: { dictionary[$0] != nil }) else {
                throw PipelineError("化学结果缺少可识别的分子字段。", .jsonParseFailed)
            }
            molecules = [try decoder().decode(Molecule.self, from: data)]
        }
        let reactions: [RawReaction] = (try? {
            if dictionary["reaction_summary_list"] != nil {
                struct Wrapper: Decodable { let reactionSummaryList: [RawReaction] }
                return try decoder().decode(Wrapper.self, from: data).reactionSummaryList
            } else if dictionary["reactions"] != nil {
                struct Wrapper: Decodable { let reactions: [RawReaction] }
                return try decoder().decode(Wrapper.self, from: data).reactions
            }
            return []
        }()) ?? []
        return Result(molecules: molecules, reactions: reactions, rawData: data)
    }

    private func apiRequest(path: String, method: String = "GET", body: Data? = nil) async throws -> Data {
        try Task.checkCancellation()
        guard !configuration.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PipelineError("请先配置 MinerU.Chem Token。", .mineruNotConfigured)
        }
        var request = URLRequest(url: try configuration.endpoint(path))
        request.httpMethod = method
        request.timeoutInterval = 120
        request.setValue("Bearer \(configuration.token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (data, response) = try await session.data(for: request)
        try Self.validate(response, body: data)
        return data
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    private static func validate(_ response: URLResponse, body: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw PipelineError("化学服务响应无效。") }
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        guard !(200..<300).contains(http.statusCode) || object["success"] as? Bool == false else { return }
        let error = object["error"] as? [String: Any] ?? [:]
        let code = error["code"] as? String ?? object["msgCode"] as? String ?? "http_error"
        let message = error["message"] as? String ?? object["msg"] as? String ?? "请检查连接与账户状态。"
        let retryAfter = retryDelay(http.value(forHTTPHeaderField: "Retry-After"))
        let sanitized = message
            .replacingOccurrences(of: #"https?://\S+"#, with: "[服务地址]", options: .regularExpression)
            .replacingOccurrences(of: #"sk-[A-Za-z0-9_-]+"#, with: "[凭据]", options: .regularExpression)
        throw ChemAPIError(statusCode: http.statusCode, code: code, retryAfter: retryAfter,
                           message: String(sanitized.prefix(300)))
    }

    private static func retryDelay(_ value: String?) -> TimeInterval? {
        guard let value else { return nil }
        if let seconds = Double(value), seconds.isFinite { return max(0, seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
        return formatter.date(from: value).map { max(0, $0.timeIntervalSinceNow) }
    }
}
