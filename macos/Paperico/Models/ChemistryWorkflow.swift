import Foundation

struct ChemistryRecommendation: Codable, Sendable {
    enum Decision: String, Codable, Sendable { case recommend, uncertain, notRecommended }
    var documentId: String
    var documentRevision: String
    var decision: Decision
    var reasons: [String]
    var blockIds: [String]
    var suggestedPages: [Int]
    var model: String
    var createdAt: String
}

struct ChemistryScope: Codable, Hashable, Sendable {
    var documentId: String
    var documentRevision: String
    var payloadHash: String
    var originalPages: [Int]
    var serviceOrigin: String
    var credentialRevision: String
    var taskType: ChemClient.TaskType? = nil
    var cropBounds: [Double]? = nil
}

struct ChemistryConsent: Codable, Sendable {
    var id: String
    var scope: ChemistryScope
    var enrichExperiments: Bool
    var confirmedAt: String
}

struct ChemistryJob: Codable, Identifiable, Sendable {
    enum State: String, Codable, Sendable {
        case prepared, creating, submissionUnknown, uploading, pending, running, downloading, enriching
        case completed, failed, stopped
        var label: String {
            switch self {
            case .prepared: return "等待提交"
            case .creating: return "正在创建任务"
            case .submissionUnknown: return "提交结果待核实"
            case .uploading: return "正在上传"
            case .pending: return "云端排队中"
            case .running: return "正在识别结构"
            case .downloading: return "正在下载结果"
            case .enriching: return "正在关联实验"
            case .completed: return "已完成"
            case .failed: return "任务失败"
            case .stopped: return "已停止本地等待"
            }
        }
        var terminal: Bool { [.completed, .failed, .submissionUnknown].contains(self) }
    }
    func recoveredAfterInterruption() -> ChemistryJob {
        var value = self
        if value.state == .creating && value.taskId == nil {
            value.state = .submissionUnknown
            value.error = "创建请求的响应未保存，请核实平台任务后重新确认。"
        }
        return value
    }
    var canResume: Bool {
        state != .completed && state != .submissionUnknown && (state != .failed || (taskId != nil && remoteTerminalFailure != true))
    }
    var id: String
    var paperId: String
    var consent: ChemistryConsent
    var taskId: String?
    var upload: ChemClient.Upload?
    var state: State
    var resultURL: URL?
    var remoteTerminalFailure: Bool? = nil
    var error: String?
    var createdAt: String
    var updatedAt: String
}

struct PaperExperiment: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case chemical, computational }
    var id: String
    var title: String
    var kind: Kind
    var description: String
    var conditions: [String: String]
    var outcomes: [String: String]
    var blockIds: [String]
    var moleculeIds: [String]
    var reaction: String?
    var reviewState: ChemicalReviewState
}

struct PaperExperimentAnalysis: Codable, Sendable {
    var documentId: String
    var documentRevision: String
    var model: String
    var experiments: [PaperExperiment]
    var createdAt: String
}

struct LiteratureRelation: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case molecule, method, domain, reaction, upstream
        var label: String {
            switch self {
            case .molecule: return "共享分子"
            case .method: return "共享方法"
            case .domain: return "共享领域"
            case .reaction: return "相关反应"
            case .upstream: return "上下游联系"
            }
        }
    }
    var id: String
    var fromPaperId: String
    var toPaperId: String
    var kind: Kind
    var explanation: String
    var fromBlockIds: [String]
    var toBlockIds: [String]
    var inferred: Bool
    var reviewState: ChemicalReviewState
}

enum ChemistryPageSelection {
    static func parse(_ text: String, pageCount: Int) throws -> [Int] {
        guard pageCount > 0, text.count <= 4000 else { throw PipelineError("PDF 页数或选择范围无效。") }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return Array(0..<pageCount) }
        var selected = Set<Int>()
        for fragment in text.replacingOccurrences(of: "，", with: ",").split(separator: ",", omittingEmptySubsequences: false) {
            let parts = fragment.trimmingCharacters(in: .whitespaces).split(separator: "-", omittingEmptySubsequences: false)
            guard (1...2).contains(parts.count), let start = Int(parts[0]), start > 0,
                  let end = parts.count == 1 ? start : Int(parts[1]), end >= start, end <= pageCount else {
                throw PipelineError("页码范围无效，请使用 1,3-5 这样的格式。")
            }
            selected.formUnion((start...end).map { $0 - 1 })
        }
        return selected.sorted()
    }
}
