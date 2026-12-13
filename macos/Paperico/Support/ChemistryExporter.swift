import AppKit
import UniformTypeIdentifiers

@MainActor
enum ChemistryExporter {
    static func exportMolecules(
        _ records: [ChemistryExportMoleculeRecord],
        format: ChemistryExportFormat,
        defaultName: String = "paperico-molecules",
        includeConflictedOrRejected: Bool = false
    ) async throws {
        let content: String
        switch format {
        case .sdf:
            content = ChemistryExportFormatter.sdf(records, includeConflictedOrRejected: includeConflictedOrRejected)
        case .smi:
            content = ChemistryExportFormatter.smi(records, includeConflictedOrRejected: includeConflictedOrRejected)
        case .csv:
            content = ChemistryExportFormatter.moleculesCSV(records, delimiter: ",", includeConflictedOrRejected: includeConflictedOrRejected)
        case .tsv:
            content = ChemistryExportFormatter.moleculesCSV(records, delimiter: "\t", includeConflictedOrRejected: includeConflictedOrRejected)
        case .reactionJSON:
            throw PipelineError("分子导出不支持反应 JSON 格式。")
        }
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PipelineError("没有符合条件的可导出分子结构（已自动排除冲突或驳回条目）。")
        }
        try await saveData(Data(content.utf8), defaultFileName: sanitizedName(defaultName) + "." + format.fileExtension, format: format, title: "导出分子结构")
    }

    static func exportReactions(
        _ records: [ChemistryExportReactionRecord],
        format: ChemistryExportFormat,
        defaultName: String = "paperico-reactions",
        includeRejected: Bool = false
    ) async throws {
        let data: Data
        switch format {
        case .csv:
            data = Data(ChemistryExportFormatter.reactionsCSV(records, delimiter: ",", includeRejected: includeRejected).utf8)
        case .tsv:
            data = Data(ChemistryExportFormatter.reactionsCSV(records, delimiter: "\t", includeRejected: includeRejected).utf8)
        case .reactionJSON:
            data = try ChemistryExportFormatter.reactionsJSON(records, includeRejected: includeRejected)
        case .sdf, .smi:
            throw PipelineError("反应列表导出请使用 CSV、TSV 或 JSON 格式。")
        }
        guard !data.isEmpty else { throw PipelineError("没有可导出的反应记录。") }
        try await saveData(data, defaultFileName: sanitizedName(defaultName) + "." + format.fileExtension, format: format, title: "导出反应数据")
    }

    private static func saveData(
        _ data: Data,
        defaultFileName: String,
        format: ChemistryExportFormat,
        title: String
    ) async throws {
        let panel = NSSavePanel()
        panel.title = title
        panel.prompt = "导出"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = defaultFileName
        switch format {
        case .sdf:
            panel.allowedContentTypes = [UTType(filenameExtension: "sdf") ?? .plainText]
        case .smi:
            panel.allowedContentTypes = [UTType(filenameExtension: "smi") ?? .plainText]
        case .csv:
            panel.allowedContentTypes = [.commaSeparatedText]
        case .tsv:
            panel.allowedContentTypes = [.tabSeparatedText]
        case .reactionJSON:
            panel.allowedContentTypes = [.json]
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
        try data.write(to: url, options: .atomic)
    }

    private static func sanitizedName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "paperico-chemistry" : trimmed
        return base
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
    }
}
