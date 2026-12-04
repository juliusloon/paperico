import Foundation

extension PaperLibrary {
    func chemistryRecommendation(paperId: String, documentId: String) throws -> ChemistryRecommendation? {
        try readChemistryFile(paperId: paperId, path: "recommendations/\(documentId).json")
    }

    func saveChemistryRecommendation(_ value: ChemistryRecommendation, paperId: String) throws {
        try writeChemistryFile(value, paperId: paperId, path: "recommendations/\(value.documentId).json")
    }

    func experimentAnalysis(paperId: String, documentId: String) throws -> PaperExperimentAnalysis? {
        try readChemistryFile(paperId: paperId, path: "experiments/\(documentId).json")
    }

    func saveExperimentAnalysis(_ value: PaperExperimentAnalysis, paperId: String) throws {
        let sources = try sourceDocuments(paperId: paperId)
        guard sources.contains(where: { $0.id == value.documentId && $0.revision == value.documentRevision }) else {
            throw PipelineError("实验分析对应的源文档已变化。")
        }
        try writeChemistryFile(value, paperId: paperId, path: "experiments/\(value.documentId).json")
    }

    func setExperimentReview(paperId: String, documentId: String, experimentId: String, state: ChemicalReviewState) throws {
        guard var analysis = try experimentAnalysis(paperId: paperId, documentId: documentId),
              let index = analysis.experiments.firstIndex(where: { $0.id == experimentId }) else { throw PipelineError("实验记录不存在。") }
        analysis.experiments[index].reviewState = state
        try saveExperimentAnalysis(analysis, paperId: paperId)
    }

    func setExperimentMolecules(paperId: String, documentId: String, experimentId: String, moleculeIds: [String]) throws {
        guard var analysis = try experimentAnalysis(paperId: paperId, documentId: documentId),
              let index = analysis.experiments.firstIndex(where: { $0.id == experimentId }) else { throw PipelineError("实验记录不存在。") }
        let valid = Set(try chemistryRevisions(paperId: paperId).filter { $0.documentId == documentId }.flatMap(\.molecules).map(\.id))
        guard Set(moleculeIds).isSubset(of: valid) else { throw PipelineError("关联分子已变化，请刷新后再试。") }
        analysis.experiments[index].moleculeIds = Array(Set(moleculeIds)).sorted()
        analysis.experiments[index].reviewState = .unreviewed
        try saveExperimentAnalysis(analysis, paperId: paperId)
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
