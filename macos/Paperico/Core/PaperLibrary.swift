import Foundation
import CryptoKit
import os

/// 数据目录布局(非隔离,视图层可同步取本地文件 URL)。
struct LibraryLayout: Sendable {
    let root: URL

    func pdfURL(_ id: String) -> URL { root.appendingPathComponent("pdfs/\(id).pdf") }
    func paperDir(_ id: String) -> URL { root.appendingPathComponent("papers/\(id)", isDirectory: true) }
    func mineruOutputDir(_ id: String) -> URL { root.appendingPathComponent("mineru_output/\(id)", isDirectory: true) }
    func analysesDir(_ id: String) -> URL { root.appendingPathComponent("analyses/\(id)", isDirectory: true) }
    func blocksFile(_ id: String) -> URL { paperDir(id).appendingPathComponent("blocks.json") }
    func entitiesFile(_ id: String) -> URL { paperDir(id).appendingPathComponent("entities.json") }
    func chatFile(_ id: String) -> URL { paperDir(id).appendingPathComponent("chat.json") }
    func notesFile(_ id: String) -> URL { paperDir(id).appendingPathComponent("notes.json") }

    /// 把相对引用还原成本地文件 URL(Block.imagePath 等)。
    func fileURL(forRelativePath path: String) -> URL? {
        guard !path.isEmpty else { return nil }
        guard !path.hasPrefix("/") else { return nil }
        let base = root.standardizedFileURL.resolvingSymlinksInPath()
        let url = root.appendingPathComponent(path).standardizedFileURL.resolvingSymlinksInPath()
        guard url.path.hasPrefix(base.path + "/") else { return nil }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

/// 本地论文库(替代原 FastAPI 后端的持久层)。
///
/// 数据全部落在 App 沙盒容器内:
///   Application Support/Paperico/
///     library.json                项目 + 论文索引(轻量)
///     pdfs/<id>.pdf               原始 PDF
///     papers/<id>/blocks.json     解析块
///     papers/<id>/entities.json   方法实体
///     papers/<id>/chat.json       对话会话
///     papers/<id>/notes.json      笔记
///     mineru_output/<id>/…        MinerU 解包结果(图片路径按相对引用记录)
///     analyses/<id>/…             LLM 原始响应 sidecar
///
/// Block/ChatMessage 等复用 Models.swift 里的既有 DTO,Codable 序列化,
/// 视图层零改动;image_path/pdf 一律本地文件 URL,不再有 /api/files。
actor PaperLibrary {

    private let root: URL
    let layout: LibraryLayout
    private var index = LibraryIndex()
    private var committedIndex = LibraryIndex()
    private var loaded = false
    private var cachedMethodGrouped: [String: [(entity: MethodEntity, paperId: String)]]?
    private var cachedReadingIndexes: [String: (stamp: String, value: ReadingIndex)] = [:]
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(root: URL? = nil) {
        let base = root ?? AppPaths.appSupport
        self.root = base
        self.layout = LibraryLayout(root: base)
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = e
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        self.decoder = d
    }

    // MARK: - 目录布局

    var dataRoot: URL { root }
    var libraryFile: URL { root.appendingPathComponent("library.json") }
    func pdfURL(_ id: String) -> URL { layout.pdfURL(id) }
    func paperDir(_ id: String) -> URL { layout.paperDir(id) }
    func mineruOutputDir(_ id: String) -> URL { layout.mineruOutputDir(id) }
    func analysesDir(_ id: String) -> URL { layout.analysesDir(id) }
    func blocksFile(_ id: String) -> URL { layout.blocksFile(id) }
    func entitiesFile(_ id: String) -> URL { layout.entitiesFile(id) }
    func chatFile(_ id: String) -> URL { layout.chatFile(id) }
    func notesFile(_ id: String) -> URL { layout.notesFile(id) }

    // MARK: - 装载与落盘

    func load() throws {
        guard !loaded else { return }
        // 迁移前备份:成功迁移后保留(不自动删除),失败时原文件分毫未动。
        let onDiskVersion = try backupIndexBeforeMigration()
        index = try LibraryFiles.readJSON(libraryFile, decoder: decoder) ?? LibraryIndex()
        committedIndex = index
        // 启动对账(对齐 reconcile_interrupted_papers):上次退出时仍在处理中的论文标记为中断。
        let interrupted = ["parsing", "parsed", "normalizing", "analyzing", "reducing"]
        // 迁移本身也是一次改动：把新版本号落盘，下次启动不再重复迁移。
        // 必须比对**磁盘上**的版本——解码后内存里已经是 current 了。
        var changed = onDiskVersion < LibraryIndexMigrations.current
        for i in index.papers.indices where interrupted.contains(index.papers[i].status) {
            index.papers[i].status = "error"
            index.papers[i].errorMessage = "处理在应用退出时被中断，请重新解析或重新翻译。"
            index.papers[i].errorCode = ErrorCode.interruptedByRestart.rawValue
            changed = true
        }
        // Preserve legacy/unrecognized categories alongside all eight presets.
        if let items = try? methodIndex() {
            for item in items where !index.methodGroups.contains(where: { $0.id == item.category }) {
                index.methodGroups.append(MethodGroup(id: item.category, name: item.category))
                changed = true
            }
        }
        if changed { try persistIndex() }
        loaded = true
    }

    /// 复制一份迁移前的 `library.json`，并返回磁盘上的 schema 版本
    /// （无 `library.json` 时返回 current，表示无事可做）。只对 v1（含无版本）
    /// 索引做一次备份：已是当前版本的库不产生副本，避免每次启动堆积文件。
    private func backupIndexBeforeMigration() throws -> Int {
        guard let data = try? Data(contentsOf: libraryFile) else { return LibraryIndexMigrations.current }
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        // A nil key means the unversioned index, i.e. v1.
        let version = (object?["schema_version"] as? Int) ?? 1
        guard version < LibraryIndexMigrations.current else { return version }
        let stamp = Self.now().replacingOccurrences(of: ":", with: "-")
        let backup = libraryFile.deletingLastPathComponent()
            .appendingPathComponent("library.json.bak-v\(version)-\(stamp)")
        guard !FileManager.default.fileExists(atPath: backup.path) else { return version }
        do { try data.write(to: backup, options: .atomic) }
        catch { throw PipelineError("无法备份论文库索引：\(error.localizedDescription)。原文件已保留。", .storageFailed) }
        return version
    }

    private func persistIndex() throws {
        syncProjectPaperCounts()
        do {
            try LibraryFiles.writeJSON(index, to: libraryFile, encoder: encoder)
            committedIndex = index
        } catch {
            index = committedIndex
            throw error
        }
    }

    private func syncProjectPaperCounts() {
        for i in index.projects.indices {
            let scope = collectionScope(index.projects[i].id)
            index.projects[i].paperCount = index.papers.filter { !$0.collectionIds.isDisjoint(with: scope) }.count
        }
    }

    private func invalidateMethodIndexCache() {
        cachedMethodGrouped = nil
    }

    private func invalidateReadingIndexCache(paperId: String? = nil) {
        if let paperId {
            cachedReadingIndexes.removeValue(forKey: paperId)
        } else {
            cachedReadingIndexes.removeAll()
        }
    }

    private func readingIndexStamp(_ id: String) -> String {
        let fm = FileManager.default
        let dir = paperDir(id)
        let chem = dir.appendingPathComponent("chem", isDirectory: true)
        let paths = [
            entitiesFile(id),
            dir.appendingPathComponent("sources.json"),
            chem.appendingPathComponent("current.json"),
            chem.appendingPathComponent("reactions"),
            chem.appendingPathComponent("recommendations")
        ]
        return paths.map { url -> String in
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            let date = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "\(date)"
        }.joined(separator: "|")
    }

    /// Cached variant of `readingIndex(_:)` keyed by file modification stamps so library views avoid redundant JSON decodes.
    func readingIndexCached(_ id: String) throws -> ReadingIndex {
        let stamp = readingIndexStamp(id)
        if let cached = cachedReadingIndexes[id], cached.stamp == stamp {
            return cached.value
        }
        let fresh = try readingIndex(id)
        cachedReadingIndexes[id] = (stamp, fresh)
        return fresh
    }

    private func requirePaper(_ id: String) throws {
        try Task.checkCancellation()
        guard paper(id: id) != nil else {
            throw PipelineError("论文已移入回收站或不存在", .internalError)
        }
    }

    private func paperRecord(_ id: String) -> Int? {
        index.papers.firstIndex { $0.id == id }
    }

    // MARK: - 项目

    func createProject(name: String, description: String,
                       kind: LiteratureCollectionKind = .project,
                       parentId: String? = nil, topicTags: [String] = []) throws -> ProjectGroup {
        let name = try GroupName.validate(name, existing: index.projects.map(\.name))
        try validateCollectionParent(parentId, for: nil)
        let project = ProjectGroup(
            id: Self.newId(), name: name, description: description,
            colorTag: "", paperCount: 0, createdAt: Self.now(),
            kind: kind, parentId: parentId, topicTags: topicTags
        )
        index.projects.append(project)
        try persistIndex()
        return project
    }

    /// Includes descendants so collection counts and filtered queries use the same scope.
    func collectionScope(_ id: String) -> Set<String> {
        var scope: Set<String> = [id]
        var frontier = [id]
        while let parent = frontier.popLast() {
            for child in index.projects where child.parentId == parent && !scope.contains(child.id) {
                scope.insert(child.id)
                frontier.append(child.id)
            }
        }
        return scope
    }

    func listProjects() -> [ProjectGroup] {
        index.projects.map { project in
            var updated = project
            let scope = collectionScope(project.id)
            updated.paperCount = index.papers.filter { !$0.collectionIds.isDisjoint(with: scope) }.count
            return updated
        }
    }

    func updateProject(id: String, name: String, description: String) throws -> ProjectGroup {
        guard let projectIndex = index.projects.firstIndex(where: { $0.id == id }) else {
            throw PipelineError("文献集不存在", .internalError)
        }
        index.projects[projectIndex].name = try GroupName.validate(
            name, existing: index.projects.filter { $0.id != id }.map(\.name))
        index.projects[projectIndex].description = description
        try persistIndex()
        return listProjects().first { $0.id == id } ?? index.projects[projectIndex]
    }

    func configureProject(id: String, kind: LiteratureCollectionKind,
                          parentId: String?, topicTags: [String]) throws {
        guard let position = index.projects.firstIndex(where: { $0.id == id }) else {
            throw PipelineError("文献集不存在")
        }
        try validateCollectionParent(parentId, for: id)
        index.projects[position].kind = kind
        index.projects[position].parentId = parentId
        index.projects[position].topicTags = Array(Set(topicTags.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty })).sorted()
        try persistIndex()
    }

    private func validateCollectionParent(_ parentId: String?, for id: String?) throws {
        guard let parentId else { return }
        guard index.projects.contains(where: { $0.id == parentId }), parentId != id else {
            throw PipelineError("请选择存在的其他文献集作为父级。")
        }
        if let id, collectionScope(id).contains(parentId) {
            throw PipelineError("父级文献集会形成循环。")
        }
        var depth = 1
        var ancestor: String? = parentId
        var visited = Set<String>()
        while let current = ancestor {
            guard visited.insert(current).inserted else { throw PipelineError("文献集层级包含循环。") }
            depth += 1
            ancestor = index.projects.first { $0.id == current }?.parentId
        }
        // Moving a subtree must account for its deepest existing descendant.
        let subtreeDepth: Int
        if let id {
            var depths = [id: 0]
            var frontier = [id]
            while let parent = frontier.popLast() {
                for child in index.projects where child.parentId == parent && depths[child.id] == nil {
                    depths[child.id] = (depths[parent] ?? 0) + 1
                    frontier.append(child.id)
                }
            }
            subtreeDepth = depths.values.max() ?? 0
        } else { subtreeDepth = 0 }
        guard depth + subtreeDepth <= 3 else { throw PipelineError("文献集最多支持三层。") }
    }

    func deleteProject(id: String) throws {
        func unlink(_ paper: inout PaperListItem) {
            if paper.projectId == id { paper.projectId = nil }
            paper.additionalProjectIds.removeAll { $0 == id }
        }
        for i in index.papers.indices { unlink(&index.papers[i]) }
        for i in index.trash.indices { unlink(&index.trash[i].paper) }
        for i in index.projects.indices where index.projects[i].parentId == id {
            index.projects[i].parentId = nil
        }
        index.projects.removeAll { $0.id == id }
        try persistIndex()
    }

    @discardableResult
    func addPapers(paperIds: [String], toProject projectId: String) throws -> Int {
        guard index.projects.contains(where: { $0.id == projectId }) else {
            throw PipelineError("文献集不存在")
        }
        var added = 0
        for id in Set(paperIds) {
            guard let i = paperRecord(id), !index.papers[i].collectionIds.contains(projectId) else { continue }
            index.papers[i].additionalProjectIds.append(projectId)
            added += 1
        }
        try persistIndex()
        return added
    }

    func removePaper(id: String, fromProject projectId: String) throws {
        guard let i = paperRecord(id) else { throw PipelineError("论文不存在") }
        if index.papers[i].projectId == projectId { index.papers[i].projectId = nil }
        index.papers[i].additionalProjectIds.removeAll { $0 == projectId }
        try persistIndex()
    }

    // MARK: - 论文入库

    /// 导入 PDF:落盘 + sha256 去重(对齐 create_paper 的 T1.4 语义)。
    func importPDF(fileData: Data, fileName: String, projectId: String?, metadata: PaperMetadata.Metadata? = nil) throws -> PaperListItem {
        guard fileName.lowercased().hasSuffix(".pdf") else {
            throw PipelineError("Only PDF files are supported", .pdfMissing)
        }
        guard fileData.starts(with: Data("%PDF-".utf8)) else {
            throw PipelineError("The uploaded file is not a valid PDF", .pdfMissing)
        }
        if let metadata, let existing = existingPaper(doi: metadata.doi, arxivId: metadata.arxivId) {
            throw PipelineError("元数据重复：与《\(existing.displayTitle)》相同（id \(existing.id)）", .duplicatePaper)
        }
        let digest = SHA256.hash(data: fileData).map { String(format: "%02x", $0) }.joined()
        if let duplicateId = index.shaByPaperId.first(where: { key, sha in
            sha == digest && index.papers.contains { $0.id == key }
        })?.key,
           let duplicate = index.papers.first(where: { $0.id == duplicateId }) {
            let label = duplicate.displayTitle
            throw PipelineError("与已有论文《\(label)》重复（id \(duplicate.id)）", .duplicatePaper)
        }
        if index.trash.contains(where: { index.shaByPaperId[$0.id] == digest }) {
            throw PipelineError("该 PDF 已在回收站中，请恢复已有论文。", .duplicatePaper)
        }

        let id = Self.newId()
        try LibraryFiles.writeData(fileData, to: pdfURL(id))
        var paper = PaperListItem.empty(id: id)
        paper.projectId = projectId
        paper.sourceType = "pdf_upload"
        paper.originalFileName = fileName
        if let metadata {
            paper.title = metadata.title
            paper.authors = metadata.authors
            paper.year = metadata.year
            paper.venue = metadata.venue
            paper.doi = Self.normalizeDOI(metadata.doi)
            paper.arxivId = Self.normalizeArxivId(metadata.arxivId)
            paper.metaSource = MetaSource.manual
        }
        index.shaByPaperId[id] = digest

        index.papers.insert(paper, at: 0)
        invalidateMethodIndexCache()
        invalidateReadingIndexCache(paperId: id)
        try persistIndex()
        return paper
    }

    // MARK: - URL 导入(暂无 UI 入口,管线保留 pdf_url 提交路径)

    func importSourceURL(_ urlString: String, projectId: String?) throws -> PaperListItem {
        let id = Self.newId()
        var paper = PaperListItem.empty(id: id)
        paper.projectId = projectId
        paper.sourceType = urlString.hasSuffix(".pdf") || urlString.contains("/pdf/") ? "url_pdf" : "url_html"
        paper.originalFileName = String(urlString.split(separator: "/").last?.prefix(100) ?? "")
        index.sourceUrlByPaperId[id] = urlString
        index.papers.insert(paper, at: 0)
        invalidateMethodIndexCache()
        invalidateReadingIndexCache(paperId: id)
        try persistIndex()
        return paper
    }

    func sourceURL(paperId: String) -> String? {
        index.sourceUrlByPaperId[paperId]
    }

    /// 与已有论文相同的 DOI / arXiv ID —— 去重键的第二维度（第一维度是 SHA-256）。
    ///
    /// 调用时机：解析完成、标识符从原文提取并落盘之后，联网查询与模型分析之前
    /// （`PaperPipeline` 通过 `registerIdentifiers` 原子登记后调用本查询）。
    ///
    /// 同一篇论文的两个版本（预印本 + 正式发表）内容不同、SHA 不同，
    /// 但 DOI 相同，应当视为重复。
    func existingPaper(doi: String?, arxivId: String?, excluding id: String? = nil) -> PaperListItem? {
        let normalizedDOI = Self.normalizeDOI(doi)
        let normalizedArxiv = Self.normalizeArxivId(arxivId)
        guard normalizedDOI != nil || normalizedArxiv != nil else { return nil }
        return index.papers.first { record in
            guard record.id != id else { return false }
            if let owner = index.metadataDuplicateByPaperId[record.id],
               index.papers.contains(where: { $0.id == owner }) { return false }
            if let normalizedDOI, Self.normalizeDOI(record.doi) == normalizedDOI { return true }
            if let normalizedArxiv, Self.normalizeArxivId(record.arxivId) == normalizedArxiv { return true }
            return false
        }
    }

    /// Persist identifiers and reserve their owner in one actor turn. Separate
    /// write/query awaits let two concurrent parsers reject each other.
    func registerIdentifiers(_ ids: PaperMetadata.Identifiers, paperId: String) throws -> PaperListItem? {
        try requirePaper(paperId)
        guard let i = paperRecord(paperId), index.papers[i].metaSource != MetaSource.manual else { return nil }
        let duplicate = existingPaper(doi: ids.doi, arxivId: ids.arxivId, excluding: paperId)
        if index.papers[i].doi == nil { index.papers[i].doi = Self.normalizeDOI(ids.doi) }
        if index.papers[i].arxivId == nil { index.papers[i].arxivId = Self.normalizeArxivId(ids.arxivId) }
        // Ownership survives later parse errors/cancellation and restart reconciliation.
        index.metadataDuplicateByPaperId[paperId] = duplicate?.id
        try persistIndex()
        return duplicate
    }

    static func normalizeDOI(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^(?:https?://(?:dx\.)?doi\.org/)"#, with: "",
                                  options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: CharacterSet(charactersIn: ".,;: "))
            .lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }

    /// `arXiv:2501.01234v2` → `2501.01234`（版本后缀不参与去重）。
    static func normalizeArxivId(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.lowercased()
            .replacingOccurrences(of: #"^arxiv[:\s]*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"v\d+$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 写入识别出的元数据。返回是否真的改了内容（`manual` 记录永远返回 false）。
    @discardableResult
    func applyMetadata(paperId: String, _ metadata: PaperMetadata.Metadata) throws -> Bool {
        guard let i = paperRecord(paperId) else { return false }
        let changed = index.papers[i].apply(metadata: metadata)
        if changed { try persistIndex() }
        return changed
    }

    /// 标记为用户手改：此后自动识别不再覆盖。
    func markMetadataManual(paperId: String, fields: Set<String>) throws {
        guard let i = paperRecord(paperId), !fields.isEmpty else { return }
        // 有实际值的字段才置manual，避免"什么都没改"也锁死自动填充。
        let record = index.papers[i]
        let touched = fields.contains { field in
            switch field {
            case "title": return !record.title.isEmpty
            case "authors": return !record.authors.isEmpty
            case "year": return record.year != nil
            case "venue": return !record.venue.isEmpty
            case "doi": return record.doi != nil
            case "arxivId": return record.arxivId != nil
            default: return false
            }
        }
        guard touched, index.papers[i].metaSource != MetaSource.manual else { return }
        index.papers[i].metaSource = MetaSource.manual
        try persistIndex()
    }

    // MARK: - 论文列表/详情

    func listPapers(projectId: String? = nil, status: String? = nil, q: String? = nil) -> [PaperListItem] {
        let query = q?.trimmingCharacters(in: .whitespacesAndNewlines)
        let scope = projectId.flatMap { $0.isEmpty ? nil : collectionScope($0) }
        return index.papers.filter { paper in
            if let scope, paper.collectionIds.isDisjoint(with: scope) { return false }
            if let status, !status.isEmpty, paper.status != status { return false }
            if let query, !query.isEmpty,
               !paper.title.localizedCaseInsensitiveContains(query),
               !paper.titleZh.localizedCaseInsensitiveContains(query),
               !paper.originalFileName.localizedCaseInsensitiveContains(query) { return false }
            return true
        }
    }

    func paper(id: String) -> PaperListItem? {
        index.papers.first { $0.id == id }
    }

    func paperDetail(id: String, markOpened: Bool = true) throws -> PaperDetail {
        guard let record = paper(id: id) else {
            throw PipelineError("没有找到这篇论文", .internalError)
        }
        var detail = PaperDetail(paper: record, blocks: [], entities: [])
        if let blocks: [Block] = try LibraryFiles.readJSON(blocksFile(id), decoder: decoder) {
            detail.blocks = blocks
        }
        let entities: [MethodEntity] = try LibraryFiles.readJSON(entitiesFile(id), decoder: decoder) ?? []
        detail.entities = entities
        // 块级实体引用在读取时构建(后端存关联表,这里由 blockRefs 反推)。
        detail.blocks = detail.blocks.map { block in
            var updated = block
            updated.entityRefs = entities.filter { $0.blockRefs.contains(block.id) }.map(\.id)
            return updated
        }
        // 打开即更新 last_opened_at(对齐 get_paper)。
        if markOpened, let i = paperRecord(id) {
            index.papers[i].lastOpenedAt = Self.now()
            try persistIndex()
            detail.paper = index.papers[i]
        }
        return detail
    }

    func writeBlocks(paperId: String, blocks: [Block]) throws {
        try requirePaper(paperId)
        if let main = try sourceDocuments(paperId: paperId).first(where: { $0.role == .main }) {
            if let previous: [Block] = try LibraryFiles.readJSON(blocksFile(paperId), decoder: decoder) {
                try snapshotDocument(paperId: paperId, documentId: main.id, blocks: previous)
            }
            try snapshotDocument(paperId: paperId, documentId: main.id, blocks: blocks)
        }
        try LibraryFiles.writeJSON(blocks, to: blocksFile(paperId), encoder: encoder)
    }

    /// Persist user-edited blocks and cleanly remap or prune downstream references
    /// (methods, margin annotations, chemistry evidence, and reaction records).
    func saveEditedBlocks(paperId: String, blocks: [Block], remappedBlockIds: [String: String] = [:]) throws {
        try requirePaper(paperId)
        try LibraryFiles.writeJSON(blocks, to: blocksFile(paperId), encoder: encoder)

        let surviving = Set(blocks.map(\.id))
        func resolve(_ id: String) -> String? {
            var current = id
            var visited = Set<String>()
            while let next = remappedBlockIds[current], visited.insert(current).inserted {
                current = next
            }
            return surviving.contains(current) ? current : nil
        }

        // 1. Method entity block references
        let currentEntities = try readEntities(paperId: paperId)
        var updatedEntities = currentEntities
        var entitiesChanged = false
        for i in updatedEntities.indices {
            var seen = Set<String>()
            let mapped = updatedEntities[i].blockRefs.compactMap(resolve).filter { seen.insert($0).inserted }
            if mapped != updatedEntities[i].blockRefs {
                updatedEntities[i].blockRefs = mapped
                entitiesChanged = true
            }
        }
        if entitiesChanged {
            try LibraryFiles.writeJSON(updatedEntities, to: entitiesFile(paperId), encoder: encoder)
            invalidateMethodIndexCache()
            invalidateReadingIndexCache(paperId: paperId)
        }

        // 2. Margin outline/note annotations (preserve block order deterministically)
        let existingAnnotations = try readerAnnotations(paperId: paperId)
        if !existingAnnotations.isEmpty {
            var remappedAnnotations: [String: ReaderNodeAnnotation] = [:]
            let orderById = Dictionary(uniqueKeysWithValues: blocks.map { ($0.id, $0.order) })
            let sortedKeys = existingAnnotations.keys.sorted { lhs, rhs in
                let lhsDirect = resolve(lhs) == lhs
                let rhsDirect = resolve(rhs) == rhs
                if lhsDirect != rhsDirect { return lhsDirect }
                let lo = orderById[lhs] ?? Int.max
                let ro = orderById[rhs] ?? Int.max
                return lo != ro ? lo < ro : lhs < rhs
            }
            for blockId in sortedKeys {
                guard let entry = existingAnnotations[blockId],
                      let targetId = resolve(blockId), !entry.isEmpty else { continue }
                if var existing = remappedAnnotations[targetId] {
                    if (existing.title ?? "").isEmpty, let title = entry.title, !title.isEmpty {
                        existing.title = title
                    }
                    if !entry.note.isEmpty {
                        existing.note = existing.note.isEmpty ? entry.note : "\(existing.note)\n\n\(entry.note)"
                    }
                    remappedAnnotations[targetId] = existing
                } else {
                    remappedAnnotations[targetId] = entry
                }
            }
            if remappedAnnotations != existingAnnotations {
                try saveReaderAnnotations(paperId: paperId, annotations: remappedAnnotations)
            }
        }

        // 3. Chemistry revisions (evidence blockIds & molecule handlingBlockIds)
        if let revisions = try? chemistryRevisions(paperId: paperId) {
            for revision in revisions {
                var updated = revision
                var changed = false
                for i in updated.evidence.indices {
                    if let blockId = updated.evidence[i].blockId {
                        let next = resolve(blockId)
                        if next != blockId {
                            updated.evidence[i].blockId = next
                            changed = true
                        }
                    }
                }
                for i in updated.molecules.indices {
                    if let handlingIds = updated.molecules[i].handlingBlockIds {
                        var seen = Set<String>()
                        let next = handlingIds.compactMap(resolve).filter { seen.insert($0).inserted }
                        if next != handlingIds {
                            updated.molecules[i].handlingBlockIds = next.isEmpty ? nil : next
                            changed = true
                        }
                    }
                }
                if changed {
                    let rawURL = paperDir(paperId).appendingPathComponent("chem/revisions/\(revision.id)/raw.json")
                    if let rawData = try? Data(contentsOf: rawURL) {
                        updated.id = UUID().uuidString.lowercased()
                        updated.createdAt = Self.now()
                        try? saveChemistryRevision(updated, rawData: rawData, paperId: paperId)
                    }
                }
            }
        }

        // 4. Chemical reaction blockIds
        if let sources = try? sourceDocuments(paperId: paperId) {
            for doc in sources {
                if var analysis = try? reactionAnalysis(paperId: paperId, documentId: doc.id) {
                    var changed = false
                    for i in analysis.reactions.indices {
                        var seen = Set<String>()
                        let next = analysis.reactions[i].blockIds.compactMap(resolve).filter { seen.insert($0).inserted }
                        if next != analysis.reactions[i].blockIds {
                            analysis.reactions[i].blockIds = next
                            changed = true
                        }
                    }
                    if changed {
                        try? saveReactionAnalysis(analysis, paperId: paperId)
                    }
                }
            }
        }
    }

    func writeEntities(paperId: String, entities: [MethodEntity]) throws {
        try requirePaper(paperId)
        try LibraryFiles.writeJSON(entities, to: entitiesFile(paperId), encoder: encoder)
        invalidateMethodIndexCache()
        invalidateReadingIndexCache(paperId: paperId)
        let newKeys = Set(entities.map(\.canonicalKey)).filter { index.methodAddedAt[$0] == nil }
        let newCategories = Set(entities.filter { !index.hiddenMethods.contains(methodKey($0.canonicalKey)) }
            .map { index.methodContent[methodKey($0.canonicalKey)]?.category ?? $0.category })
            .subtracting(index.methodGroups.map(\.id)).sorted()
        if !newKeys.isEmpty || !newCategories.isEmpty {
            let timestamp = Self.now()
            for key in newKeys { index.methodAddedAt[key] = timestamp }
            for category in newCategories {
                let label = MethodGroup.presets.first { $0.id == category }?.name ?? category
                let name = index.methodGroups.contains { $0.name == label } ? "\(label)（\(category)）" : label
                index.methodGroups.append(MethodGroup(id: category, name: name))
            }
            try persistIndex()
        }
    }

    func readBlocks(paperId: String) throws -> [Block] {
        try LibraryFiles.readJSON(blocksFile(paperId), decoder: decoder) ?? []
    }

    func readEntities(paperId: String) throws -> [MethodEntity] {
        try LibraryFiles.readJSON(entitiesFile(paperId), decoder: decoder) ?? []
    }

    // MARK: - 状态与元数据

    func setStatus(paperId: String, status: String, errorMessage: String = "", errorCode: String? = nil) throws {
        guard let i = paperRecord(paperId) else { return }
        index.papers[i].status = status
        index.papers[i].errorMessage = errorMessage
        index.papers[i].errorCode = errorCode
        try persistIndex()
    }

    func renamePaper(id: String, title: String) throws -> PaperListItem {
        guard let i = paperRecord(id) else {
            throw PipelineError("Paper not found", .internalError)
        }
        index.papers[i].title = title
        // 用户改过标题即视为手改元数据，自动识别不再覆盖。
        index.papers[i].metaSource = MetaSource.manual
        try persistIndex()
        return index.papers[i]
    }

    /// One actor turn updates all user fields and the manual authority marker.
    @discardableResult
    func editMetadata(id: String, metadata: PaperMetadata.Metadata) throws -> PaperListItem {
        try requirePaper(id)
        guard let i = paperRecord(id) else { throw PipelineError("Paper not found", .internalError) }
        let doi = Self.normalizeDOI(metadata.doi)
        let arxiv = Self.normalizeArxivId(metadata.arxivId)
        if let duplicate = existingPaper(doi: doi, arxivId: arxiv, excluding: id) {
            throw PipelineError("与已有论文《\(duplicate.displayTitle)》的标识符重复", .duplicatePaper)
        }
        index.papers[i].title = metadata.title.trimmingCharacters(in: .whitespacesAndNewlines)
        index.papers[i].authors = metadata.authors.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        index.papers[i].year = metadata.year
        index.papers[i].venue = metadata.venue.trimmingCharacters(in: .whitespacesAndNewlines)
        index.papers[i].doi = doi
        index.papers[i].arxivId = arxiv
        index.papers[i].metaSource = MetaSource.manual
        index.metadataDuplicateByPaperId[id] = nil
        try persistIndex()
        return index.papers[i]
    }

    func movePapers(paperIds: [String], projectId: String?) throws -> Int {
        if let projectId, !index.projects.contains(where: { $0.id == projectId }) {
            throw PipelineError("文献集不存在")
        }
        var moved = 0
        for paperId in Set(paperIds) {
            guard let i = paperRecord(paperId) else { continue }
            index.papers[i].projectId = projectId
            index.papers[i].additionalProjectIds.removeAll { $0 == projectId }
            moved += 1
        }
        try persistIndex()
        return moved
    }

    /// Soft-delete preserves all PDF, parsed content, chat and notes until restored or permanently deleted.
    func deletePaper(id: String) throws {
        guard let record = paper(id: id) else { return }
        index.trash.insert(TrashedPaper(paper: record, deletedAt: Self.now()), at: 0)
        index.papers.removeAll { $0.id == id }
        invalidateMethodIndexCache()
        invalidateReadingIndexCache(paperId: id)
        try persistIndex()
    }

    func listTrash() -> [TrashedPaper] { index.trash }

    // MARK: - 孤儿文件（只报告，不动作）

    /// 启动时扫描一次：`papers/`、`mineru_output/`、`analyses/` 与 `pdfs/` 下
    /// 存在、但索引（含回收站）里没有对应 ID 的条目。
    ///
    /// 只列两层、不递归统计体积——库很大时递归 stat 会拖慢启动，而用户需要的
    /// 只是"这里有东西、占多大"。
    func orphanFiles() -> [OrphanEntry] {
        let known = Set(index.papers.map(\.id)).union(index.trash.map(\.id))
        var found: [OrphanEntry] = []
        let directories: [(String, OrphanEntry.Kind)] = [
            ("papers", .paperDirectory), ("mineru_output", .mineruOutput), ("analyses", .analyses)
        ]
        for (folder, kind) in directories {
            let base = root.appendingPathComponent(folder, isDirectory: true)
            let names = (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
            for name in names.sorted() where !known.contains(name) {
                let url = base.appendingPathComponent(name, isDirectory: true)
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                      isDirectory.boolValue else { continue }
                found.append(OrphanEntry(path: "\(folder)/\(name)", kind: kind,
                                         sizeBytes: Self.directorySize(url)))
            }
        }
        // pdfs/<id>.pdf 没有 id 之外的文件名，单独处理。
        let pdfBase = root.appendingPathComponent("pdfs", isDirectory: true)
        let pdfNames = (try? FileManager.default.contentsOfDirectory(atPath: pdfBase.path)) ?? []
        for name in pdfNames.sorted() where name.hasSuffix(".pdf") {
            let id = String(name.dropLast(4))
            guard !known.contains(id) else { continue }
            let url = pdfBase.appendingPathComponent(name)
            found.append(OrphanEntry(path: "pdfs/\(name)", kind: .pdf, sizeBytes: Self.directorySize(url)))
        }
        return found.sorted { $0.path < $1.path }
    }

    /// 删除一条孤儿记录。**调用方必须先拿到用户显式确认**——这里只负责执行，
    /// 且失败时保留记录以便重试（对齐永久删除的逐步逻辑）。
    func deleteOrphan(_ entry: OrphanEntry) throws {
        guard orphanFiles().contains(entry) else {
            throw PipelineError("这条未引用文件已经不存在了，请刷新后重试。", .storageFailed)
        }
        let url = root.appendingPathComponent(entry.path)
        do { try FileManager.default.removeItem(at: url) }
        catch { throw PipelineError("无法删除 \(entry.path)：\(error.localizedDescription)。请重试。", .storageFailed) }
    }

    /// 目录属性里的粗略体积，不递归遍历。
    private static func directorySize(_ url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
        if values?.isDirectory == true { return 0 }
        return Int64(values?.fileSize ?? 0)
    }

    /// Only an explicitly selected trash entry may be purged. Keep the entry on
    /// failure so cleanup can be retried, including when some files are missing.
    func permanentlyDeletePaper(id: String) throws {
        guard index.trash.contains(where: { $0.id == id }) else {
            throw PipelineError("只能永久删除回收站中的论文。", .storageFailed)
        }
        // Check index persistence before making any irreversible file changes.
        try persistIndex()
        for url in [pdfURL(id), paperDir(id), mineruOutputDir(id), analysesDir(id)] {
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            do { try FileManager.default.removeItem(at: url) }
            catch {
                throw PipelineError("无法永久删除论文文件：\(error.localizedDescription)。请重试删除。", .storageFailed)
            }
        }
        index.trash.removeAll { $0.id == id }
        index.shaByPaperId[id] = nil
        index.sourceUrlByPaperId[id] = nil
        index.metadataDuplicateByPaperId[id] = nil
        try persistIndex()
    }

    func restorePaper(id: String) throws {
        guard let entry = index.trash.first(where: { $0.id == id }) else { return }
        var record = entry.paper
        if let projectId = record.projectId, !index.projects.contains(where: { $0.id == projectId }) {
            record.projectId = nil
        }
        let validCollections = Set(index.projects.map(\.id))
        record.additionalProjectIds = Array(Set(record.additionalProjectIds)
            .intersection(validCollections).subtracting(record.projectId.map { [$0] } ?? [])).sorted()
        if record.statusEnum.isActive {
            record.status = "error"
            record.errorMessage = "处理已停止，可重新解析或重新翻译。"
            record.errorCode = ErrorCode.cancelled.rawValue
        }
        index.papers.insert(record, at: 0)
        index.trash.removeAll { $0.id == id }
        invalidateMethodIndexCache()
        invalidateReadingIndexCache(paperId: id)
        try persistIndex()
    }

    func updatePaper(_ mutate: (inout PaperListItem) -> Void) throws {
        var changed = false
        for i in index.papers.indices {
            var record = index.papers[i]
            mutate(&record)
            if record != index.papers[i] {
                index.papers[i] = record
                changed = true
            }
        }
        if changed { try persistIndex() }
    }

    // MARK: - 跨论文方法索引(对齐 library_api)

    func methodIndex(projectId: String? = nil, category: String? = nil, q: String? = nil) throws -> [MethodIndexItem] {
        // User index edits remain separate from the paper's extracted evidence.
        // Aliases combine sources before applying category/search filters.
        let grouped: [String: [(entity: MethodEntity, paperId: String)]]
        if let cached = cachedMethodGrouped {
            grouped = cached
        } else {
            var built: [String: [(entity: MethodEntity, paperId: String)]] = [:]
            for record in index.papers {
                let paperEntities = try readEntities(paperId: record.id)
                for entity in paperEntities {
                    let key = methodKey(entity.canonicalKey)
                    if index.hiddenMethods.contains(key) { continue }
                    built[key, default: []].append((entity, record.id))
                }
            }
            cachedMethodGrouped = built
            grouped = built
        }

        var items: [MethodIndexItem] = []
        for (key, entries) in grouped {
            var paperIds = Array(Set(entries.map(\.paperId))).sorted()
            if let projectId, !projectId.isEmpty {
                let visibleIds = Set(listPapers(projectId: projectId).map(\.id))
                paperIds = paperIds.filter { visibleIds.contains($0) }
                if paperIds.isEmpty { continue }
            }
            var papers: [MethodIndexPaper] = []
            for pid in paperIds {
                guard let record = paper(id: pid) else { continue }
                let blockIds = Set(entries.filter { $0.paperId == pid }.flatMap { $0.entity.blockRefs })
                papers.append(MethodIndexPaper(paperId: pid, title: record.displayTitle, blockIds: Array(blockIds).sorted()))
            }
            if papers.isEmpty { continue }
            let first = entries.first { $0.entity.canonicalKey == key }?.entity ?? entries[0].entity
            let content = index.methodContent[key] ?? MethodIndexContent(name: first.name, category: first.category, definitionZh: first.definitionZh)
            if let category, !category.isEmpty, content.category != category { continue }
            if let q, !q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !content.name.localizedCaseInsensitiveContains(q.trimmingCharacters(in: .whitespacesAndNewlines)) { continue }
            let addedAt = entries.compactMap { index.methodAddedAt[$0.entity.canonicalKey] ?? paper(id: $0.paperId)?.createdAt }.min()
            items.append(MethodIndexItem(
                canonicalKey: key, name: content.name, category: content.category,
                definitionZh: content.definitionZh, papers: papers, addedAt: addedAt
            ))
        }
        return items
    }

    private func methodKey(_ original: String) -> String {
        var key = original, visited: Set<String> = []
        while let next = index.methodAliases[key], visited.insert(key).inserted { key = next }
        return key
    }

    func listMethodGroups() -> [MethodGroup] { index.methodGroups }

    func createMethodGroup(name: String) throws -> MethodGroup {
        let name = try GroupName.validate(name, existing: index.methodGroups.map(\.name))
        let group = MethodGroup(id: "custom_\(Self.newId())", name: name)
        index.methodGroups.append(group)
        try persistIndex()
        return group
    }

    func renameMethodGroup(id: String, name: String) throws {
        guard let i = index.methodGroups.firstIndex(where: { $0.id == id }) else {
            throw PipelineError("方法分组已不存在。", .internalError)
        }
        index.methodGroups[i].name = try GroupName.validate(name, existing: index.methodGroups.filter { $0.id != id }.map(\.name))
        try persistIndex()
    }

    func deleteMethodGroup(id: String) throws {
        guard index.methodGroups.contains(where: { $0.id == id }) else {
            throw PipelineError("方法分组已不存在。", .internalError)
        }
        let keys = try methodIndex(category: id).map(\.id)
        index.hiddenMethods = Array(Set(index.hiddenMethods).union(keys)).sorted()
        index.methodGroups.removeAll { $0.id == id }
        invalidateMethodIndexCache()
        try persistIndex()
    }

    func moveMethods(keys: [String], groupId: String) throws {
        guard index.methodGroups.contains(where: { $0.id == groupId }) else {
            throw PipelineError("目标方法分组已不存在。", .internalError)
        }
        let items = try methodIndex()
        guard !keys.isEmpty, Set(keys).isSubset(of: Set(items.map(\.id))) else {
            throw PipelineError("方法条目已不存在，请刷新后重试。", .internalError)
        }
        for item in items where keys.contains(item.id) {
            index.methodContent[item.id] = MethodIndexContent(name: item.name, category: groupId, definitionZh: item.definitionZh)
        }
        try persistIndex()
    }

    func editMethod(key: String, name: String, definitionZh: String) throws {
        try Task.checkCancellation()
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let item = try methodIndex().first(where: { $0.id == key }) else {
            throw PipelineError("方法名称不能为空，且条目必须仍在索引中。", .internalError)
        }
        index.methodContent[key] = MethodIndexContent(name: title, category: item.category,
            definitionZh: definitionZh.trimmingCharacters(in: .whitespacesAndNewlines))
        try persistIndex()
    }

    func deleteMethod(key: String) throws {
        try Task.checkCancellation()
        guard try methodIndex().contains(where: { $0.id == key }) else {
            throw PipelineError("方法条目已不存在。", .internalError)
        }
        index.hiddenMethods.append(key)
        invalidateMethodIndexCache()
        try persistIndex()
    }

    func mergeMethods(keys: [String], keeping target: String, name: String, definitionZh: String) throws {
        try Task.checkCancellation()
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let unique = Set(keys)
        let items = try methodIndex()
        guard unique.count == 2, unique.contains(target), !title.isEmpty,
              unique.isSubset(of: Set(items.map(\.id))), let kept = items.first(where: { $0.id == target }) else {
            throw PipelineError("请选择两个仍在索引中的方法，并填写合并后的名称。", .internalError)
        }
        for key in unique where key != target { index.methodAliases[key] = target }
        index.methodContent[target] = MethodIndexContent(name: title, category: kept.category,
            definitionZh: definitionZh.trimmingCharacters(in: .whitespacesAndNewlines))
        invalidateMethodIndexCache()
        try persistIndex()
    }

    // MARK: - 对话持久化

    func chatSessions(paperId: String) throws -> [ChatSession] {
        try LibraryFiles.readJSON(chatFile(paperId), decoder: decoder) ?? []
    }

    func chatSession(paperId: String, sessionId: String) throws -> ChatSession? {
        try chatSessions(paperId: paperId).first { $0.id == sessionId }
    }

    func saveChatSession(paperId: String, session: ChatSession) throws {
        try requirePaper(paperId)
        var sessions = try chatSessions(paperId: paperId)
        if let i = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[i] = session
        } else {
            sessions.insert(session, at: 0)
        }
        try LibraryFiles.writeJSON(sessions, to: chatFile(paperId), encoder: encoder)
    }

    func renameChatSession(paperId: String, sessionId: String, title: String) throws {
        try requirePaper(paperId)
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw PipelineError("请填写对话名称。", .internalError) }
        var sessions = try chatSessions(paperId: paperId)
        guard let index = sessions.firstIndex(where: { $0.id == sessionId }) else {
            throw PipelineError("这段对话已不存在。", .internalError)
        }
        sessions[index].title = title
        try LibraryFiles.writeJSON(sessions, to: chatFile(paperId), encoder: encoder)
    }

    func deleteChatSession(paperId: String, sessionId: String) throws {
        try requirePaper(paperId)
        var sessions = try chatSessions(paperId: paperId)
        sessions.removeAll { $0.id == sessionId }
        try LibraryFiles.writeJSON(sessions, to: chatFile(paperId), encoder: encoder)
    }

    // MARK: - 笔记持久化

    func notes(paperId: String) throws -> [Note] {
        try LibraryFiles.readJSON(notesFile(paperId), decoder: decoder) ?? []
    }

    func addNote(paperId: String, note: Note) throws {
        try requirePaper(paperId)
        var notes = try notes(paperId: paperId)
        notes.insert(note, at: 0)
        try LibraryFiles.writeJSON(notes, to: notesFile(paperId), encoder: encoder)
    }

    func updateNote(paperId: String, note: Note) throws {
        try requirePaper(paperId)
        var existing = try notes(paperId: paperId)
        if let index = existing.firstIndex(where: { $0.id == note.id }) {
            existing[index] = note
        } else {
            existing.insert(note, at: 0)
        }
        try LibraryFiles.writeJSON(existing, to: notesFile(paperId), encoder: encoder)
    }

    // MARK: - Reader annotation sidecar

    func readerAnnotations(paperId: String) throws -> [String: ReaderNodeAnnotation] {
        try requirePaper(paperId)
        return try LibraryFiles.readJSON(paperDir(paperId).appendingPathComponent("reader-annotations.json"), decoder: decoder) ?? [:]
    }

    func saveReaderAnnotations(paperId: String, annotations: [String: ReaderNodeAnnotation]) throws {
        try requirePaper(paperId)
        let validIds = Set(try readBlocks(paperId: paperId).map(\.id))
        let valid = annotations.filter { validIds.contains($0.key) && !$0.value.isEmpty }
        try LibraryFiles.writeJSON(valid, to: paperDir(paperId).appendingPathComponent("reader-annotations.json"), encoder: encoder)
    }

    // MARK: - 分析 sidecar

    func writeAnalysisRaw(paperId: String, name: String, data: [String: Any]) throws {
        try requirePaper(paperId)
        let url = analysesDir(paperId).appendingPathComponent(name)
        let jsonObject = data
        try LibraryFiles.writeJSONAny(jsonObject, to: url)
    }

    // MARK: - 工具

    static func newId() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
    }

    private static let nowFormatterLock = OSAllocatedUnfairLock<DateFormatter>(initialState: {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter
    }())

    /// RFC3339 UTC(毫秒 + Z),与后端时间戳列同宽,保证字符串排序稳定。
    static func now() -> String {
        nowFormatterLock.withLock { $0.string(from: Date()) }
    }

    /// 论文块 ID:`b<论文ID前6位>-<四位序号>`,对话引用 [b00xx] 的取值来源。
    static func blockId(paperId: String, order: Int) -> String {
        let prefix = String(paperId.prefix(6))
        return "b\(prefix)-\(String(format: "%04d", order + 1))"
    }

    /// 实体名规范化(对齐 _canonical_key)。
    static func canonicalKey(_ name: String) -> String {
        let lowered = name.lowercased().trimmingCharacters(in: .whitespaces)
        var output = ""
        for scalar in lowered.unicodeScalars {
            let isAlnum = (scalar.value >= 97 && scalar.value <= 122)
                || (scalar.value >= 48 && scalar.value <= 57)
                || (scalar.value >= 0x4E00 && scalar.value <= 0x9FFF)
            output.unicodeScalars.append(isAlnum ? scalar : "_")
        }
        return output.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
    }

    /// 跨论文方法/工具链/基准别名规范化（`AnalysisEngine` 与 `LiteratureRelations` 共用唯一规则）。
    nonisolated static func canonicalMethodKey(_ raw: String) -> String {
        let collapsed = canonicalKey(raw)
            .split(separator: "_")
            .filter { !$0.isEmpty }
            .joined(separator: "_")
        if let mapped = methodAliasMap[collapsed] {
            return mapped
        }
        if collapsed.hasPrefix("ecfp"), collapsed.dropFirst(4).allSatisfy({ $0.isNumber || $0 == "_" }) {
            return "ecfp"
        }
        return collapsed
    }

    private static let methodAliasMap: [String: String] = [
        "ecfp": "ecfp",
        "ecfp2": "ecfp",
        "ecfp4": "ecfp",
        "ecfp6": "ecfp",
        "ecfp_2": "ecfp",
        "ecfp_4": "ecfp",
        "ecfp_6": "ecfp",
        "morgan": "ecfp",
        "morgan_fp": "ecfp",
        "morgan_fingerprint": "ecfp",
        "morgan_fingerprints": "ecfp",
        "morgan_ecfp": "ecfp",
        "morgan_ecfp4": "ecfp",
        "morgan_fingerprint_ecfp4": "ecfp",
        "ecfp4_morgan": "ecfp",
        "extended_connectivity_fingerprint": "ecfp",
        "extended_connectivity_fingerprints": "ecfp",
        "circular_fingerprint": "ecfp",
        "maccs": "maccs",
        "maccs_keys": "maccs",
        "maccs_fingerprint": "maccs",
        "rdkit": "rdkit",
        "rdkit_descriptors": "rdkit",
        "rdkit_descriptor": "rdkit",
        "rdkit_2d": "rdkit",
        "rdkit_2d_descriptors": "rdkit",
        "rdkit_fp": "rdkit",
        "rdkit_fingerprint": "rdkit",
        "tdc": "tdc",
        "therapeutics_data_commons": "tdc",
        "therapeutics_data_commons_tdc": "tdc",
        "moleculeace": "moleculeace",
        "molecule_ace": "moleculeace",
        "mordred": "mordred",
        "mordred_descriptors": "mordred",
        "mordred_descriptor": "mordred",
        "subgraphx": "subgraphx",
        "subgraph_x": "subgraphx",
        "plip": "plip",
        "protein_ligand_interaction_profiler": "plip",
        "moleculenet": "moleculenet",
        "molecule_net": "moleculenet",
        "chembl": "chembl",
        "chembl_database": "chembl",
        "pubchem": "pubchem",
        "pubchem_database": "pubchem",
        "zinc": "zinc",
        "zinc15": "zinc",
        "zinc20": "zinc",
        "zinc_15": "zinc",
        "zinc_20": "zinc",
        "zinc250k": "zinc",
        "zinc_250k": "zinc",
        "qm9": "qm9",
        "qm_9": "qm9",
    ]
}

/// 目录里存在、索引（含回收站）中却没有对应记录的文件。
///
/// 常见来源：永久删除中途失败或崩溃、1.0.x 之前的残留、用户手工拷入。
/// **默认只报告不动手** —— 误删不可逆。
struct OrphanEntry: Identifiable, Sendable, Equatable {
    enum Kind: String, Sendable { case paperDirectory, mineruOutput, analyses, pdf }
    let path: String
    let kind: Kind
    /// 目录属性的粗略体积（不递归统计），仅供用户判断值不值得清理。
    let sizeBytes: Int64
    var id: String { path }
}

// MARK: - DTO 辅助

extension PaperListItem {
    /// 库内新建论文的默认记录;非空字段全部给后端语义一致的空值。
    static func empty(id: String) -> PaperListItem {
        PaperListItem(
            id: id, title: "", titleZh: "", authors: [], year: nil,
            domainTags: [], status: "uploaded", projectId: nil,
            sourceType: "pdf_upload", originalFileName: "", createdAt: PaperLibrary.now(),
            lastOpenedAt: nil, tldr: "", narrativeSummary: "", contributions: [],
            difficultyEstimate: "", venue: "", errorMessage: "", errorCode: nil,
            doi: nil, arxivId: nil, metaSource: MetaSource.local
        )
    }
}
