import AppKit
import UniformTypeIdentifiers

/// Owns the native save panel and writes only to the location chosen by the user.
@MainActor
enum MarkdownExporter {
    static func export(_ note: Note) async throws {
        let panel = NSSavePanel()
        panel.title = "导出阅读笔记"
        panel.prompt = "导出"
        panel.allowedContentTypes = [UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        let title = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
        panel.nameFieldStringValue = (title.isEmpty ? "paper-note" : title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")) + ".md"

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
        try Data(note.markdownContent.utf8).write(to: url, options: .atomic)
    }

    /// Exports notes for multiple papers into a user-selected directory via `NSOpenPanel`.
    static func exportBatch(_ items: [(paper: PaperListItem, notes: [Note])]) async throws -> Int {
        let nonEmpty = items.filter { !$0.notes.isEmpty }
        guard !nonEmpty.isEmpty else { return 0 }

        let panel = NSOpenPanel()
        panel.title = "选择批量导出笔记文件夹"
        panel.prompt = "导出到此文件夹"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false

        let response = await withCheckedContinuation { continuation in
            if let window = NSApp.keyWindow {
                panel.beginSheetModal(for: window) { continuation.resume(returning: $0) }
            } else {
                panel.begin { continuation.resume(returning: $0) }
            }
        }
        guard response == .OK, let directory = panel.url else { return 0 }
        let scoped = directory.startAccessingSecurityScopedResource()
        defer { if scoped { directory.stopAccessingSecurityScopedResource() } }

        var usedNames: Set<String> = []
        var exported = 0
        for (paper, notes) in nonEmpty {
            for note in notes {
                let filename = BibliographyExportFormatter.noteFilename(for: paper, note: note, existingNames: &usedNames)
                let fileURL = directory.appendingPathComponent(filename)
                try Data(note.markdownContent.utf8).write(to: fileURL, options: .atomic)
                exported += 1
            }
        }
        return exported
    }
}
