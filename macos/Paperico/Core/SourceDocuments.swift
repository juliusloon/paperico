import Foundation
import CryptoKit

/// The library actor owns document registration and history alongside the original paper files.
extension PaperLibrary {
    func sourceDocuments(paperId: String) throws -> [SourceDocument] {
        guard let paper = paper(id: paperId) else { throw PipelineError("论文不存在或已移入回收站。") }
        let url = paperDir(paperId).appendingPathComponent("documents.json")
        let registered: [SourceDocument] = try LibraryFiles.readJSON(url, decoder: documentDecoder()) ?? []
        if !registered.isEmpty { return registered }
        let source = pdfURL(paperId)
        guard FileManager.default.fileExists(atPath: source.path) else { return [] }
        let digest = try documentHash(Data(contentsOf: source))
        return [SourceDocument(id: "main-\(paperId)", paperId: paperId, role: .main,
            originalFileName: paper.originalFileName, relativePath: "pdfs/\(paperId).pdf",
            contentHash: digest, revision: digest, createdAt: paper.createdAt)]
    }

    @discardableResult
    func addSourceDocument(paperId: String, fileName: String, data: Data,
                           role: SourceDocumentRole = .supplement) throws -> SourceDocument {
        guard paper(id: paperId) != nil else { throw PipelineError("论文不存在或已移入回收站。") }
        guard role != .main else { throw PipelineError("请通过论文导入入口添加正文。") }
        let fileExtension = URL(fileURLWithPath: fileName).pathExtension.lowercased()
        guard ["pdf", "csv", "tsv"].contains(fileExtension), !data.isEmpty else {
            throw PipelineError("补充材料支持 PDF、CSV 和 TSV。")
        }
        if fileExtension == "pdf", !data.starts(with: Data("%PDF-".utf8)) {
            throw PipelineError("所选文件不是有效的 PDF。", .pdfMissing)
        }
        var documents = try sourceDocuments(paperId: paperId)
        let hash = documentHash(data)
        if let existing = documents.first(where: { $0.contentHash == hash }) { return existing }
        let id = UUID().uuidString.lowercased()
        let path = "papers/\(paperId)/documents/\(id)/source.\(fileExtension)"
        let document = SourceDocument(id: id, paperId: paperId, role: role,
            originalFileName: URL(fileURLWithPath: fileName).lastPathComponent,
            relativePath: path, contentHash: hash, revision: hash, createdAt: Self.now())
        let file = dataRoot.appendingPathComponent(path)
        try LibraryFiles.writeData(data, to: file)
        documents.append(document)
        do {
            try LibraryFiles.writeJSON(documents,
                to: paperDir(paperId).appendingPathComponent("documents.json"), encoder: documentEncoder())
        } catch {
            // A failed registration can be retried without publishing a missing source.
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            throw error
        }
        return document
    }

    /// Preserve original bytes and block snapshots before an active parsed document is replaced.
    @discardableResult
    func snapshotDocument(paperId: String, documentId: String, blocks: [Block]) throws -> DocumentSnapshot {
        guard let document = try sourceDocuments(paperId: paperId).first(where: { $0.id == documentId }),
              let source = layout.fileURL(forRelativePath: document.relativePath) else {
            throw PipelineError("未找到证据对应的源文件。", .pdfMissing)
        }
        let bytes = try Data(contentsOf: source)
        guard documentHash(bytes) == document.contentHash else {
            throw PipelineError("源文件已变化，请重新登记后解析。", .storageFailed)
        }
        let blockData = try documentEncoder().encode(blocks)
        let parseRevision = documentHash(blockData)
        let prefix = "papers/\(paperId)/source-history/\(document.id)/\(document.revision)/\(parseRevision)"
        let sourcePath = "\(prefix)/source.\(source.pathExtension)"
        let blocksPath = "\(prefix)/blocks.json"
        let directory = dataRoot.appendingPathComponent(prefix, isDirectory: true)
        let snapshot = DocumentSnapshot(document: document, parseRevision: parseRevision,
            sourceRelativePath: sourcePath, blocksRelativePath: blocksPath, createdAt: Self.now())
        let manifest = directory.appendingPathComponent("manifest.json")
        if FileManager.default.fileExists(atPath: manifest.path) {
            return try documentDecoder().decode(DocumentSnapshot.self, from: Data(contentsOf: manifest))
        }
        try LibraryFiles.writeData(bytes, to: dataRoot.appendingPathComponent(sourcePath))
        try LibraryFiles.writeData(blockData, to: dataRoot.appendingPathComponent(blocksPath))
        // The manifest publishes a complete immutable snapshot.
        try LibraryFiles.writeJSON(snapshot, to: manifest, encoder: documentEncoder())
        return snapshot
    }

    func snapshotURL(paperId: String, documentId: String, documentRevision: String,
                     parseRevision: String) throws -> URL? {
        guard paper(id: paperId) != nil else { throw PipelineError("论文不存在或已移入回收站。") }
        let ids = [paperId, documentId, documentRevision, parseRevision]
        guard ids.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
        } }) else { throw PipelineError("证据版本标识无效。") }
        let prefix = "papers/\(paperId)/source-history/\(documentId)/\(documentRevision)/\(parseRevision)"
        guard let manifest = layout.fileURL(forRelativePath: "\(prefix)/manifest.json") else { return nil }
        let snapshot = try documentDecoder().decode(DocumentSnapshot.self, from: Data(contentsOf: manifest))
        return layout.fileURL(forRelativePath: snapshot.sourceRelativePath)
    }

    private func documentHash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func documentEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private func documentDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }
}
