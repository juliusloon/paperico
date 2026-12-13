import Foundation
import Observation

// MARK: - ReaderStore (mirrors useReaderStore)

enum BilingualMode: String, Hashable, CaseIterable {
    case original, translation, bilingual
}

/// T2.3: a pending "locate this block on the PDF canvas" request; the token
/// increments so re-clicking the same block re-triggers the jump.
struct PendingPdfFocus: Equatable {
    var blockId: String
    var token: Int
}

@MainActor
@Observable
final class ReaderStore {
    private let library: PaperLibrary

    var paper: PaperDetail?
    var error = ""
    var loading = false

    // UI state (mirrors the store fields)
    var bilingualMode: BilingualMode = .bilingual
    var fontSize: CGFloat = 18
    var leftPanelCollapsed = false
    var activeBlockId: String?
    var highlightedEntities: [String] = []
    var attachedContext: [AttachedContext] = []

    // Native scroll coordination
    var pendingScrollTarget: String?
    var pendingScrollAnchorCentered = false
    // Mirrored from ReadingArea so chat chips / MetaCard / outline jumps know
    // whether the PDF canvas is the active surface.
    var viewMode: ReaderViewMode = .text
    var pendingPdfFocus: PendingPdfFocus?

    var annotationDraft = ReaderAnnotationDraft()
    var savingAnnotations = false
    var annotationsError = ""
    var editingAnnotation = false
    var nodeAnnotations: [String: ReaderNodeAnnotation] { annotationDraft.values }
    private struct PendingAnnotation {
        var blockId: String
        var field: String
        var text: String
    }
    private var pendingAnnotation: PendingAnnotation?
    var hasUnsavedAnnotations: Bool {
        if annotationDraft.isDirty { return true }
        guard let pendingAnnotation else { return false }
        let text = pendingAnnotation.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if pendingAnnotation.field == "note" { return text != (nodeAnnotations[pendingAnnotation.blockId]?.note ?? "") }
        return !text.isEmpty && text != outlineEntries.first(where: { $0.blockId == pendingAnnotation.blockId })?.title
    }
    func stageAnnotation(blockId: String, field: String, text: String) {
        guard outlineEntries.contains(where: { $0.blockId == blockId }), ["note", "title"].contains(field) else { return }
        pendingAnnotation = PendingAnnotation(blockId: blockId, field: field, text: text)
    }
    func cancelPendingAnnotation() { pendingAnnotation = nil }
    func commitPendingAnnotation() {
        guard let pendingAnnotation else { return }
        self.pendingAnnotation = nil
        if pendingAnnotation.field == "note" { editNodeNote(blockId: pendingAnnotation.blockId, note: pendingAnnotation.text) }
        else { editOutline(blockId: pendingAnnotation.blockId, title: pendingAnnotation.text) }
    }
    func discardAnnotations() { pendingAnnotation = nil; editingAnnotation = false; annotationDraft.discard() }

    // MARK: - 正文编辑草稿

    struct FocusedEditField: Equatable, Sendable {
        var blockId: String
        var field: EditableBlockField
    }

    struct PendingBodyFieldEdit: Equatable, Sendable {
        var blockId: String
        var field: EditableBlockField
        var value: String
    }

    var bodyEditMode = false
    var bodyEditDraft = BodyEditDraft()
    var selectedEditBlockIds: [String] = []
    var focusedEditField: FocusedEditField?
    var editingBodyField = false
    var pendingBodyFieldEdit: PendingBodyFieldEdit?
    var bodyEditRevision = 0
    var savingBodyEdits = false
    var bodyEditError = ""

    var activeBlocks: [Block] {
        bodyEditMode ? bodyEditDraft.blocks : (paper?.blocks ?? [])
    }

    var hasUnsavedBodyEdits: Bool {
        if bodyEditDraft.isDirty { return true }
        guard let pending = pendingBodyFieldEdit,
              let current = activeBlocks.first(where: { $0.id == pending.blockId })?.editableValue(for: pending.field) else {
            return false
        }
        return pending.value != current
    }

    var selectedEditBlocks: [Block] {
        let idSet = Set(selectedEditBlockIds)
        return activeBlocks.filter { idSet.contains($0.id) }
    }

