import Foundation

/// A small, local search projection. Never render PDFs or load the entire block
/// corpus for a keystroke. Keep the document ID so SI matches open in the SI.
struct ReadingIndex: Sendable {
    struct Entry: Identifiable, Sendable {
        let document: String
        let id: String
        let text: String
    }
    var molecules: [Entry] = []
    var experiments: [Entry] = []
    var methods: [String] = []

    static func fields(_ record: PaperExperiment) -> String {
        ([record.title, record.description, record.reaction ?? ""] +
            record.conditions.flatMap { [$0.key, $0.value] } +
            record.outcomes.flatMap { [$0.key, $0.value] }).joined(separator: " ")
    }

    static func fields(_ molecule: MoleculeOccurrence) -> String {
        [molecule.label, molecule.name?.value ?? "", molecule.computedStructure?.formula ?? "",
         molecule.smilesExpanded].joined(separator: " ")
    }

    func matches(_ paper: PaperListItem, query: String) -> Bool {
        let fields = [paper.displayTitle, paper.titleZh, paper.originalFileName, paper.venue, paper.doi ?? "",
                      paper.arxivId ?? "", paper.year.map(String.init) ?? ""]
        let values = fields + paper.authors + paper.domainTags + methods + molecules.map(\.text) + experiments.map(\.text)
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { term in
            values.contains { $0.localizedStandardContains(String(term)) }
        }
    }
}

extension PaperLibrary {
    func readingIndex(_ id: String) throws -> ReadingIndex {
        let methods: [MethodEntity] = try readEntities(paperId: id)
        var result = ReadingIndex(methods: methods.map(\.name))
        let root = paperDir(id).appendingPathComponent("chem")
        guard FileManager.default.fileExists(atPath: root.path) else { return result }
        let sources = try sourceDocuments(paperId: id)
        for revision in try chemistryRevisions(paperId: id) where sources.contains(where: {
            $0.id == revision.documentId && $0.revision == revision.documentRevision
        }) {
            for molecule in revision.molecules where molecule.reviewState != .rejected {
                result.molecules.append(.init(document: revision.documentId, id: molecule.id, text: ReadingIndex.fields(molecule)))
            }
        }
        for source in sources {
            guard let analysis = try experimentAnalysis(paperId: id, documentId: source.id),
                  analysis.documentRevision == source.revision else { continue }
            for record in analysis.experiments where record.reviewState != .rejected {
                result.experiments.append(.init(document: source.id, id: record.id, text: ReadingIndex.fields(record)))
            }
        }
        return result
    }
}

extension LiteratureRelation {
    func counterpart(of id: String) -> String? {
        if fromPaperId == id { return toPaperId }
        if toPaperId == id { return fromPaperId }
        return nil
    }
}
