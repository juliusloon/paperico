import Foundation
import CryptoKit

extension PaperLibrary {
    func chemistryRevisions(paperId: String) throws -> [ChemistryRevision] {
        guard paper(id: paperId) != nil else { throw PipelineError("论文不存在或已移入回收站。") }
        let directory = paperDir(paperId).appendingPathComponent("chem", isDirectory: true)
        let current: [String: String] = try LibraryFiles.readJSON(
            directory.appendingPathComponent("current.json"), decoder: chemistryDecoder()) ?? [:]
        return try current.sorted { $0.key < $1.key }.map { _, revision in
            try validateChemistryId(revision)
            let file = directory.appendingPathComponent("revisions/\(revision)/manifest.json")
            guard let value: ChemistryRevision = try LibraryFiles.readJSON(file, decoder: chemistryDecoder()) else {
                throw PipelineError("化学结果缺少对应版本，可重新解析恢复。", .storageFailed)
            }
            return value
        }
    }

    /// Register computable structures by canonical SMILES before publishing occurrence references.
    func registerChemicalStructure(_ structure: ChemicalStructure) throws -> MoleculeEntity? {
        guard structure.computable,
              structure.isMultiCoreMixture != true,
              structure.hasPlaceholderAtom != true,
              structure.structureConflict == nil,
              let canonical = structure.canonicalSmiles,
              !canonical.isEmpty else { return nil }
        let file = dataRoot.appendingPathComponent("knowledge/entities.json")
        var entities: [MoleculeEntity] = try LibraryFiles.readJSON(file, decoder: chemistryDecoder()) ?? []
        if let existing = entities.first(where: {
            $0.redirectedTo == nil && $0.structure.canonicalSmiles == canonical && $0.structure.version == structure.version
        }) { return existing }
        let revision = SHA256.hash(data: Data((structure.version + "\n" + canonical).utf8))
            .map { String(format: "%02x", $0) }.joined()
        let entity = MoleculeEntity(id: UUID().uuidString.lowercased(), revision: revision,
            structure: structure, createdAt: Self.now())
        entities.append(entity)
        try LibraryFiles.writeJSON(entities, to: file, encoder: chemistryEncoder())
        return entity
    }

    func chemicalEntity(id: String) throws -> MoleculeEntity? {
        let entities: [MoleculeEntity] = try LibraryFiles.readJSON(
            dataRoot.appendingPathComponent("knowledge/entities.json"), decoder: chemistryDecoder()) ?? []
        return entities.first { $0.id == id }
    }

    func setMoleculeReview(paperId: String, occurrenceId: String, state: ChemicalReviewState) throws {
        guard state == .accepted || state == .unreviewed || state == .rejected else {
            throw PipelineError("请选择有效的核对状态。")
        }
        guard var revision = try chemistryRevisions(paperId: paperId).first(where: {
            $0.molecules.contains { $0.id == occurrenceId }
        }), let position = revision.molecules.firstIndex(where: { $0.id == occurrenceId }) else {
            throw PipelineError("未找到对应分子记录。")
        }
        let previousId = revision.id
        let raw = try Data(contentsOf: paperDir(paperId)
            .appendingPathComponent("chem/revisions/\(previousId)/raw.json"))
        revision.id = UUID().uuidString.lowercased()
        revision.createdAt = Self.now()
        revision.molecules[position].reviewState = state
        try saveChemistryRevision(revision, rawData: raw, paperId: paperId)
    }

    func setMoleculeIdentity(paperId: String, occurrenceId: String, label: String, name: String, origin: ChemicalFieldOrigin = .manual) throws {
        guard label.count <= 200, name.count <= 500,
              var revision = try chemistryRevisions(paperId: paperId).first(where: { $0.molecules.contains { $0.id == occurrenceId } }),
              let index = revision.molecules.firstIndex(where: { $0.id == occurrenceId }) else { throw PipelineError("分子标识无效。") }
        let raw = try Data(contentsOf: paperDir(paperId).appendingPathComponent("chem/revisions/\(revision.id)/raw.json"))
        revision.id = UUID().uuidString.lowercased()
        revision.createdAt = Self.now()
        revision.molecules[index].label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        revision.molecules[index].labelOrigin = origin
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        revision.molecules[index].name = value.isEmpty ? nil : ChemicalField(value: value, rawValue: value, origin: origin,
            evidenceIds: [revision.molecules[index].evidenceId])
        revision.molecules[index].reviewState = .unreviewed
        try saveChemistryRevision(revision, rawData: raw, paperId: paperId)
    }

    func splitMoleculeOccurrence(paperId: String, occurrenceId: String, keptSmiles: String, structure: ChemicalStructure) throws {
        guard structure.computable,
              let canonical = structure.canonicalSmiles,
              !canonical.isEmpty,
              var revision = try chemistryRevisions(paperId: paperId).first(where: { $0.molecules.contains { $0.id == occurrenceId } }),
              let index = revision.molecules.firstIndex(where: { $0.id == occurrenceId }) else {
            throw PipelineError("无法将多片段分子拆分为有效的单一结构。")
        }
        let raw = try Data(contentsOf: paperDir(paperId).appendingPathComponent("chem/revisions/\(revision.id)/raw.json"))
        let entity = try registerChemicalStructure(structure)
        revision.id = UUID().uuidString.lowercased()
        revision.createdAt = Self.now()
        revision.molecules[index].smilesExpanded = keptSmiles
        revision.molecules[index].molBlock = structure.molBlock ?? revision.molecules[index].molBlock
        revision.molecules[index].computedStructure = structure
        revision.molecules[index].entityId = entity?.id
        revision.molecules[index].entityRevision = entity?.revision
        revision.molecules[index].reviewState = .unreviewed
        revision.molecules[index].structureSource = "manual_split"
        revision.molecules[index].structureConflict = nil
        revision.molecules[index].fragmentCount = structure.fragmentCount ?? 1
        revision.molecules[index].isMultiCoreMixture = false
        revision.molecules[index].parentCanonicalSmiles = structure.parentCanonicalSmiles
        revision.molecules[index].parentInchiKey = structure.parentInchiKey
        revision.molecules[index].hasPlaceholderAtom = structure.hasPlaceholderAtom
        try saveChemistryRevision(revision, rawData: raw, paperId: paperId)
    }

