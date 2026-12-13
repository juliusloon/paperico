import Foundation

/// Pure bibliographic and batch Markdown export formatting for `PapericoCore`.
enum BibliographyExportFormatter {

    static func bibtex(_ papers: [PaperListItem]) -> String {
        guard !papers.isEmpty else { return "" }
        var usedKeys: Set<String> = []
        return papers.map { paper in
            let key = uniqueCiteKey(for: paper, used: &usedKeys)
            let isConference = isConferenceVenue(paper.venue)
            let entryType = isConference ? "inproceedings" : "article"
            var fields: [(String, String)] = []

            let title = paper.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let display = title.isEmpty ? paper.displayTitle : title
            fields.append(("title", "{\(escapeBibTeX(display))}"))

            let authors = paper.authors.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !authors.isEmpty {
                fields.append(("author", authors.map(escapeBibTeX).joined(separator: " and ")))
            }
            if let year = paper.year {
                fields.append(("year", String(year)))
            }
            let venue = paper.venue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !venue.isEmpty {
                fields.append((isConference ? "booktitle" : "journal", escapeBibTeX(venue)))
            }
            if let doi = paper.doi?.trimmingCharacters(in: .whitespacesAndNewlines), !doi.isEmpty {
                fields.append(("doi", escapeBibTeX(doi)))
            }
            if let arxiv = paper.arxivId?.trimmingCharacters(in: .whitespacesAndNewlines), !arxiv.isEmpty {
                fields.append(("eprint", escapeBibTeX(arxiv)))
                fields.append(("archivePrefix", "arXiv"))
            }
            let tags = paper.domainTags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !tags.isEmpty {
                fields.append(("keywords", tags.map(escapeBibTeX).joined(separator: ", ")))
            }

            let body = fields.map { name, value in
                "  \(name) = {\(value)}"
            }.joined(separator: ",\n")
            return "@\(entryType){\(key),\n\(body)\n}"
        }.joined(separator: "\n\n") + "\n"
    }

    static func ris(_ papers: [PaperListItem]) -> String {
        guard !papers.isEmpty else { return "" }
        return papers.map { paper in
            let isConference = isConferenceVenue(paper.venue)
            var lines: [String] = ["TY  - \(isConference ? "CONF" : "JOUR")"]

            let title = paper.title.trimmingCharacters(in: .whitespacesAndNewlines)
            lines.append("TI  - \(sanitizeRIS(title.isEmpty ? paper.displayTitle : title))")

            for author in paper.authors.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }).filter({ !$0.isEmpty }) {
                lines.append("AU  - \(sanitizeRIS(author))")
            }
            if let year = paper.year {
                lines.append("PY  - \(year)")
            }
            let venue = paper.venue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !venue.isEmpty {
                lines.append("\(isConference ? "T2" : "JO")  - \(sanitizeRIS(venue))")
            }
            if let doi = paper.doi?.trimmingCharacters(in: .whitespacesAndNewlines), !doi.isEmpty {
                lines.append("DO  - \(sanitizeRIS(doi))")
            }
            if let arxiv = paper.arxivId?.trimmingCharacters(in: .whitespacesAndNewlines), !arxiv.isEmpty {
                lines.append("N1  - arXiv:\(sanitizeRIS(arxiv))")
            }
            for tag in paper.domainTags.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }).filter({ !$0.isEmpty }) {
                lines.append("KW  - \(sanitizeRIS(tag))")
            }
            lines.append("ER  - ")
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n") + "\n"
    }

    static func noteFilename(for paper: PaperListItem, note: Note, existingNames: inout Set<String>) -> String {
        let rawTitle = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = paper.displayTitle
        let base = sanitizeFilename(rawTitle.isEmpty ? fallback : rawTitle)
        var candidate = "\(base).md"
        var suffix = 2
        while existingNames.contains(candidate.lowercased()) {
            candidate = "\(base)-\(suffix).md"
            suffix += 1
        }
        existingNames.insert(candidate.lowercased())
        return candidate
    }

    static func sanitizeFilename(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let invalid = CharacterSet(charactersIn: "/\\:?*\"<>|\n\r\t")
        let replaced = trimmed.unicodeScalars.map { invalid.contains($0) ? Character("-") : Character($0) }
        let collapsed = String(replaced)
            .split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return collapsed.isEmpty ? "paper-note" : String(collapsed.prefix(120))
    }

    static func escapeBibTeX(_ raw: String) -> String {
        var result = ""
        result.reserveCapacity(raw.count)
        for ch in raw {
            switch ch {
            case "\\": result += "\\textbackslash{}"
            case "{": result += "\\{"
            case "}": result += "\\}"
            case "&": result += "\\&"
            case "%": result += "\\%"
            case "$": result += "\\$"
            case "#": result += "\\#"
            case "_": result += "\\_"
            case "~": result += "\\textasciitilde{}"
            case "^": result += "\\textasciicircum{}"
            case "\n", "\r": result += " "
            default: result.append(ch)
            }
        }
        return result
    }

    private static func sanitizeRIS(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }

    private static func isConferenceVenue(_ venue: String) -> Bool {
        let lowered = venue.lowercased()
        let markers = ["proceedings", "conference", "symposium", "workshop", "neurips", "icml", "iclr", "acl", "emnlp", "cvpr", "aaai", "ijcai"]
        return markers.contains { lowered.contains($0) }
    }

    private static func uniqueCiteKey(for paper: PaperListItem, used: inout Set<String>) -> String {
        let authorToken: String = {
            guard let first = paper.authors.first?.trimmingCharacters(in: .whitespacesAndNewlines), !first.isEmpty else {
                return "paper"
            }
            let lastName: String
            if let comma = first.firstIndex(of: ",") {
                lastName = String(first[..<comma])
            } else {
                lastName = first.split(whereSeparator: \.isWhitespace).last.map(String.init) ?? first
            }
            let ascii = asciiIdentifier(lastName)
            return ascii.isEmpty ? "paper" : ascii
        }()
        let yearToken = paper.year.map(String.init) ?? "nd"
        let idPrefix = asciiIdentifier(String(paper.id.prefix(6)))
        let base = "\(authorToken)\(yearToken)_\(idPrefix.isEmpty ? "item" : idPrefix)"
        var candidate = base
        var counter = 2
        while used.contains(candidate) {
            candidate = "\(base)_\(counter)"
            counter += 1
        }
        used.insert(candidate)
        return candidate
    }

    private static func asciiIdentifier(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return String(folded.unicodeScalars.filter {
            ($0.value >= 97 && $0.value <= 122) || ($0.value >= 48 && $0.value <= 57)
        }.map(Character.init))
    }
}
