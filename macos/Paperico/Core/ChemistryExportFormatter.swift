import Foundation

enum ChemistryExportFormat: String, CaseIterable, Sendable {
    case sdf, smi, csv, tsv, reactionJSON

    var fileExtension: String {
        switch self {
        case .sdf: return "sdf"
        case .smi: return "smi"
        case .csv: return "csv"
        case .tsv: return "tsv"
        case .reactionJSON: return "json"
        }
    }
}

struct ChemistryExportMoleculeRecord: Sendable {
    let paperTitle: String
    let paperDOI: String
    let pageIndex: Int?
    let molecule: MoleculeOccurrence
}

struct ChemistryExportReactionRecord: Sendable {
    let paperTitle: String
    let paperDOI: String
    let reaction: ChemicalReaction
}

enum ChemistryExportFormatter {
    static func isEligibleForExport(_ molecule: MoleculeOccurrence, includeConflictedOrRejected: Bool = false) -> Bool {
        if includeConflictedOrRejected { return true }
        return molecule.reviewState != .rejected
            && molecule.reviewState != .conflict
            && molecule.isMultiCoreMixture != true
            && molecule.computedStructure?.isMultiCoreMixture != true
            && molecule.hasPlaceholderAtom != true
            && molecule.computedStructure?.hasPlaceholderAtom != true
    }

    static func sdf(
        _ records: [ChemistryExportMoleculeRecord],
        includeConflictedOrRejected: Bool = false
    ) -> String {
        var blocks: [String] = []
        for item in records where isEligibleForExport(item.molecule, includeConflictedOrRejected: includeConflictedOrRejected) {
            let mol = item.molecule
            let rawMol = (mol.computedStructure?.molBlock.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 })
                ?? (mol.molBlock.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : mol.molBlock)
            guard let molBlock = rawMol else { continue }

            var lines = molBlock.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\n+$", with: "", options: .regularExpression)
            if lines.hasPrefix("\n") || lines.trimmingCharacters(in: .whitespaces).hasPrefix("\n") {
                let titleSource = (mol.name?.value.isEmpty == false ? mol.name?.value : nil) ?? mol.label
                let singleLine = titleSource
                    .replacingOccurrences(of: "[\r\n]+", with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let title = singleLine.isEmpty ? "Paperico" : String(singleLine.prefix(80))
                lines = title + lines
            }
            if !lines.contains("M  END") {
                lines += "\nM  END"
            }

            let cs = mol.computedStructure
            var tags: [(String, String)] = []
            tags.append(("LABEL", mol.label))
            if let name = mol.name?.value, !name.isEmpty { tags.append(("NAME", name)) }
            if let smiles = cs?.canonicalSmiles ?? (mol.smilesExpanded.isEmpty ? nil : mol.smilesExpanded) {
                tags.append(("CANONICAL_SMILES", smiles))
            }
            if let inchiKey = cs?.inchiKey, !inchiKey.isEmpty { tags.append(("INCHIKEY", inchiKey)) }
            if let formula = cs?.formula, !formula.isEmpty { tags.append(("FORMULA", formula)) }
            if let mw = cs?.molecularWeight { tags.append(("MW", String(format: "%.3f", mw))) }
            if let clogP = cs?.clogP { tags.append(("CLOGP", String(format: "%.2f", clogP))) }
            if let tpsa = cs?.tpsa { tags.append(("TPSA", String(format: "%.2f", tpsa))) }
            if let qed = cs?.qed { tags.append(("QED", String(format: "%.3f", qed))) }
            if !item.paperTitle.isEmpty { tags.append(("PAPER_TITLE", item.paperTitle)) }
            if !item.paperDOI.isEmpty { tags.append(("PAPER_DOI", item.paperDOI)) }
            if let page = item.pageIndex { tags.append(("PAGE", String(page + 1))) }
            tags.append(("REVIEW_STATE", mol.reviewState.rawValue))

            var entry = lines + "\n"
            for (tag, val) in tags {
                let sanitized = sanitizeSDValue(val)
                if !sanitized.isEmpty {
                    entry += "> <\(tag)>\n\(sanitized)\n\n"
                }
            }
            entry += "$$$$"
            blocks.append(entry)
        }
        return blocks.isEmpty ? "" : blocks.joined(separator: "\n") + "\n"
    }

