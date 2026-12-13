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

    /// Semantic equivalence across repeated PDF exports whose `dataRepresentation()` timestamps change `payloadHash`.
    func matchesRequest(_ other: ChemistryScope) -> Bool {
        documentId == other.documentId &&
        documentRevision == other.documentRevision &&
        originalPages == other.originalPages &&
        serviceOrigin == other.serviceOrigin &&
        credentialRevision == other.credentialRevision &&
        (taskType ?? .pdf) == (other.taskType ?? .pdf) &&
        cropBounds == other.cropBounds
    }
}

struct ChemistryConsent: Codable, Sendable {
    var id: String
    var scope: ChemistryScope
    var enrichExperiments: Bool
    var confirmedAt: String
    var useVLMFallback: Bool? = nil

    enum CodingKeys: String, CodingKey {
        case id, scope, enrichExperiments, confirmedAt, useVLMFallback
    }

    private enum AltCodingKeys: String, CodingKey {
        case useVlmFallback
    }

    init(id: String, scope: ChemistryScope, enrichExperiments: Bool, confirmedAt: String, useVLMFallback: Bool? = nil) {
        self.id = id
        self.scope = scope
        self.enrichExperiments = enrichExperiments
        self.confirmedAt = confirmedAt
        self.useVLMFallback = useVLMFallback
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let alt = try decoder.container(keyedBy: AltCodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        scope = try container.decode(ChemistryScope.self, forKey: .scope)
        enrichExperiments = try container.decode(Bool.self, forKey: .enrichExperiments)
        confirmedAt = try container.decode(String.self, forKey: .confirmedAt)
        useVLMFallback = try container.decodeIfPresent(Bool.self, forKey: .useVLMFallback)
            ?? (try alt.decodeIfPresent(Bool.self, forKey: .useVlmFallback))
    }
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

struct ReactionParticipantLink: Codable, Hashable, Identifiable, Sendable {
    enum Role: String, Codable, CaseIterable, Sendable {
        case reactant, product, catalyst, ligand, reagent, solvent, additive
        var label: String {
            switch self {
            case .reactant: return "底物"
            case .product: return "产物"
            case .catalyst: return "催化剂"
            case .ligand: return "配体"
            case .reagent: return "试剂"
            case .solvent: return "溶剂"
            case .additive: return "添加剂"
            }
        }
    }
    var id: String
    var moleculeId: String?
    var label: String
    var name: String? = nil
    var role: Role
    var stoichiometry: String? = nil
}

enum ReactionDirection: String, Codable, CaseIterable, Sendable {
    case synthesis, retrosynthesis
}

struct ChemicalReaction: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var title: String
    var reactionType: String
    var summary: String
    var participants: [ReactionParticipantLink]
    var conditions: [String: String]
    var yieldText: String? = nil
    var selectivityText: String? = nil
    var procedureSummary: String? = nil
    var reactionSmiles: String? = nil
    var pageIndices: [Int] = []
    var blockIds: [String]
    var reviewState: ChemicalReviewState = .unreviewed
    var direction: ReactionDirection? = nil
    var routeId: String? = nil
    var stepOrder: Int? = nil
    var previousReactionIds: [String]? = nil
    var modelRank: Int? = nil
    var confidenceText: String? = nil
    var unverifiedConditions: [String]? = nil

    var linkedMoleculeIds: [String] {
        Array(Set(participants.compactMap(\.moleculeId))).sorted()
    }
}

struct PaperReactionAnalysis: Codable, Sendable {
    var documentId: String
    var documentRevision: String
    var model: String
    var reactions: [ChemicalReaction]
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
    var metadata: [String: String]? = nil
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
