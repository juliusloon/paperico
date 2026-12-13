import Foundation

enum LibraryContextRetriever {
    struct Candidate: Equatable, Sendable { let paper: PaperListItem; let score: Int }
    static let topK = 4
    static let totalBudget = 10_000
    static let briefBudget = 2_400

    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : " " }.joined()
    }
    static func terms(_ query: String) -> [String] {
        let stop = Set(["the", "a", "an", "and", "in", "of", "to", "is", "what", "how", "paper", "papers", "论文", "如何", "什么", "哪些", "方法"])
        var tokens = normalized(String(query.prefix(1000))).split(whereSeparator: { $0.isWhitespace }).map(String.init)
        for token in tokens where token.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) && token.count > 2 {
            let chars = Array(token)
            tokens += (0..<chars.count-1).map { String(chars[$0...$0+1]) }
        }
        return Array(Set(tokens.filter { !stop.contains($0) && !$0.isEmpty })).sorted()
    }
    static func rank(query: String, papers: [PaperListItem], methods: [MethodIndexItem], excluding: String?, limit: Int = topK,
                     chemistryIndex: [String: ReadingIndex] = [:], fallbackBlocks: [String: [Block]] = [:]) -> [Candidate] {
        let terms = terms(query)
        guard !terms.isEmpty, limit > 0 else { return [] }
        var methodFields: [String: [(String, Int)]] = [:]
        for method in methods {
            let fields = [(normalized(method.name), 6), (normalized(method.definitionZh), 3)]
            for paper in method.papers { methodFields[paper.paperId, default: []] += fields }
        }
        var candidates: [Candidate] = []
        for paper in papers where paper.id != excluding {
            let chem = chemistryIndex[paper.id]
            let chemFields: [(String, Int)] = chem.map {
                [
                    (normalized($0.molecules.map(\.text).joined(separator: " ")), 5),
                    (normalized($0.reactions.map(\.text).joined(separator: " ")), 5),
                ]
            } ?? []
            var fields = [(paper.title + " " + paper.titleZh, 8), (paper.tldr, 4), (paper.domainTags.joined(separator: " "), 6),
                          (paper.authors.joined(separator: " "), 3), (paper.year.map(String.init) ?? "", 2), (paper.venue, 2)]
                .map { (normalized($0.0), $0.1) } + (methodFields[paper.id] ?? []) + chemFields
            if let rawBlocks = fallbackBlocks[paper.id], !rawBlocks.isEmpty,
               (paper.status == "error" || paper.status == "parsed" || paper.tldr.isEmpty) {
                let rawJoined = rawBlocks.prefix(120)
                    .map { [$0.sectionTitle, $0.textOriginal, $0.captionOriginal, $0.tableHtml].filter { !$0.isEmpty }.joined(separator: " ") }
                    .joined(separator: " ")
                fields.append((normalized(String(rawJoined.prefix(24_000))), 2))
            }
            let score = fields.reduce(0) { sum, field in sum + terms.filter { field.0.contains($0) }.count * field.1 }
            if score > 0 { candidates.append(Candidate(paper: paper, score: score)) }
        }
        return candidates.sorted { $0.score == $1.score ? $0.paper.id < $1.paper.id : $0.score > $1.score }.prefix(limit).map { $0 }
    }

    /// Strict whole-line clipping also bounds heading-heavy papers.
    static func clipLines(_ text: String, budget: Int) -> String {
        var lines: [String] = [], remaining = max(0, budget)
        for line in text.components(separatedBy: "\n") {
            let cost = line.count + (lines.isEmpty ? 0 : 1)
            if cost > remaining { continue }
            lines.append(line); remaining -= cost
        }
        return lines.joined(separator: "\n")
    }

    static func brief(detail: PaperDetail, budget: Int, registry: inout ChatSourceRegistry, chemistrySummary: String = "", query: String = "") -> String {
        let title = String(detail.paper.displayTitle.prefix(200))
        let chemSection = chemistrySummary.isEmpty ? "" : "\n【化学分子与反应摘要】\n" + chemistrySummary
        let prefix = "论文：\(title)\n" + String(detail.paper.tldr.prefix(400)) + chemSection
        let logicBody = ChatContextBuilder.buildPaperContext(blocks: detail.blocks, entities: detail.entities)
        let hasOneLiners = detail.blocks.contains { !$0.oneLiner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard budget >= 24 else { return "" }
        var draft = registry
        let token = draft.register(kind: .paper, paperId: detail.paper.id, title: title)
        var result = "[\(token)]"
        for line in (prefix + "\n" + logicBody).components(separatedBy: "\n") {
            var proposed = draft
            let translated = proposed.tokenize(line, paper: detail.paper, blocks: detail.blocks)
            guard result.count + 1 + translated.count <= budget else { continue }
            result += "\n" + translated
            draft = proposed
        }
        if !hasOneLiners && !detail.blocks.isEmpty {
            let remainingBudget = budget - result.count - 1
            if remainingBudget > 40 {
                let rawSnippetText = rawBlockSnippets(query: query, paper: detail.paper, blocks: detail.blocks, budget: remainingBudget, registry: &draft)
                if !rawSnippetText.isEmpty {
                    result += "\n" + rawSnippetText
                }
            }
        }
        registry = draft
        return result
    }

    /// Fallback snippet retrieval for sibling papers with parsed `blocks.json` but missing Step 3 summaries (e.g. `error` / `parsed`).
    static func rawBlockSnippets(query: String, paper: PaperListItem, blocks: [Block], budget: Int, registry: inout ChatSourceRegistry) -> String {
        guard budget >= 40, !blocks.isEmpty else { return "" }
        let queryTerms = terms(query)
        let scored = blocks.compactMap { block -> (block: Block, score: Int, text: String)? in
            let text = [block.captionOriginal, block.textOriginal, block.tableHtml]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            guard !text.isEmpty else { return nil }
            let norm = normalized(text)
            let hits = queryTerms.isEmpty ? 0 : queryTerms.filter { norm.contains($0) }.count
            return (block, hits, text)
        }
        let ranked = scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.block.order < rhs.block.order
        }.prefix(8)

        var lines: [String] = []
        var used = 0
        var draft = registry
        for item in ranked {
            let clipped = ChatContextBuilder.clipText(item.text, limit: 360)
            let token = draft.register(kind: .block, paperId: paper.id, blockId: item.block.id, title: paper.displayTitle)
            let line = "[\(token)] \(clipped)"
            let cost = line.count + (lines.isEmpty ? 0 : 1)
            guard used + cost <= budget else { continue }
            lines.append(line)
            used += cost
        }
        registry = draft
        return lines.joined(separator: "\n")
    }
}
