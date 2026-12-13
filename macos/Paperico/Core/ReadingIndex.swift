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
    var reactions: [Entry] = []
    var methods: [String] = []
    var pendingChemPages: Int = 0

    static func fields(_ reaction: ChemicalReaction) -> String {
        let participantTerms = reaction.participants.flatMap { [$0.label, $0.name ?? "", $0.role.label, $0.stoichiometry ?? ""] }
        return ([reaction.title, reaction.reactionType, reaction.summary,
                 reaction.yieldText ?? "", reaction.selectivityText ?? "",
                 reaction.procedureSummary ?? "", reaction.reactionSmiles ?? ""] +
            participantTerms +
            reaction.conditions.flatMap { [$0.key, $0.value] }).joined(separator: " ")
    }

    static func fields(_ molecule: MoleculeOccurrence) -> String {
        [molecule.label, molecule.name?.value ?? "", molecule.role ?? "",
         molecule.computedStructure?.formula ?? "", molecule.smilesExpanded,
         molecule.smilesUnexpanded, molecule.experimentalHandling?.value ?? ""].joined(separator: " ")
    }

    func matches(_ paper: PaperListItem, query: String) -> Bool {
        let fields = [paper.displayTitle, paper.titleZh, paper.originalFileName, paper.venue, paper.doi ?? "",
                      paper.arxivId ?? "", paper.year.map(String.init) ?? ""]
        let values = fields + paper.authors + paper.domainTags + methods + molecules.map(\.text) + reactions.map(\.text)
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
        let revisions = try chemistryRevisions(paperId: id)
        for revision in revisions where sources.contains(where: {
            $0.id == revision.documentId && $0.revision == revision.documentRevision
        }) {
            for molecule in revision.molecules where molecule.reviewState != .rejected {
                result.molecules.append(.init(document: revision.documentId, id: molecule.id, text: ReadingIndex.fields(molecule)))
            }
        }
        for source in sources {
            if let analysis = try reactionAnalysis(paperId: id, documentId: source.id),
               analysis.documentRevision == source.revision {
                for reaction in analysis.reactions where reaction.reviewState != .rejected {
                    result.reactions.append(.init(document: source.id, id: reaction.id, text: ReadingIndex.fields(reaction)))
                }
            }
            if source.role == .main,
               !revisions.contains(where: { $0.documentId == source.id && !$0.providerJobId.hasPrefix("inline-text-") }),
               let rec = try chemistryRecommendation(paperId: id, documentId: source.id),
               rec.documentRevision == source.revision,
               rec.decision != .notRecommended, !rec.suggestedPages.isEmpty {
                result.pendingChemPages = rec.suggestedPages.count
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
