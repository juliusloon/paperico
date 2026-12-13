import AppKit
import UniformTypeIdentifiers

/// Owns native save panels for exporting bibliographic metadata (`.bib` / `.ris`).
@MainActor
enum BibliographyExporter {
    enum Format {
        case bibtex
        case ris

        var title: String {
            switch self {
            case .bibtex: return "导出 BibTeX 书目"
            case .ris: return "导出 RIS 书目"
            }
        }

        var defaultFilename: String {
            switch self {
            case .bibtex: return "paperico-references.bib"
            case .ris: return "paperico-references.ris"
            }
        }

        var contentType: UTType {
            switch self {
            case .bibtex: return UTType(filenameExtension: "bib") ?? .plainText
            case .ris: return UTType(filenameExtension: "ris") ?? .plainText
            }
        }
    }

    static func export(_ papers: [PaperListItem], format: Format) async throws {
        let content: String
        switch format {
        case .bibtex: content = BibliographyExportFormatter.bibtex(papers)
        case .ris: content = BibliographyExportFormatter.ris(papers)
        }
        guard !content.isEmpty else { return }

        let panel = NSSavePanel()
        panel.title = format.title
        panel.prompt = "导出"
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        if papers.count == 1, let only = papers.first {
            let stem = BibliographyExportFormatter.sanitizeFilename(only.displayTitle)
            panel.nameFieldStringValue = "\(stem).\(format == .bibtex ? "bib" : "ris")"
        } else {
            panel.nameFieldStringValue = format.defaultFilename
        }

        let response = await withCheckedContinuation { continuation in
            if let window = NSApp.keyWindow {
                panel.beginSheetModal(for: window) { continuation.resume(returning: $0) }
            } else {
                panel.begin { continuation.resume(returning: $0) }
            }
        }
        guard response == .OK, let url = panel.url else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try Data(content.utf8).write(to: url, options: .atomic)
    }
}