    var canMergeSelectedBlocks: Bool {
        let chosen = selectedEditBlocks
        return chosen.count == 2 && BodyEditDraft.canMerge(chosen[0], chosen[1])
    }

    var canSplitSelectedBlock: Bool {
        let chosen = selectedEditBlocks
        guard chosen.count == 1 else { return false }
        let block = chosen[0]
        guard block.kind == "paragraph" || block.kind == "section_heading" else { return false }
        return block.textOriginal.trimmingCharacters(in: .whitespacesAndNewlines).count >= 4
    }

    var canToggleSelectedHeading: Bool {
        let chosen = selectedEditBlocks
        guard chosen.count == 1 else { return false }
        return chosen[0].kind == "paragraph" || chosen[0].kind == "section_heading"
    }

    var canDeleteSelectedBlocks: Bool {
        !selectedEditBlockIds.isEmpty && activeBlocks.count > selectedEditBlockIds.count
    }

    func enterBodyEditMode() {
        guard let blocks = paper?.blocks, !blocks.isEmpty else { return }
        commitPendingAnnotation()
        bodyEditDraft.load(blocks)
        selectedEditBlockIds = []
        focusedEditField = nil
        editingBodyField = false
        pendingBodyFieldEdit = nil
        bodyEditError = ""
        bodyEditMode = true
    }

    func setBodyEditSelection(_ ids: [String], focusedField: FocusedEditField?) {
        let valid = Set(activeBlocks.map(\.id))
        selectedEditBlockIds = ids.filter { valid.contains($0) }
        if let focusedField, valid.contains(focusedField.blockId) {
            focusedEditField = focusedField
        } else {
            focusedEditField = nil
        }
    }

    func stageBodyFieldEdit(blockId: String, field: EditableBlockField, value: String) {
        pendingBodyFieldEdit = PendingBodyFieldEdit(blockId: blockId, field: field, value: value)
    }

    func commitPendingBodyFieldEdit() {
        guard let pending = pendingBodyFieldEdit else { return }
        pendingBodyFieldEdit = nil
        bodyEditDraft.updateField(blockId: pending.blockId, field: pending.field, value: pending.value)
    }

    func commitBodyFieldEdit(blockId: String, field: EditableBlockField, value: String) {
        pendingBodyFieldEdit = nil
        editingBodyField = false
        bodyEditDraft.updateField(blockId: blockId, field: field, value: value)
    }

    @discardableResult
    func mergeSelectedBlocks() -> Bool {
        commitPendingBodyFieldEdit()
        guard let id = paper?.paper.id else { return false }
        let chosen = selectedEditBlocks
        guard chosen.count == 2 else { return false }
        guard let mergedId = bodyEditDraft.mergeBlocks(paperId: id, firstId: chosen[0].id, secondId: chosen[1].id) else {
            return false
        }
        selectedEditBlockIds = [mergedId]
        focusedEditField = nil
        editingBodyField = false
        bodyEditRevision += 1
        return true
    }

    @discardableResult
    func splitSelectedBlock(offset: Int? = nil) -> Bool {
        commitPendingBodyFieldEdit()
        guard let id = paper?.paper.id else { return false }
        let chosen = selectedEditBlocks
        guard chosen.count == 1 else { return false }
        guard let (firstId, _) = bodyEditDraft.splitBlock(paperId: id, blockId: chosen[0].id, originalOffset: offset) else {
            return false
        }
        selectedEditBlockIds = [firstId]
        focusedEditField = nil
        editingBodyField = false
        bodyEditRevision += 1
        return true
    }

    @discardableResult
    func toggleSelectedBlockHeading() -> Bool {
        commitPendingBodyFieldEdit()
        let chosen = selectedEditBlocks
        guard chosen.count == 1, bodyEditDraft.toggleHeading(blockId: chosen[0].id) else { return false }
        editingBodyField = false
        bodyEditRevision += 1
        return true
    }

    @discardableResult
    func deleteSelectedBlocks() -> Bool {
        commitPendingBodyFieldEdit()
        let ids = Set(selectedEditBlockIds)
        guard bodyEditDraft.deleteBlocks(ids: ids) else { return false }
        selectedEditBlockIds = []
        focusedEditField = nil
        editingBodyField = false
        bodyEditRevision += 1
        return true
    }