    static func smi(
        _ records: [ChemistryExportMoleculeRecord],
        includeConflictedOrRejected: Bool = false
    ) -> String {
        var lines: [String] = []
        for item in records where isEligibleForExport(item.molecule, includeConflictedOrRejected: includeConflictedOrRejected) {
            let mol = item.molecule
            let smiles = mol.computedStructure?.canonicalSmiles ?? mol.smilesExpanded
            guard !smiles.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let idPart = [mol.label, mol.name?.value ?? "", mol.computedStructure?.inchiKey ?? "", item.paperDOI]
                .map { $0.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ") }
                .joined(separator: "\t")
            lines.append("\(smiles)\t\(idPart)")
        }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    static func moleculesCSV(
        _ records: [ChemistryExportMoleculeRecord],
        delimiter: String = ",",
        includeConflictedOrRejected: Bool = false
    ) -> String {
        let header = ["Label", "Name", "Role", "CanonicalSMILES", "InChIKey", "Formula", "MW", "cLogP", "TPSA", "Fsp3", "QED", "PaperTitle", "DOI", "Page", "ReviewState"]
        var rows: [[String]] = [header]
        for item in records where isEligibleForExport(item.molecule, includeConflictedOrRejected: includeConflictedOrRejected) {
            let mol = item.molecule
            let cs = mol.computedStructure
            rows.append([
                mol.label,
                mol.name?.value ?? "",
                mol.role ?? "",
                cs?.canonicalSmiles ?? mol.smilesExpanded,
                cs?.inchiKey ?? "",
                cs?.formula ?? "",
                cs?.molecularWeight.map { String(format: "%.3f", $0) } ?? "",
                cs?.clogP.map { String(format: "%.2f", $0) } ?? "",
                cs?.tpsa.map { String(format: "%.2f", $0) } ?? "",
                cs?.fsp3.map { String(format: "%.3f", $0) } ?? "",
                cs?.qed.map { String(format: "%.3f", $0) } ?? "",
                item.paperTitle,
                item.paperDOI,
                item.pageIndex.map { String($0 + 1) } ?? "",
                mol.reviewState.rawValue
            ])
        }
        return formatDelimited(rows, delimiter: delimiter)
    }

    static func reactionsCSV(
        _ records: [ChemistryExportReactionRecord],
        delimiter: String = ",",
        includeRejected: Bool = false
    ) -> String {
        let header = [
            "PaperTitle", "DOI", "ReactionID", "Title", "ReactionType", "Direction",
            "RouteID", "StepOrder", "ModelRank", "Reactants", "Products",
            "CatalystsAndLigands", "Conditions", "Yield", "Selectivity",
            "ReactionSMILES", "UnverifiedConditions", "BlockIDs", "ReviewState"
        ]
        var rows: [[String]] = [header]
        for item in records where includeRejected || item.reaction.reviewState != .rejected {
            let rxn = item.reaction
            let reactants = rxn.participants.filter { $0.role == .reactant }
                .map { [$0.label, $0.name ?? ""].filter { !$0.isEmpty }.joined(separator: " ") }
                .joined(separator: "; ")
            let products = rxn.participants.filter { $0.role == .product }
                .map { [$0.label, $0.name ?? ""].filter { !$0.isEmpty }.joined(separator: " ") }
                .joined(separator: "; ")
            let cats = rxn.participants.filter { $0.role == .catalyst || $0.role == .ligand }
                .map { [$0.label, $0.name ?? ""].filter { !$0.isEmpty }.joined(separator: " ") }
                .joined(separator: "; ")
            let conditions = rxn.conditions.sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: "; ")
            rows.append([
                item.paperTitle,
                item.paperDOI,
                rxn.id,
                rxn.title,
                rxn.reactionType,
                rxn.direction?.rawValue ?? ReactionDirection.synthesis.rawValue,
                rxn.routeId ?? "",
                rxn.stepOrder.map(String.init) ?? "",
                rxn.modelRank.map(String.init) ?? "",
                reactants,
                products,
                cats,
                conditions,
                rxn.yieldText ?? "",
                rxn.selectivityText ?? "",
                rxn.reactionSmiles ?? "",
                (rxn.unverifiedConditions ?? []).joined(separator: "; "),
                rxn.blockIds.joined(separator: "; "),
                rxn.reviewState.rawValue
            ])
        }
        return formatDelimited(rows, delimiter: delimiter)
    }

    static func reactionsJSON(
        _ records: [ChemistryExportReactionRecord],
        includeRejected: Bool = false
    ) throws -> Data {
        struct ExportReactionItem: Codable {
            let paperTitle: String
            let paperDOI: String
            let reaction: ChemicalReaction
        }
        let filtered = records
            .filter { includeRejected || $0.reaction.reviewState != .rejected }
            .map { ExportReactionItem(paperTitle: $0.paperTitle, paperDOI: $0.paperDOI, reaction: $0.reaction) }
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(filtered)
    }

    // MARK: - Escaping & Sanitization

    static func sanitizeSpreadsheetCell(_ value: String) -> String {
        let normalized = value
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        let trimmed = normalized.trimmingCharacters(in: .whitespaces)
        if let first = trimmed.first, ["=", "+", "-", "@"].contains(first) {
            return "'" + normalized
        }
        if let first = normalized.first, ["\t", "\r"].contains(first) {
            return "'" + normalized
        }
        return normalized
    }

    private static func formatDelimited(_ rows: [[String]], delimiter: String) -> String {
        let lines = rows.map { row in
            row.map { cell -> String in
                let safe = sanitizeSpreadsheetCell(cell)
                if safe.contains(delimiter) || safe.contains("\"") || safe.contains("\n") || safe.contains("\r") {
                    return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
                }
                return safe
            }.joined(separator: delimiter)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func sanitizeSDValue(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "$$$$", with: "$ $ $ $")
            .replacingOccurrences(of: "\n> <", with: "\n>  <")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
