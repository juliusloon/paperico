import Foundation
import CryptoKit

extension PaperLibrary {
    func literatureRelations(projectId: String? = nil) throws -> [LiteratureRelation] {
        let papers = listPapers(projectId: projectId)
        let allowed = Set(papers.map(\.id))
        let saved: [LiteratureRelation] = try LibraryFiles.readJSON(
            dataRoot.appendingPathComponent("knowledge/relations.json"), decoder: chemistryDecoder()) ?? []
        var result = saved.filter { allowed.contains($0.fromPaperId) && allowed.contains($0.toPaperId) }
        let details = try papers.map { try paperDetail(id: $0.id, markOpened: false) }
        var moleculeKeys: [String: Set<String>] = [:]
        for paper in papers {
            moleculeKeys[paper.id] = Set(try chemistryRevisions(paperId: paper.id).flatMap(\.molecules).filter { $0.reviewState != .rejected }.compactMap(\.entityId))
        }
        for a in details.indices {
            for b in details.indices where b > a {
                let left = details[a], right = details[b]
                let commonMethods = Set(left.entities.map(\.canonicalKey)).intersection(right.entities.map(\.canonicalKey))
                let commonDomains = Set(left.paper.domainTags).intersection(right.paper.domainTags)
                let commonMolecules = (moleculeKeys[left.paper.id] ?? []).intersection(moleculeKeys[right.paper.id] ?? [])
                for (kind, explanation) in [(LiteratureRelation.Kind.method, commonMethods.sorted().prefix(3).joined(separator: "、")),
                    (.domain, commonDomains.sorted().prefix(3).joined(separator: "、")),
                    (.molecule, commonMolecules.isEmpty ? "" : "共有\(commonMolecules.count)个规范化结构")] where !explanation.isEmpty {
                    let id = Self.relationId(left.paper.id, right.paper.id, kind: kind)
                    if result.contains(where: { $0.id == id }) { continue }
                    result.append(LiteratureRelation(id: id, fromPaperId: left.paper.id, toPaperId: right.paper.id,
                        kind: kind, explanation: explanation,
                        fromBlockIds: kind == .method ? left.entities.filter { commonMethods.contains($0.canonicalKey) }.flatMap(\.blockRefs) : [],
                        toBlockIds: kind == .method ? right.entities.filter { commonMethods.contains($0.canonicalKey) }.flatMap(\.blockRefs) : [],
                        inferred: false, reviewState: .unreviewed))
                }
            }
        }
        return result.sorted { $0.id < $1.id }
    }

    func saveLiteratureRelations(_ values: [LiteratureRelation]) throws {
        let active = Set(listPapers().map(\.id))
        let url = dataRoot.appendingPathComponent("knowledge/relations.json")
        var saved: [LiteratureRelation] = try LibraryFiles.readJSON(url, decoder: chemistryDecoder()) ?? []
        for relation in values {
            guard active.contains(relation.fromPaperId), active.contains(relation.toPaperId),
                  relation.fromPaperId != relation.toPaperId else { throw PipelineError("文献关系端点无效。") }
            if let index = saved.firstIndex(where: { $0.id == relation.id }) { saved[index] = relation }
            else { saved.append(relation) }
        }
        try LibraryFiles.writeJSON(saved, to: url, encoder: chemistryEncoder())
    }

    static func relationId(_ from: String, _ to: String, kind: LiteratureRelation.Kind) -> String {
        let pair = kind == .upstream ? [from, to] : [from, to].sorted()
        return SHA256.hash(data: Data((pair.joined(separator: "|") + "|" + kind.rawValue).utf8))
            .map { String(format: "%02x", $0) }.joined()
    }
}
