import Foundation
import CryptoKit

struct CatalystEntry: Codable, Hashable, Sendable {
    let name: String
    let aliases: [String]
    let role: String
    let smiles: String
}

enum CatalystDictionary {
    static func load(resourceDirectory: URL? = nil) -> [CatalystEntry] {
        let candidates: [URL] = [
            resourceDirectory?.appendingPathComponent("catalysts.json"),
            Bundle.main.resourceURL?.appendingPathComponent("Resources/Chemistry/catalysts.json"),
            Bundle.main.resourceURL?.appendingPathComponent("Chemistry/catalysts.json"),
            Bundle.main.url(forResource: "catalysts", withExtension: "json"),
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Resources/Chemistry/catalysts.json")
        ].compactMap { $0 }

        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            if let data = try? Data(contentsOf: url),
               let entries = try? JSONDecoder().decode([CatalystEntry].self, from: data) {
                return entries
            }
        }
        return []
    }

    static func lookup(_ query: String, entries: [CatalystEntry]? = nil) -> CatalystEntry? {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }
        let list = entries ?? load()
        return list.first { entry in
            entry.name.lowercased() == normalized ||
            entry.aliases.contains { $0.lowercased() == normalized }
        }
    }
}

@MainActor
enum InlineChemistryExtractor {
    struct ExtractedCandidate: Sendable {
        let label: String
        let rawInput: String
        let blockId: String
        let pageIndex: Int?
        let quote: String
        let structure: ChemicalStructure
    }

    /// Extract RDKit-validated inline SMILES and InChI strings from paper text/table blocks.
    static func extract(
        from blocks: [Block],
        existingMolecules: [MoleculeOccurrence],
        engine: ChemicalStructureService,
        includeCatalystDictionary: Bool = true
    ) async throws -> [ExtractedCandidate] {
        var seenSmiles = Set(existingMolecules.compactMap {
            $0.computedStructure?.canonicalSmiles ?? ($0.smilesExpanded.isEmpty ? nil : $0.smilesExpanded)
        })
        var seenInchiKeys = Set(existingMolecules.compactMap { $0.computedStructure?.inchiKey })
        var results: [ExtractedCandidate] = []

        let catalysts = includeCatalystDictionary ? CatalystDictionary.load() : []

        for block in blocks {
            try Task.checkCancellation()
            let plainTable = stripHTML(block.tableHtml)
            let combinedText = [block.textOriginal, block.captionOriginal, plainTable]
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .joined(separator: "\n")
            guard !combinedText.isEmpty else { continue }

            let tokens = candidateTokens(in: combinedText)
            for token in tokens {
                try Task.checkCancellation()
                guard let structure = try? await engine.analyze(token),
                      structure.computable,
                      structure.hasPlaceholderAtom != true,
                      structure.isMultiCoreMixture != true,
                      (structure.heavyAtomCount ?? 0) >= 6,
                      let canonical = structure.canonicalSmiles,
                      !canonical.isEmpty else { continue }
                if seenSmiles.contains(canonical) { continue }
                if let key = structure.inchiKey, seenInchiKeys.contains(key) { continue }

                seenSmiles.insert(canonical)
                if let key = structure.inchiKey { seenInchiKeys.insert(key) }
                results.append(ExtractedCandidate(
                    label: "",
                    rawInput: token,
                    blockId: block.id,
                    pageIndex: block.pageIdx,
                    quote: String(token.prefix(200)),
                    structure: structure
                ))
            }

            if !catalysts.isEmpty {
                for entry in catalysts where matchesCatalyst(entry, in: combinedText) {
                    try Task.checkCancellation()
                    guard let structure = try? await engine.analyze(entry.smiles),
                          structure.computable,
                          structure.hasPlaceholderAtom != true,
                          structure.isMultiCoreMixture != true,
                          (structure.heavyAtomCount ?? 0) >= 6,
                          let canonical = structure.canonicalSmiles,
                          !canonical.isEmpty else { continue }
                    if seenSmiles.contains(canonical) { continue }
                    if let key = structure.inchiKey, seenInchiKeys.contains(key) { continue }

                    seenSmiles.insert(canonical)
                    if let key = structure.inchiKey { seenInchiKeys.insert(key) }
                    results.append(ExtractedCandidate(
                        label: entry.name,
                        rawInput: entry.smiles,
                        blockId: block.id,
                        pageIndex: block.pageIdx,
                        quote: entry.name,
                        structure: structure
                    ))
                }
            }
        }
        return results
    }

