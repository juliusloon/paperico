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

    /// Register exact, fully specified structures before publishing occurrence references.
    func registerChemicalStructure(_ structure: ChemicalStructure) throws -> MoleculeEntity? {
        guard structure.computable, let canonical = structure.canonicalSmiles,
              structure.unspecifiedStereoCenters == 0 else { return nil }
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

    func setMoleculeIdentity(paperId: String, occurrenceId: String, label: String, name: String) throws {
        guard label.count <= 200, name.count <= 500,
              var revision = try chemistryRevisions(paperId: paperId).first(where: { $0.molecules.contains { $0.id == occurrenceId } }),
              let index = revision.molecules.firstIndex(where: { $0.id == occurrenceId }) else { throw PipelineError("分子标识无效。") }
        let raw = try Data(contentsOf: paperDir(paperId).appendingPathComponent("chem/revisions/\(revision.id)/raw.json"))
        revision.id = UUID().uuidString.lowercased()
        revision.createdAt = Self.now()
        revision.molecules[index].label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        revision.molecules[index].labelOrigin = .manual
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        revision.molecules[index].name = value.isEmpty ? nil : ChemicalField(value: value, rawValue: value, origin: .manual,
            evidenceIds: [revision.molecules[index].evidenceId])
        revision.molecules[index].reviewState = .unreviewed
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
        if var analysis = try experimentAnalysis(paperId: paperId, documentId: document.id) {
            let available = Set(revision.molecules.map(\.id))
            var changed = false
            for index in analysis.experiments.indices {
                if !Set(analysis.experiments[index].moleculeIds).isSubset(of: available) {
                    analysis.experiments[index].reviewState = .stale
                    changed = true
                }
            }
            if changed { try saveExperimentAnalysis(analysis, paperId: paperId) }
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
