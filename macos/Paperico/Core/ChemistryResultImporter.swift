import Foundation
import CryptoKit

@MainActor
enum ChemistryResultImporter {
    static func save(_ data: Data, source: SourceDocument, paperId: String, jobId: String,
                     originalPages: [Int]? = nil, cropBounds: [Double]? = nil, library: PaperLibrary) async throws {
        guard let sourceURL = library.layout.fileURL(forRelativePath: source.relativePath),
              SHA256.hash(data: try Data(contentsOf: sourceURL)).map({ String(format: "%02x", $0) }).joined() == source.contentHash else {
            throw PipelineError("源文件已变化，识别结果保留在远程任务中，请恢复原文件后继续。")
        }
        let result = try ChemClient.parseResult(data)
        let engine = ChemicalStructureService()
        let previousRevision = try await library.chemistryRevisions(paperId: paperId).first { $0.documentId == source.id }
        let previous = previousRevision?.molecules ?? []
        var retainedIds = Set<String>()
        var molecules: [MoleculeOccurrence] = []
        var evidence: [SourceEvidence] = []
        for raw in result.molecules {
            try Task.checkCancellation()
            let evidenceId = UUID().uuidString.lowercased()
            var page = raw.pageIdx
            if let pages = originalPages, let index = page {
                guard pages.indices.contains(index) else { throw PipelineError("识别结果页码超出已确认范围。") }
                page = pages[index]
            }
            if cropBounds != nil { page = originalPages?.first }
            let region = try? page.map { try EvidenceRegion(pageIndex: $0, bounds: cropBounds ?? raw.bboxNormalized) }
            let input = raw.smilesExpanded.flatMap { $0.isEmpty ? nil : $0 } ?? raw.molBlock ?? ""
            let computed = input.isEmpty
                ? ChemicalStructure(computable: false, reason: raw.error ?? "未获得可计算结构。", version: "2026.09.3")
                : try await engine.analyze(input)
            let entity = try await library.registerChemicalStructure(computed)
            let matching = previous.filter { occurrence in
                let oldRegion = previousRevision?.evidence.first { $0.id == occurrence.evidenceId }?.region
                return !retainedIds.contains(occurrence.id) && oldRegion == region
                    && (occurrence.label == (raw.molIdt ?? "") || occurrence.labelOrigin == .manual)
                    && occurrence.smilesExpanded == (raw.smilesExpanded ?? "")
                    && occurrence.computedStructure?.canonicalSmiles == computed.canonicalSmiles
            }
            let retained = matching.count == 1 ? matching.first : nil
            if let retained { retainedIds.insert(retained.id) }
            var retainedName = retained?.name
            retainedName?.evidenceIds = [evidenceId]
            evidence.append(SourceEvidence(id: evidenceId, paperId: paperId,
                documentId: source.id, documentRevision: source.revision, region: region, quote: "", quoteHash: ""))
            molecules.append(MoleculeOccurrence(id: retained?.id ?? UUID().uuidString.lowercased(), documentId: source.id,
                documentRevision: source.revision, providerJobId: jobId, providerMoleculeId: raw.molId,
                label: retained?.labelOrigin == .manual ? retained!.label : raw.molIdt ?? "", smilesExpanded: raw.smilesExpanded ?? "",
                smilesUnexpanded: raw.smilesUnexpanded ?? "", molBlock: raw.molBlock ?? "", svg: raw.svg,
                evidenceId: evidenceId, entityId: entity?.id, entityRevision: entity?.revision, computedStructure: computed,
                labelOrigin: retained?.labelOrigin, name: retainedName, reviewState: page != nil && region == nil ? .conflict : retained?.reviewState ?? .unreviewed))
        }
        if let originalPages, let previousRevision {
            let replaced = Set(previousRevision.evidence.filter { item in
                if let cropBounds { return item.region?.pageIndex == originalPages.first && item.region?.bounds == cropBounds }
                return item.region.map { originalPages.contains($0.pageIndex) } ?? false
            }.map(\.id))
            let retained = previous.filter { $0.providerJobId != jobId && !replaced.contains($0.evidenceId) && !retainedIds.contains($0.id) }
            let evidenceIds = Set(retained.map(\.evidenceId))
            molecules = retained + molecules
            evidence = previousRevision.evidence.filter { evidenceIds.contains($0.id) } + evidence
        }
        let revision = ChemistryRevision(id: UUID().uuidString.lowercased(), documentId: source.id,
            documentRevision: source.revision, providerJobId: jobId, molecules: molecules,
            reactions: [], experiments: [], evidence: evidence, createdAt: PaperLibrary.now())
        try await library.saveChemistryRevision(revision, rawData: data, paperId: paperId)
    }
}