    func undoBodyEdit() {
        pendingBodyFieldEdit = nil
        editingBodyField = false
        guard bodyEditDraft.undo() else { return }
        let valid = Set(bodyEditDraft.blocks.map(\.id))
        selectedEditBlockIds.removeAll { !valid.contains($0) }
        focusedEditField = nil
        bodyEditRevision += 1
    }

    func applyBlockTranslations(_ updates: [String: AnalysisEngine.BlockTranslationUpdate]) {
        commitPendingBodyFieldEdit()
        var changed = false
        for (blockId, update) in updates {
            if bodyEditDraft.applyTranslation(blockId: blockId, zh: update.zh, note: update.note, role: update.role) {
                changed = true
            }
        }
        if changed {
            editingBodyField = false
            bodyEditRevision += 1
        }
    }

    func saveBodyEdits() async -> Bool {
        guard let id = paper?.paper.id, !savingBodyEdits else { return false }
        commitPendingBodyFieldEdit()
        guard bodyEditDraft.isDirty else {
            bodyEditMode = false
            selectedEditBlockIds = []
            focusedEditField = nil
            editingBodyField = false
            bodyEditError = ""
            return true
        }
        let blocks = bodyEditDraft.blocks
        let remapped = bodyEditDraft.remappedBlockIds
        savingBodyEdits = true
        bodyEditError = ""
        defer { savingBodyEdits = false }
        do {
            try await library.saveEditedBlocks(paperId: id, blocks: blocks, remappedBlockIds: remapped)
            let detail = try await library.paperDetail(id: id, markOpened: false)
            let annotations = try await library.readerAnnotations(paperId: id)
            if paper?.paper.id == id {
                paper = detail
                if !annotationDraft.isDirty {
                    annotationDraft.load(annotations)
                }
                bodyEditDraft.didSave(detail.blocks)
                bodyEditMode = false
                selectedEditBlockIds = []
                focusedEditField = nil
                editingBodyField = false
                bodyEditRevision += 1
            }
            return true
        } catch {
            bodyEditError = ApiFailure.wrap(error).localizedDescription
            return false
        }
    }

    func discardBodyEdits() {
        let wasActiveOrDirty = bodyEditMode || bodyEditDraft.isDirty
        pendingBodyFieldEdit = nil
        editingBodyField = false
        selectedEditBlockIds = []
        focusedEditField = nil
        bodyEditError = ""
        bodyEditDraft.discard()
        bodyEditMode = false
        if wasActiveOrDirty { bodyEditRevision += 1 }
    }

    var outlineEntries: [PaperOutlineEntry] {
        PaperOutline.entries(activeBlocks).map { entry in
            PaperOutlineEntry(blockId: entry.blockId, level: entry.level, heading: entry.heading,
                              title: nodeAnnotations[entry.blockId]?.title ?? entry.title, parentBlockId: entry.parentBlockId)
        }
    }