    func applyMoleculeEnrichments(paperId: String, documentId: String,
                                  enrichments: [ChemistryAnalysis.MoleculeEnrichment]) throws {
        guard !enrichments.isEmpty,
              var revision = try chemistryRevisions(paperId: paperId).first(where: { $0.documentId == documentId }) else { return }
        let raw = try Data(contentsOf: paperDir(paperId).appendingPathComponent("chem/revisions/\(revision.id)/raw.json"))
        let byId = Dictionary(enrichments.map { ($0.moleculeId, $0) }, uniquingKeysWith: { _, latest in latest })
        var changed = false
        for index in revision.molecules.indices {
            guard let item = byId[revision.molecules[index].id] else { continue }
            if let name = item.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
               revision.molecules[index].name?.origin != .manual {
                revision.molecules[index].name = ChemicalField(
                    value: name, rawValue: name, origin: .model,
                    evidenceIds: [revision.molecules[index].evidenceId]
                )
                changed = true
            }
            if let role = item.role?.trimmingCharacters(in: .whitespacesAndNewlines), !role.isEmpty {
                revision.molecules[index].role = role
                changed = true
            }
            if let handling = item.experimentalHandling?.trimmingCharacters(in: .whitespacesAndNewlines), !handling.isEmpty {
                revision.molecules[index].experimentalHandling = ChemicalField(
                    value: handling, rawValue: handling, origin: .model,
                    evidenceIds: [revision.molecules[index].evidenceId]
                )
                changed = true
            }
            if !item.blockIds.isEmpty {
                revision.molecules[index].handlingBlockIds = item.blockIds
                changed = true
            }
        }
        guard changed else { return }
        revision.id = UUID().uuidString.lowercased()
        revision.createdAt = Self.now()
        try saveChemistryRevision(revision, rawData: raw, paperId: paperId)
    }

    /// Immutable revision files are published by a single atomic current-pointer update.
    func saveChemistryRevision(_ revision: ChemistryRevision, rawData: Data, paperId: String) throws {
        guard paper(id: paperId) != nil else { throw PipelineError("论文不存在或已移入回收站。") }
        try validateChemistryId(revision.id)
        guard let document = try sourceDocuments(paperId: paperId).first(where: { $0.id == revision.documentId }),
              document.revision == revision.documentRevision else {
            throw PipelineError("化学结果对应的源文档已经变化，请重新核对。", .storageFailed)
        }
        let evidenceIds = Set(revision.evidence.map(\.id))
        guard evidenceIds.count == revision.evidence.count,
              Set(revision.molecules.map(\.id)).count == revision.molecules.count,
              revision.evidence.allSatisfy({ $0.paperId == paperId && $0.documentId == document.id
                  && $0.documentRevision == document.revision }),
              revision.molecules.allSatisfy({ evidenceIds.contains($0.evidenceId)
                  && $0.documentId == document.id && $0.documentRevision == document.revision }) else {
            throw PipelineError("化学记录与原文证据不一致。", .jsonParseFailed)
        }
        let directory = paperDir(paperId).appendingPathComponent("chem", isDirectory: true)
        let version = directory.appendingPathComponent("revisions/\(revision.id)", isDirectory: true)
        let manifest = version.appendingPathComponent("manifest.json")
        let encoded = try chemistryEncoder().encode(revision)
        if FileManager.default.fileExists(atPath: manifest.path) {
            guard try Data(contentsOf: manifest) == encoded,
                  try Data(contentsOf: version.appendingPathComponent("raw.json")) == rawData else {
                throw PipelineError("已有化学结果版本不可覆盖，请保存新版本。", .storageFailed)
            }
        } else {
            try LibraryFiles.writeData(rawData, to: version.appendingPathComponent("raw.json"))
            try LibraryFiles.writeData(encoded, to: manifest)
        }
        let pointer = directory.appendingPathComponent("current.json")
        var current: [String: String] = try LibraryFiles.readJSON(pointer, decoder: chemistryDecoder()) ?? [:]
        current[document.id] = revision.id
        try LibraryFiles.writeJSON(current, to: pointer, encoder: chemistryEncoder())
        if var analysis = try reactionAnalysis(paperId: paperId, documentId: document.id) {
            let available = Set(revision.molecules.map(\.id))
            var changed = false
            for index in analysis.reactions.indices {
                if !Set(analysis.reactions[index].linkedMoleculeIds).isSubset(of: available) {
                    analysis.reactions[index].reviewState = .stale
                    changed = true
                }
            }
            if changed { try saveReactionAnalysis(analysis, paperId: paperId) }
        }
    }

    private func validateChemistryId(_ id: String) throws {
        guard !id.isEmpty, id.count <= 128, id.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }) else { throw PipelineError("化学记录版本 ID 无效。") }
    }

    func chemistryEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    func chemistryDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }
}
