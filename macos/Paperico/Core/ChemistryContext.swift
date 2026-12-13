import Foundation

extension PaperLibrary {
    func chemistryContext(paperId: String, budget: Int = 7000) throws -> String {
        let detail = try paperDetail(id: paperId, markOpened: false)
        let blocks = detail.blocks
        var result = ""
        func append(_ line: String) {
            if result.count + line.count + 1 <= budget { result += line + "\n" }
        }
        let mainDocument = try sourceDocuments(paperId: paperId).first { $0.role == .main }
        for revision in try chemistryRevisions(paperId: paperId) where revision.documentId == mainDocument?.id {
            for molecule in revision.molecules where
                molecule.reviewState != .rejected &&
                molecule.reviewState != .conflict &&
                molecule.isMultiCoreMixture != true &&
                molecule.computedStructure?.isMultiCoreMixture != true &&
                molecule.hasPlaceholderAtom != true &&
                molecule.computedStructure?.hasPlaceholderAtom != true {
                var refs = molecule.handlingBlockIds?.filter { id in blocks.contains { $0.id == id } } ?? []
                if refs.isEmpty,
                   let source = revision.evidence.first(where: { $0.id == molecule.evidenceId }),
                   let page = source.region?.pageIndex,
                   let fallbackBlock = blocks.first(where: { $0.pageIdx == page && ($0.kind == "figure" || $0.kind == "table") })
                       ?? blocks.first(where: { $0.pageIdx == page }) {
                    refs = [fallbackBlock.id]
                }
                guard !refs.isEmpty else { continue }
                let label = molecule.label.isEmpty ? "分子" : "代号 \(molecule.label)"
                let name = molecule.name?.value ?? "未提供"
                let role = molecule.role ?? "化合物"
                let formula = molecule.computedStructure?.formula ?? "不可计算"
                let mw = molecule.computedStructure?.molecularWeight.map { String(format: " MW=%.1f", $0) } ?? ""
                let displaySmiles = molecule.computedStructure?.canonicalSmiles ?? molecule.smilesExpanded
                let handling = molecule.experimentalHandling.map { " 实验处理=\($0.value)" } ?? ""
                append("[\(refs.joined(separator: ","))] \(label) · 名称=\(name) · 角色=\(role)（\(molecule.reviewState.label)） 分子式=\(formula)\(mw) 简写=\(molecule.smilesUnexpanded) SMILES=\(displaySmiles)\(handling)")
            }
        }
        for document in try sourceDocuments(paperId: paperId) {
            guard document.role == .main,
                  let analysis = try reactionAnalysis(paperId: paperId, documentId: document.id) else { continue }
            for reaction in analysis.reactions where reaction.reviewState != .rejected {
                let refs = reaction.blockIds.filter { id in blocks.contains { $0.id == id } }
                guard !refs.isEmpty else { continue }
                let reactants = reaction.participants.filter { $0.role == .reactant }.map { [$0.label, $0.name ?? ""].filter { !$0.isEmpty }.joined(separator: " ") }.joined(separator: " + ")
                let products = reaction.participants.filter { $0.role == .product }.map { [$0.label, $0.name ?? ""].filter { !$0.isEmpty }.joined(separator: " ") }.joined(separator: " + ")
                let equation = (!reactants.isEmpty || !products.isEmpty) ? " 反应式：\(reactants) → \(products)" : ""
                let conditions = reaction.conditions.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "；")
                let yieldInfo = reaction.yieldText.map { " 产率=\($0)" } ?? ""
                let proc = reaction.procedureSummary.map { " 操作=\($0)" } ?? ""
                append("[\(refs.joined(separator: ","))] 化学反应 · \(reaction.reactionType)（\(reaction.reviewState.label)）\(reaction.title)：\(reaction.summary)\(equation)\(conditions.isEmpty ? "" : " 条件：" + conditions)\(yieldInfo)\(proc)")
            }
        }
        return result
    }
}
