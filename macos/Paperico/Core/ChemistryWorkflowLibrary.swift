import Foundation

extension PaperLibrary {
    func chemistryRecommendation(paperId: String, documentId: String) throws -> ChemistryRecommendation? {
        try readChemistryFile(paperId: paperId, path: "recommendations/\(documentId).json")
    }

    func saveChemistryRecommendation(_ value: ChemistryRecommendation, paperId: String) throws {
        try writeChemistryFile(value, paperId: paperId, path: "recommendations/\(value.documentId).json")
    }

    func reactionAnalysis(paperId: String, documentId: String) throws -> PaperReactionAnalysis? {
        try readChemistryFile(paperId: paperId, path: "reactions/\(documentId).json")
    }

    func saveReactionAnalysis(_ value: PaperReactionAnalysis, paperId: String) throws {
        let sources = try sourceDocuments(paperId: paperId)
        guard sources.contains(where: { $0.id == value.documentId && $0.revision == value.documentRevision }) else {
            throw PipelineError("反应分析对应的源文档已变化。")
        }
        try writeChemistryFile(value, paperId: paperId, path: "reactions/\(value.documentId).json")
    }

    func setReactionReview(paperId: String, documentId: String, reactionId: String, state: ChemicalReviewState) throws {
        guard var analysis = try reactionAnalysis(paperId: paperId, documentId: documentId),
              let index = analysis.reactions.firstIndex(where: { $0.id == reactionId }) else {
            throw PipelineError("反应记录不存在。")
        }
        analysis.reactions[index].reviewState = state
        try saveReactionAnalysis(analysis, paperId: paperId)
    }

    func setReactionParticipantMolecule(paperId: String, documentId: String, reactionId: String,
                                        participantId: String, moleculeId: String?) throws {
        guard var analysis = try reactionAnalysis(paperId: paperId, documentId: documentId),
              let index = analysis.reactions.firstIndex(where: { $0.id == reactionId }),
              let pIndex = analysis.reactions[index].participants.firstIndex(where: { $0.id == participantId }) else {
            throw PipelineError("反应参与分子记录不存在。")
        }
        if let moleculeId {
            let valid = Set(try chemistryRevisions(paperId: paperId).filter { $0.documentId == documentId }.flatMap(\.molecules).map(\.id))
            guard valid.contains(moleculeId) else { throw PipelineError("关联分子已变化，请刷新后再试。") }
        }
        analysis.reactions[index].participants[pIndex].moleculeId = moleculeId
        analysis.reactions[index].reviewState = .unreviewed
        try saveReactionAnalysis(analysis, paperId: paperId)
    }

    func chemistryJobs(paperId: String) throws -> [ChemistryJob] {
        guard paper(id: paperId) != nil else { throw PipelineError("论文不存在或已移入回收站。") }
        let folder = paperDir(paperId).appendingPathComponent("chem/jobs")
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.map {
                try chemistryDecoder().decode(ChemistryJob.self, from: Data(contentsOf: $0))
            }.sorted { $0.createdAt > $1.createdAt }
    }

    func saveChemistryJob(_ job: ChemistryJob) throws {
        try writeChemistryFile(job, paperId: job.paperId, path: "jobs/\(job.id).json")
    }

    func chemistryPayloadURL(paperId: String, jobId: String) throws -> URL {
        try chemistryFileURL(paperId: paperId, path: "jobs/\(jobId).pdf")
    }

    func readChemistryFile<T: Decodable>(paperId: String, path: String) throws -> T? {
        try LibraryFiles.readJSON(chemistryFileURL(paperId: paperId, path: path), decoder: chemistryDecoder())
    }

    func writeChemistryFile<T: Encodable>(_ value: T, paperId: String, path: String) throws {
        try LibraryFiles.writeJSON(value, to: chemistryFileURL(paperId: paperId, path: path), encoder: chemistryEncoder())
    }

    private func chemistryFileURL(paperId: String, path: String) throws -> URL {
        guard paper(id: paperId) != nil else { throw PipelineError("论文不存在或已移入回收站。") }
        let root = paperDir(paperId).appendingPathComponent("chem", isDirectory: true).standardizedFileURL
        let url = root.appendingPathComponent(path).standardizedFileURL
        guard url.path.hasPrefix(root.path + "/"), !path.contains(".."), !path.hasPrefix("/") else {
            throw PipelineError("化学数据路径无效。")
        }
        return url
    }
}