    static func extractAndPersist(
        paperId: String,
        document: SourceDocument,
        blocks: [Block],
        library: PaperLibrary,
        engine: ChemicalStructureService
    ) async throws -> Int {
        let existingRevisions = try await library.chemistryRevisions(paperId: paperId)
        let currentRevision = existingRevisions.first { $0.documentId == document.id && $0.documentRevision == document.revision }
        let existingMolecules = currentRevision?.molecules ?? []

        let candidates = try await extract(from: blocks, existingMolecules: existingMolecules, engine: engine)
        guard !candidates.isEmpty else { return 0 }

        var molecules = existingMolecules
        var evidence = currentRevision?.evidence ?? []
        let jobId = currentRevision?.providerJobId ?? "inline-text-\(document.revision)"

        for candidate in candidates {
            let evidenceId = UUID().uuidString.lowercased()
            let region = try candidate.pageIndex.map { try EvidenceRegion(pageIndex: $0) }
            let entity = try await library.registerChemicalStructure(candidate.structure)
            let quoteHash = SHA256.hash(data: Data(candidate.quote.utf8))
                .map { String(format: "%02x", $0) }.joined()
            evidence.append(SourceEvidence(
                id: evidenceId,
                paperId: paperId,
                documentId: document.id,
                documentRevision: document.revision,
                region: region,
                blockId: candidate.blockId,
                quote: candidate.quote,
                quoteHash: quoteHash
            ))
            var structure = candidate.structure
            structure.structureSource = "paper_text"
            molecules.append(MoleculeOccurrence(
                id: UUID().uuidString.lowercased(),
                documentId: document.id,
                documentRevision: document.revision,
                providerJobId: jobId,
                providerMoleculeId: nil,
                label: candidate.label,
                smilesExpanded: candidate.rawInput,
                smilesUnexpanded: candidate.rawInput,
                molBlock: structure.molBlock ?? "",
                svg: structure.svg,
                evidenceId: evidenceId,
                entityId: entity?.id,
                entityRevision: entity?.revision,
                computedStructure: structure,
                labelOrigin: .paperText,
                name: candidate.label.isEmpty ? nil : ChemicalField(
                    value: candidate.label,
                    rawValue: candidate.label,
                    origin: .paperText,
                    evidenceIds: [evidenceId]
                ),
                handlingBlockIds: [candidate.blockId],
                reviewState: .unreviewed,
                structureSource: "paper_text",
                structureConflict: nil,
                fragmentCount: structure.fragmentCount,
                isMultiCoreMixture: structure.isMultiCoreMixture,
                parentCanonicalSmiles: structure.parentCanonicalSmiles,
                parentInchiKey: structure.parentInchiKey,
                hasPlaceholderAtom: false
            ))
        }

        let rawData: Data
        if let prev = currentRevision {
            let prevRaw = library.layout.paperDir(paperId)
                .appendingPathComponent("chem/revisions/\(prev.id)/raw.json")
            rawData = (try? Data(contentsOf: prevRaw)) ?? Data("{\"source\":\"paper_text\"}".utf8)
        } else {
            rawData = Data("{\"source\":\"paper_text\"}".utf8)
        }

        let updated = ChemistryRevision(
            id: UUID().uuidString.lowercased(),
            documentId: document.id,
            documentRevision: document.revision,
            providerJobId: jobId,
            molecules: molecules,
            reactions: currentRevision?.reactions ?? [],
            experiments: currentRevision?.experiments ?? [],
            evidence: evidence,
            createdAt: PaperLibrary.now()
        )
        try await library.saveChemistryRevision(updated, rawData: rawData, paperId: paperId)
        return candidates.count
    }

    // MARK: - Tokenization & Filtering

