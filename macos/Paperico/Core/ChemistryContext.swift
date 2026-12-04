import Foundation

extension PaperLibrary {
    func chemistryContext(paperId: String, budget: Int = 5000) throws -> String {
        let detail = try paperDetail(id: paperId, markOpened: false)
        let blocks = detail.blocks
        var result = ""
        func append(_ line: String) {
            if result.count + line.count + 1 <= budget { result += line + "\n" }
        }
        let mainDocument = try sourceDocuments(paperId: paperId).first { $0.role == .main }
        for revision in try chemistryRevisions(paperId: paperId) where revision.documentId == mainDocument?.id {
            for molecule in revision.molecules where molecule.reviewState != .rejected {
                guard let source = revision.evidence.first(where: { $0.id == molecule.evidenceId }),
                      let page = source.region?.pageIndex else { continue }
                let block = blocks.first { $0.pageIdx == page && ($0.kind == "figure" || $0.kind == "table") }
                    ?? blocks.first { $0.pageIdx == page }
                guard let block else { continue }
                append("[\(block.id)] 本页识别结构（页级定位，需结合原图核对）（\(molecule.reviewState.label)）\(molecule.label) 名称/标识=\(molecule.name?.value ?? "未提供") SMILES=\(molecule.smilesExpanded) 分子式=\(molecule.computedStructure?.formula ?? "不可计算")；计算值根据识别结构派生。")
            }
        }
        for document in try sourceDocuments(paperId: paperId) {
            guard document.role == .main,
                  let analysis = try experimentAnalysis(paperId: paperId, documentId: document.id) else { continue }
            for experiment in analysis.experiments where experiment.reviewState != .rejected {
                let refs = experiment.blockIds.filter { id in blocks.contains { $0.id == id } }
                guard !refs.isEmpty else { continue }
                let conditions = experiment.conditions.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "；")
                let outcomes = experiment.outcomes.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "；")
                append("[\(refs.joined(separator: ","))] \(experiment.kind == .computational ? "计算实验" : "化学实验")（\(experiment.reviewState.label)）\(experiment.title)：\(experiment.description) 条件：\(conditions) 结果：\(outcomes)")
            }
        }
        return result
    }
}
