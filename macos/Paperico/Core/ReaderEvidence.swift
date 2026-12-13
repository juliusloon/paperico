import Foundation

/// Document-scoped, current-revision links. No structure strings, PDFs or
/// untrusted HTML need to cross into the web view.
struct ReaderEvidence: Codable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable { case molecule, reaction }
    let kind: Kind
    let document: String
    let item: String
    let label: String
    let title: String
    let blocks: [String]
    let source: String

    static func project(blocks: [Block], source: SourceDocument, revision: ChemistryRevision?,
                        analysis: PaperReactionAnalysis?) -> [ReaderEvidence] {
        let main = source.role == .main
        let valid = Set(blocks.map(\.id))
        let sourceName = main ? "正文" : source.originalFileName
        var result: [ReaderEvidence] = []
        if let revision, revision.documentId == source.id, revision.documentRevision == source.revision {
            let evidence = Dictionary(revision.evidence.filter {
                $0.paperId == source.paperId && $0.documentId == source.id && $0.documentRevision == source.revision
            }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let molecules = revision.molecules.filter {
                $0.reviewState != .rejected && $0.documentId == source.id && $0.documentRevision == source.revision
            }
            // Ambiguous short labels cannot identify one occurrence reliably.
            let occurrences = Dictionary(grouping: molecules, by: \.label)
            let texts = main ? blocks.map {
                [$0.textOriginal, $0.captionOriginal, $0.tableHtml.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)].joined(separator: " ")
            } : []
            for (i, molecule) in molecules.enumerated() {
                let origin = evidence[molecule.evidenceId]
                let name = molecule.name?.value ?? ""
                var ids = Set<String>()
                if main {
                    if let id = origin?.blockId, valid.contains(id) { ids.insert(id) }
                    for id in molecule.handlingBlockIds ?? [] where valid.contains(id) { ids.insert(id) }
                    if let region = origin?.region, let id = figure(for: region, in: blocks) { ids.insert(id) }
                    var terms: [String] = []
                    if name.count >= 4 { terms.append(name) }
                    let code = molecule.label
                    if occurrences[code]?.count == 1 && code.contains(where: \.isLetter) && code.contains(where: \.isNumber) {
                        terms.append(code)
                    }
                    for term in terms where term.count <= 160 {
                        let token = NSRegularExpression.escapedPattern(for: term)
                        guard let pattern = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9_])" + token + "(?![A-Za-z0-9_])") else { continue }
                        for (index, text) in texts.enumerated() where pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
                            ids.insert(blocks[index].id)
                        }
                    }
                }
                let label = molecule.label.isEmpty ? "分子 \(i + 1)" : molecule.label
                let title = [label, name, molecule.computedStructure?.formula ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
                result.append(.init(kind: .molecule, document: source.id, item: molecule.id, label: label,
                                    title: title, blocks: blocks.filter { ids.contains($0.id) }.map(\.id), source: sourceName))
            }
        }
        if let analysis, analysis.documentId == source.id, analysis.documentRevision == source.revision {
            for (i, reaction) in analysis.reactions.enumerated() where reaction.reviewState != .rejected {
                let ids = Set(reaction.blockIds)
                result.append(.init(kind: .reaction, document: source.id, item: reaction.id,
                                    label: "反应 \(i + 1)", title: reaction.title,
                                    blocks: main ? blocks.filter { ids.contains($0.id) }.map(\.id) : [], source: sourceName))
            }
        }
        return result
    }

    private static func figure(for region: EvidenceRegion, in blocks: [Block]) -> String? {
        guard let r = region.bounds else { return nil }
        let candidates = blocks.filter { $0.pageIdx == region.pageIndex && ["figure", "table"].contains($0.kind) }
        // Require real overlap, not just a shared page with an unrelated figure.
        let scores = candidates.compactMap { block -> (String, Double)? in
            guard let box = block.bbox, box.count == 4 else { return nil }
            let b = box.map { $0 / 1000 }
            let dx = min(b[2], r[2]) - max(b[0], r[0])
            let dy = min(b[3], r[3]) - max(b[1], r[1])
            guard dx > 0, dy > 0 else { return nil }
            return (block.id, dx * dy / ((r[2] - r[0]) * (r[3] - r[1])))
        }.sorted { $0.1 > $1.1 }
        guard let first = scores.first, first.1 >= 0.5, scores.dropFirst().first?.1 != first.1 else { return nil }
        return first.0
    }
}

extension PaperLibrary {
    func readerEvidence(paperId: String, blocks: [Block]) throws -> [ReaderEvidence] {
        guard FileManager.default.fileExists(atPath: paperDir(paperId).appendingPathComponent("chem").path) else { return [] }
        let revisions = try chemistryRevisions(paperId: paperId)
        var values: [ReaderEvidence] = []
        for source in try sourceDocuments(paperId: paperId) {
            try Task.checkCancellation()
            let revision = revisions.first { $0.documentId == source.id }
            let analysis = try reactionAnalysis(paperId: paperId, documentId: source.id)
            values += ReaderEvidence.project(blocks: blocks, source: source, revision: revision, analysis: analysis)
        }
        return values
    }
}
