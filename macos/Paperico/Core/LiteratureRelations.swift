import Foundation
import CryptoKit

extension PaperLibrary {
    func literatureRelations(projectId: String? = nil) throws -> [LiteratureRelation] {
        let papers = listPapers(projectId: projectId)
        let allowed = Set(papers.map(\.id))
        let saved: [LiteratureRelation] = try LibraryFiles.readJSON(
            dataRoot.appendingPathComponent("knowledge/relations.json"), decoder: chemistryDecoder()) ?? []
        var result = saved.filter { allowed.contains($0.fromPaperId) && allowed.contains($0.toPaperId) }
        // Building the graph needs method references, molecules, and reaction analyses, not full blocks.
        let details = try papers.map { PaperDetail(paper: $0, blocks: [], entities: try readEntities(paperId: $0.id)) }
        var seen = Set(result.map(\.id))

        struct PaperMolInfo {
            let smiles: String
            let inchiKey: String?
            let parentInchiKey: String?
            let connectivityKey14: String?
            let label: String
            let name: String
            let formula: String
            let fingerprint: String?
            let entityId: String?

            var exactKey: String {
                if !smiles.isEmpty { return "s:" + smiles }
                if let inchiKey, !inchiKey.isEmpty { return "ik:" + inchiKey }
                return "e:" + (entityId ?? "")
            }
        }
        var molInfoByPaper: [String: [PaperMolInfo]] = [:]
        var molSmilesByPaper: [String: [String: String]] = [:]
        var reactionsByPaper: [String: [ChemicalReaction]] = [:]

        for paper in papers {
            let revisions = try chemistryRevisions(paperId: paper.id)
            let activeMols = revisions.flatMap(\.molecules).filter { mol in
                mol.reviewState != .rejected &&
                mol.reviewState != .conflict &&
                mol.isMultiCoreMixture != true &&
                mol.computedStructure?.isMultiCoreMixture != true &&
                mol.hasPlaceholderAtom != true &&
                mol.computedStructure?.hasPlaceholderAtom != true
            }
            molInfoByPaper[paper.id] = activeMols.compactMap { mol -> PaperMolInfo? in
                let smiles = mol.computedStructure?.canonicalSmiles ?? ""
                let inchiKey = mol.computedStructure?.inchiKey.flatMap { $0.isEmpty ? nil : $0 }
                let parentInchiKey = (mol.parentInchiKey ?? mol.computedStructure?.parentInchiKey)
                    .flatMap { $0.isEmpty ? nil : $0 }
                let effectiveKey = parentInchiKey ?? inchiKey
                let connectivity14 = effectiveKey.flatMap { $0.count >= 14 ? String($0.prefix(14)) : nil }
                guard !smiles.isEmpty || inchiKey != nil || mol.entityId != nil else { return nil }
                return PaperMolInfo(
                    smiles: smiles,
                    inchiKey: inchiKey,
                    parentInchiKey: parentInchiKey,
                    connectivityKey14: connectivity14,
                    label: mol.label,
                    name: mol.name?.value ?? "",
                    formula: mol.computedStructure?.formula ?? "",
                    fingerprint: mol.computedStructure?.fingerprint,
                    entityId: mol.entityId
                )
            }
            molSmilesByPaper[paper.id] = Dictionary(
                activeMols.compactMap { mol in
                    guard let smiles = mol.computedStructure?.canonicalSmiles, !smiles.isEmpty else { return nil }
                    return (mol.id, smiles)
                },
                uniquingKeysWith: { first, _ in first }
            )
            var paperReactions: [ChemicalReaction] = []
            for source in try sourceDocuments(paperId: paper.id) {
                if let analysis = try reactionAnalysis(paperId: paper.id, documentId: source.id),
                   analysis.documentRevision == source.revision {
                    paperReactions += analysis.reactions.filter { $0.reviewState != .rejected }
                }
            }
            reactionsByPaper[paper.id] = paperReactions
        }

        func moleculeDisplay(_ info: PaperMolInfo) -> String {
            if !info.name.isEmpty { return info.formula.isEmpty ? info.name : "\(info.name) (\(info.formula))" }
            if !info.label.isEmpty { return info.formula.isEmpty ? info.label : "\(info.label) (\(info.formula))" }
            return info.formula.isEmpty ? String(info.smiles.prefix(24)) : info.formula
        }

        func normalizedTokens(_ text: String) -> Set<String> {
            let lowered = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            return Set(lowered.split { !($0.isLetter || $0.isNumber || (0x4E00...0x9FFF).contains($0.unicodeScalars.first?.value ?? 0)) }
                .map(String.init)
                .filter { $0.count >= 2 && !["反应", "催化", "化学", "合成", "转化", "偶联", "reaction", "coupling", "synthesis"].contains($0) })
        }

        for a in details.indices {
            for b in details.indices where b > a {
                let left = details[a], right = details[b]
                let leftMethodKeys = Set(left.entities.map { PaperLibrary.canonicalMethodKey($0.canonicalKey) })
                let rightMethodKeys = Set(right.entities.map { PaperLibrary.canonicalMethodKey($0.canonicalKey) })
                let commonMethods = leftMethodKeys.intersection(rightMethodKeys)
                let commonDomains = Set(left.paper.domainTags).intersection(right.paper.domainTags)
                let methodNames = commonMethods.sorted().prefix(3).map { key in
                    left.entities.first {
                        PaperLibrary.canonicalMethodKey($0.canonicalKey) == key && !$0.name.isEmpty
                    }?.name ?? key
                }

                // 1. Molecule overlap (exact canonical SMILES / InChIKey, InChIKey-14 connectivity/salt parent, or strong Tanimoto similarity).
                let leftMols = molInfoByPaper[left.paper.id] ?? []
                let rightMols = molInfoByPaper[right.paper.id] ?? []
                let leftExact = Set(leftMols.map(\.exactKey))
                let rightExact = Set(rightMols.map(\.exactKey))
                let exactCommon = leftExact.intersection(rightExact)
                var moleculeSummary = ""
                if !exactCommon.isEmpty {
                    let names = exactCommon.sorted().prefix(3).compactMap { key -> String? in
                        leftMols.first { $0.exactKey == key }.map(moleculeDisplay)
                    }
                    moleculeSummary = "共享分子：\(names.joined(separator: "、"))" + (exactCommon.count > 3 ? " 等 \(exactCommon.count) 个" : "")
                } else {
                    let leftConn = Set(leftMols.compactMap(\.connectivityKey14))
                    let rightConn = Set(rightMols.compactMap(\.connectivityKey14))
                    let connCommon = leftConn.intersection(rightConn)
                    if !connCommon.isEmpty {
                        var hasSaltOrTautomerDiff = false
                        let names = connCommon.sorted().prefix(3).compactMap { conn -> String? in
                            guard let lm = leftMols.first(where: { $0.connectivityKey14 == conn }),
                                  let rm = rightMols.first(where: { $0.connectivityKey14 == conn }) else { return nil }
                            if lm.smiles != rm.smiles || lm.parentInchiKey != nil || rm.parentInchiKey != nil {
                                hasSaltOrTautomerDiff = true
                            }
                            return moleculeDisplay(lm)
                        }
                        let diffNote = hasSaltOrTautomerDiff ? "（含盐/溶剂或互变异构差异）" : ""
                        moleculeSummary = "共享分子：\(names.joined(separator: "、"))" + (connCommon.count > 3 ? " 等 \(connCommon.count) 个" : "") + diffNote
                    } else {
                        var bestMatch: (Double, PaperMolInfo, PaperMolInfo)?
                        for lm in leftMols where lm.fingerprint != nil && !lm.smiles.isEmpty {
                            for rm in rightMols where rm.fingerprint != nil && !rm.smiles.isEmpty && rm.smiles != lm.smiles {
                                if let sim = ChemicalStructure.tanimoto(lm.fingerprint, rm.fingerprint), sim >= 0.65 {
                                    if bestMatch == nil || sim > bestMatch!.0 {
                                        bestMatch = (sim, lm, rm)
                                    }
                                }
                            }
                        }
                        if let bestMatch {
                            moleculeSummary = String(format: "结构相似：%@ ↔ %@ (Tanimoto %.2f)",
                                                     moleculeDisplay(bestMatch.1), moleculeDisplay(bestMatch.2), bestMatch.0)
                        }
                    }
                }

                // 2. Reaction overlap (shared reaction type tokens, catalysts/ligands, or product→reactant handoff).
                let leftRxns = reactionsByPaper[left.paper.id] ?? []
                let rightRxns = reactionsByPaper[right.paper.id] ?? []
                var reactionSummary = ""
                var rxnFromBlocks: [String] = []
                var rxnToBlocks: [String] = []
                if !leftRxns.isEmpty && !rightRxns.isEmpty {
                    var matchedTerms = Set<String>()
                    let leftSmilesMap = molSmilesByPaper[left.paper.id] ?? [:]
                    let rightSmilesMap = molSmilesByPaper[right.paper.id] ?? [:]

                    for lr in leftRxns {
                        let lTokens = normalizedTokens(lr.reactionType + " " + lr.title)
                        let lCats = Set(lr.participants.filter { $0.role == .catalyst || $0.role == .ligand }
                            .map { ($0.name ?? $0.label).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.count >= 2 })
                        let lProducts = Set(lr.participants.filter { $0.role == .product }.compactMap { $0.moleculeId.flatMap { leftSmilesMap[$0] } })
                        let lReactants = Set(lr.participants.filter { $0.role == .reactant }.compactMap { $0.moleculeId.flatMap { leftSmilesMap[$0] } })

                        for rr in rightRxns {
                            let rTokens = normalizedTokens(rr.reactionType + " " + rr.title)
                            let rCats = Set(rr.participants.filter { $0.role == .catalyst || $0.role == .ligand }
                                .map { ($0.name ?? $0.label).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.count >= 2 })
                            let rProducts = Set(rr.participants.filter { $0.role == .product }.compactMap { $0.moleculeId.flatMap { rightSmilesMap[$0] } })
                            let rReactants = Set(rr.participants.filter { $0.role == .reactant }.compactMap { $0.moleculeId.flatMap { rightSmilesMap[$0] } })

                            let sharedTok = lTokens.intersection(rTokens)
                            let sharedCat = lCats.intersection(rCats)
                            let handoff = !lProducts.intersection(rReactants).isEmpty || !rProducts.intersection(lReactants).isEmpty
                            if !sharedTok.isEmpty || !sharedCat.isEmpty || handoff {
                                if !lr.reactionType.isEmpty { matchedTerms.insert(lr.reactionType) }
                                matchedTerms.formUnion(sharedCat)
                                if handoff { matchedTerms.insert("产物/底物衔接") }
                                rxnFromBlocks += lr.blockIds
                                rxnToBlocks += rr.blockIds
                            }
                        }
                    }
                    if !matchedTerms.isEmpty {
                        reactionSummary = "相关反应：" + matchedTerms.sorted().prefix(3).joined(separator: "、")
                    }
                }

                for (kind, explanation) in [(LiteratureRelation.Kind.method, methodNames.joined(separator: "、")),
                    (.domain, commonDomains.sorted().prefix(3).joined(separator: "、")),
                    (.molecule, moleculeSummary),
                    (.reaction, reactionSummary)] where !explanation.isEmpty {
                    let id = Self.relationId(left.paper.id, right.paper.id, kind: kind)
                    guard seen.insert(id).inserted else { continue }
                    let fromBlocks: [String] = switch kind {
                    case .method: left.entities.filter { commonMethods.contains(PaperLibrary.canonicalMethodKey($0.canonicalKey)) }.flatMap(\.blockRefs)
                    case .reaction: Array(Set(rxnFromBlocks)).sorted()
                    default: []
                    }
                    let toBlocks: [String] = switch kind {
                    case .method: right.entities.filter { commonMethods.contains(PaperLibrary.canonicalMethodKey($0.canonicalKey)) }.flatMap(\.blockRefs)
                    case .reaction: Array(Set(rxnToBlocks)).sorted()
                    default: []
                    }
                    result.append(LiteratureRelation(id: id, fromPaperId: left.paper.id, toPaperId: right.paper.id,
                        kind: kind, explanation: explanation,
                        fromBlockIds: fromBlocks, toBlockIds: toBlocks,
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
