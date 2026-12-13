import Foundation

enum SourceDocumentRole: String, Codable, Sendable { case main, supplement, data }

struct SourceDocument: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var paperId: String
    var role: SourceDocumentRole
    var originalFileName: String
    var relativePath: String
    var contentHash: String
    var revision: String
    var pageCount: Int?
    var createdAt: String
}

struct DocumentSnapshot: Codable, Sendable {
    let document: SourceDocument
    let parseRevision: String
    let sourceRelativePath: String
    let blocksRelativePath: String
    let createdAt: String
}

/// Coordinates are page-relative, top-left origin, with both axes in 0...1.
struct EvidenceRegion: Codable, Hashable, Sendable {
    let pageIndex: Int
    let bounds: [Double]?

    init(pageIndex: Int, bounds: [Double]? = nil) throws {
        guard pageIndex >= 0 else { throw PipelineError("证据页码无效。", .jsonParseFailed) }
        if let bounds {
            guard bounds.count == 4, bounds.allSatisfy({ $0.isFinite && (0...1).contains($0) }),
                  bounds[0] < bounds[2], bounds[1] < bounds[3] else {
                throw PipelineError("证据区域坐标无效。", .jsonParseFailed)
            }
        }
        self.pageIndex = pageIndex
        self.bounds = bounds
    }

    private enum CodingKeys: String, CodingKey { case pageIndex, bounds }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(pageIndex: values.decode(Int.self, forKey: .pageIndex),
                      bounds: values.decodeIfPresent([Double].self, forKey: .bounds))
    }
}

struct SourceEvidence: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var paperId: String
    var documentId: String
    var documentRevision: String
    var parseRevision: String?
    var region: EvidenceRegion?
    var blockId: String?
    var quote: String
    var tableId: String?
    var rowIndex: Int?
    var column: String?
    var quoteHash: String
}

enum ChemicalFieldOrigin: String, Codable, Sendable {
    case provider, paperText, model, computed, externalDatabase, manual
}

enum ChemicalReviewState: String, Codable, CaseIterable, Sendable {
    case unreviewed, accepted, rejected, conflict, stale

    var label: String {
        switch self {
        case .unreviewed: return "未核对"
        case .accepted: return "已核对"
        case .rejected: return "已驳回"
        case .conflict: return "有冲突"
        case .stale: return "待重新核对"
        }
    }
}

struct ChemicalField: Codable, Hashable, Sendable {
    var value: String
    var rawValue: String
    var unit: String?
    var origin: ChemicalFieldOrigin
    var evidenceIds: [String]
    var reviewState: ChemicalReviewState = .unreviewed
    var missingReason: String?
}

struct MoleculeOccurrence: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var documentId: String
    var documentRevision: String
    var providerJobId: String
    var providerMoleculeId: String?
    var label: String
    var smilesExpanded: String
    var smilesUnexpanded: String
    var molBlock: String
    var svg: String?
    var evidenceId: String
    var entityId: String?
    var entityRevision: String?
    var computedStructure: ChemicalStructure? = nil
    var labelOrigin: ChemicalFieldOrigin? = nil
    var name: ChemicalField? = nil
    var role: String? = nil
    var experimentalHandling: ChemicalField? = nil
    var handlingBlockIds: [String]? = nil
    var reviewState: ChemicalReviewState = .unreviewed
    var structureSource: String? = nil
    var structureConflict: String? = nil
    var fragmentCount: Int? = nil
    var isMultiCoreMixture: Bool? = nil
    var parentCanonicalSmiles: String? = nil
    var parentInchiKey: String? = nil
    var hasPlaceholderAtom: Bool? = nil
}

struct ReactionParticipant: Codable, Hashable, Identifiable, Sendable {
    enum Role: String, Codable, Sendable { case reactant, product, reagent, catalyst, solvent, unknown }
    var id: String
    var occurrenceId: String?
    var label: String
    var role: Role
    var evidenceIds: [String]
}

struct ReactionStep: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var label: String
    var participants: [ReactionParticipant]
    var previousStepIds: [String]
    var evidenceIds: [String]
    var reactionSmiles: String?
    var reviewState: ChemicalReviewState = .unreviewed
}

struct ReactionRecord: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var label: String
    var steps: [ReactionStep]
    var evidenceIds: [String]
    var reviewState: ChemicalReviewState = .unreviewed
}

struct ProcedureStep: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var order: Int
    var operation: ChemicalField
}

struct ExperimentOutcome: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var participantId: String?
    var value: ChemicalField
    var measurementType: String
}

struct ExperimentRecord: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var stepIds: [String]
    var label: String
    var conditions: [String: ChemicalField]
    var outcomes: [ExperimentOutcome]
    var procedure: [ProcedureStep]
    var evidenceIds: [String]
    var reviewState: ChemicalReviewState = .unreviewed
}

struct ChemistryRevision: Codable, Sendable {
    var id: String
    var documentId: String
    var documentRevision: String
    var providerJobId: String
    var molecules: [MoleculeOccurrence]
    var reactions: [ReactionRecord]
    var experiments: [ExperimentRecord]
    var evidence: [SourceEvidence]
    var createdAt: String
}

struct MoleculeEntity: Codable, Sendable, Identifiable {
    var id: String
    var revision: String
    var structure: ChemicalStructure
    var redirectedTo: String?
    var createdAt: String
}