    nonisolated static func candidateTokens(in text: String) -> [String] {
        var found: [String] = []
        var seen = Set<String>()

        func add(_ raw: String) {
            let cleaned = trimTrailingUnbalancedPunctuation(raw)
            guard isPlausibleInlineStructureToken(cleaned), seen.insert(cleaned).inserted else { return }
            found.append(cleaned)
        }

        let nsText = text as NSString
        // 1. Explicit InChI=1S/... tokens
        if let inchiRegex = try? NSRegularExpression(pattern: #"InChI=1S/[^\s,;'"<>\]\)]+"#) {
            for match in inchiRegex.matches(in: text, range: NSRange(location: 0, length: nsText.length)) {
                add(nsText.substring(with: match.range))
            }
        }

        // 2. Context-anchored SMILES: "SMILES: ...", "SMILES = ..."
        if let anchoredRegex = try? NSRegularExpression(
            pattern: #"(?i)\bSMILES\s*[:=]\s*`?([A-Za-z0-9@+\-\[\]\(\)\\/#=%\.\*]{6,300})`?"#
        ) {
            for match in anchoredRegex.matches(in: text, range: NSRange(location: 0, length: nsText.length)) where match.numberOfRanges > 1 {
                add(nsText.substring(with: match.range(at: 1)))
            }
        }

        // 3. Standalone structural SMILES tokens (require ring digits or bond/branch symbols)
        for rawWord in text.split(whereSeparator: \.isWhitespace) {
            var token = String(rawWord)
            if token.hasPrefix("`") && token.hasSuffix("`") && token.count > 2 {
                token = String(token.dropFirst().dropLast())
            }
            if token.hasPrefix("(") && token.hasSuffix(")") && token.count > 2 {
                let inner = String(token.dropFirst().dropLast())
                var depth = 0
                var balanced = true
                for ch in inner {
                    if ch == "(" { depth += 1 }
                    else if ch == ")" {
                        depth -= 1
                        if depth < 0 { balanced = false; break }
                    }
                }
                if balanced && depth == 0 {
                    token = inner
                }
            }
            add(token)
        }

        return found
    }

    nonisolated private static func trimTrailingUnbalancedPunctuation(_ input: String) -> String {
        var s = input.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:'\"!?<>"))
        while s.hasPrefix("(") && !s.contains(")") {
            s.removeFirst()
        }
        while s.hasSuffix(")") {
            let opens = s.filter { $0 == "(" }.count
            let closes = s.filter { $0 == ")" }.count
            if closes > opens { s.removeLast() } else { break }
        }
        while s.hasSuffix("]") {
            let opens = s.filter { $0 == "[" }.count
            let closes = s.filter { $0 == "]" }.count
            if closes > opens { s.removeLast() } else { break }
        }
        return s.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:'\"!?<>"))
    }

    nonisolated static func isPlausibleInlineStructureToken(_ token: String) -> Bool {
        if token.hasPrefix("InChI=1S/") { return token.count >= 14 && token.count <= 500 }
        guard token.count >= 8, token.count <= 300 else { return false }

        let lowered = token.lowercased()
        if lowered.hasPrefix("http://") || lowered.hasPrefix("https://") || lowered.hasPrefix("www.") { return false }
        if lowered.contains("://") || lowered.hasPrefix("doi:") { return false }
        if token.range(of: #"^10\.\d{4,9}/"#, options: .regularExpression) != nil { return false }
        if token.range(of: #"\.(com|org|edu|gov|io|net|pdf|png|jpg|json|csv|sdf)\b"#, options: [.regularExpression, .caseInsensitive]) != nil { return false }
        if token.contains("\\frac") || token.contains("\\alpha") || token.contains("\\beta") { return false }

        // Must consist solely of valid SMILES characters
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789@+-[]()\\/#=%.*")
        guard token.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }

        // Must contain chemical structure markers (branches/rings/double/triple bonds/aromatic lower-case ring atoms)
        let hasStructureSyntax = token.contains("=") || token.contains("#")
            || (token.contains("(") && token.contains(")"))
            || (token.contains("[") && token.contains("]"))
            || token.range(of: #"[cCnNoOsS][1-9]"#, options: .regularExpression) != nil
        guard hasStructureSyntax else { return false }

        // Reject pure citations like [1,2] or [b482d47-0027]
        if token.hasPrefix("[") && token.hasSuffix("]") && !token.contains("=") && !token.contains("(") && !token.contains("C") {
            return false
        }
        // Must contain at least one organic element symbol C, c, N, n, O, o
        return token.contains("C") || token.contains("c") || token.contains("N") || token.contains("n")
    }

    nonisolated private static func matchesCatalyst(_ entry: CatalystEntry, in text: String) -> Bool {
        let names = [entry.name] + entry.aliases
        return names.contains { alias in
            guard alias.count >= 3 else { return false }
            let escaped = NSRegularExpression.escapedPattern(for: alias)
            let pattern = "(?<![A-Za-z0-9])" + escaped + "(?![A-Za-z0-9])"
            return text.range(of: pattern, options: .regularExpression) != nil
        }
    }

    nonisolated private static func stripHTML(_ html: String) -> String {
        guard !html.isEmpty else { return "" }
        return html.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
    }
}