    func editOutline(blockId: String, title: String) {
        guard let entry = PaperOutline.entries(activeBlocks).first(where: { $0.blockId == blockId }) else { return }
        var value = nodeAnnotations[blockId] ?? ReaderNodeAnnotation()
        let trimmed = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2000))
        guard !trimmed.isEmpty else { return }
        value.title = trimmed == entry.title ? nil : trimmed
        annotationDraft.set(value, for: blockId)
    }

    func editNodeNote(blockId: String, note: String) {
        guard outlineEntries.contains(where: { $0.blockId == blockId }) else { return }
        var value = nodeAnnotations[blockId] ?? ReaderNodeAnnotation()
        value.note = String(note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(20000))
        annotationDraft.set(value, for: blockId)
    }

    func saveAnnotations() async -> Bool {
        guard let id = paper?.paper.id, !savingAnnotations else { return false }
        commitPendingAnnotation()
        let snapshot = nodeAnnotations
        savingAnnotations = true; annotationsError = ""
        defer { savingAnnotations = false }
        do {
            try await library.saveReaderAnnotations(paperId: id, annotations: snapshot)
            if paper?.paper.id == id { annotationDraft.didSave(snapshot) }
            return true
        } catch {
            annotationsError = ApiFailure.wrap(error).localizedDescription
            return false
        }
    }

    private var readerRequestVersion = 0

    init(library: PaperLibrary) {
        self.library = library
    }

    func fetchPaper(id: String) async {
        readerRequestVersion += 1
        let version = readerRequestVersion
        let startedAt = ReaderPerf.start("reader.fetchPaper")
        loading = true
        paper = nil
        error = ""
        attachedContext = []
        activeBlockId = nil
        pendingPdfFocus = nil
        pendingAnnotation = nil
        annotationDraft.load([:])
        annotationsError = ""
        discardBodyEdits()
        bodyEditDraft.load([])
        // 切换论文时释放上一篇正文产生的解析缓存(受 countLimit 兜底,这里是主动回收)。
        PaperMarkdown.clearCache()
        do {
            let detail = try await library.paperDetail(id: id)
            let annotations = try await library.readerAnnotations(paperId: id)
            if version == readerRequestVersion {
                paper = detail
                annotationDraft.load(annotations)
                loading = false
            }
            ReaderPerf.end("reader.fetchPaper", startedAt: startedAt)
        } catch {
            if version == readerRequestVersion {
                loading = false
                self.error = ApiFailure.wrap(error).errorDescription ?? "论文加载失败，请重试。"
            }
            ReaderPerf.end("reader.fetchPaper", startedAt: startedAt)
        }
    }

    func refreshPaper(id: String) async {
        let version = readerRequestVersion
        let startedAt = ReaderPerf.start("reader.refreshPaper")
        guard let detail = try? await library.paperDetail(id: id, markOpened: false) else { return }
        if version == readerRequestVersion, paper?.paper.id == id {
            paper = detail
        }
        ReaderPerf.end("reader.refreshPaper", startedAt: startedAt)
    }

    /// 只更新 status / 错误信息,不整篇重载。
    /// 处理阶段的轮询用它刷新阶段文案,避免周期性把整篇 180+ 个 block 作废重建。
    func applyStatus(_ status: PaperStatusOut) {
        guard var detail = paper, detail.paper.id == status.id else { return }
        guard detail.paper.status != status.status
                || detail.paper.errorMessage != status.errorMessage
                || detail.paper.errorCode != status.errorCode else { return }
        detail.paper.status = status.status
        detail.paper.errorMessage = status.errorMessage
        detail.paper.errorCode = status.errorCode
        paper = detail
    }

    func setBilingualMode(_ mode: BilingualMode) {
        bilingualMode = mode
    }

    func setFontSize(_ size: CGFloat) {
        fontSize = min(23, max(13, size))
    }

    func toggleLeftPanel() {
        leftPanelCollapsed.toggle()
    }

    func setActiveBlock(_ id: String?) {
        activeBlockId = id
    }

    func highlightEntities(_ ids: [String]) {
        highlightedEntities = ids
    }

    func addAttachedContext(_ ctx: AttachedContext) {
        let duplicate = attachedContext.contains { item in
            item.type == ctx.type
                && item.refEntityId == ctx.refEntityId
                && item.refBlockId == ctx.refBlockId
                && item.snippet == ctx.snippet
        }
        if !duplicate {
            attachedContext.append(ctx)
        }
    }

    func removeAttachedContext(at index: Int) {
        guard attachedContext.indices.contains(index) else { return }
        attachedContext.remove(at: index)
    }

    func clearAttachedContext() {
        attachedContext = []
    }

    // MARK: scroll coordination

    /// Scrolls the reading area to a block.
    /// In PDF mode the jump is redirected to the PDF canvas (T2.3).
    func scrollToBlock(_ blockId: String, centered: Bool = false) {
        activeBlockId = blockId
        if viewMode == .pdf {
            requestPdfFocus(blockId)
            return
        }
        pendingScrollTarget = blockId
        pendingScrollAnchorCentered = centered
    }

    func setViewMode(_ mode: ReaderViewMode) {
        viewMode = mode
    }

    func requestPdfFocus(_ blockId: String) {
        pendingPdfFocus = PendingPdfFocus(blockId: blockId, token: (pendingPdfFocus?.token ?? 0) + 1)
    }

    func consumeScrollTarget() {
        pendingScrollTarget = nil
    }
}
