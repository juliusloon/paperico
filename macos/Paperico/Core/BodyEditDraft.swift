import Foundation

/// Editable text/source fields exposed by inline body editing.
enum EditableBlockField: String, Codable, Hashable, Sendable {
    case textOriginal = "text_original"
    case textZh = "text_zh"
    case captionOriginal = "caption_original"
    case captionZh = "caption_zh"
    case latex
    case plainExplanation = "plain_explanation"
}

extension Block {
    func editableValue(for field: EditableBlockField) -> String {
        switch field {
        case .textOriginal: return textOriginal
        case .textZh: return textZh
        case .captionOriginal: return captionOriginal
        case .captionZh: return captionZh
        case .latex: return latex
        case .plainExplanation: return plainExplanation
        }
    }

    mutating func setEditableValue(_ value: String, for field: EditableBlockField) {
        switch field {
        case .textOriginal: textOriginal = value
        case .textZh: textZh = value
        case .captionOriginal: captionOriginal = value
        case .captionZh: captionZh = value
        case .latex: latex = value
        case .plainExplanation: plainExplanation = value
        }
    }
}

/// Manages undoable local edits, merges, splits, heading toggles, deletions,
/// and remapped block IDs before committing edited blocks to storage.
struct BodyEditDraft: Equatable, Sendable {
    private struct Snapshot: Equatable, Sendable {
        var blocks: [Block]
        var remappedBlockIds: [String: String]
    }

    private(set) var original: [Block] = []
    private(set) var blocks: [Block] = []
    private(set) var remappedBlockIds: [String: String] = [:]
    private var undoStack: [Snapshot] = []

    var isDirty: Bool { blocks != original }
    var canUndo: Bool { !undoStack.isEmpty }

    mutating func load(_ source: [Block]) {
        original = source
        blocks = source
        remappedBlockIds = [:]
        undoStack = []
    }

    mutating func didSave(_ saved: [Block]) {
        original = saved
        blocks = saved
        remappedBlockIds = [:]
        undoStack = []
    }

    mutating func discard() {
        blocks = original
        remappedBlockIds = [:]
        undoStack = []
    }

    private mutating func pushUndo() {
        undoStack.append(Snapshot(blocks: blocks, remappedBlockIds: remappedBlockIds))
        if undoStack.count > 50 { undoStack.removeFirst() }
    }

    @discardableResult
    mutating func undo() -> Bool {
        guard let snapshot = undoStack.popLast() else { return false }
        blocks = snapshot.blocks
        remappedBlockIds = snapshot.remappedBlockIds
        return true
    }

    @discardableResult
    mutating func updateField(blockId: String, field: EditableBlockField, value: String) -> Bool {
        guard let index = blocks.firstIndex(where: { $0.id == blockId }) else { return false }
        guard blocks[index].editableValue(for: field) != value else { return false }
        pushUndo()
        blocks[index].setEditableValue(value, for: field)
        if field == .captionZh {
            if !value.isEmpty && blocks[index].coreTakeaways.isEmpty && !blocks[index].oneLiner.isEmpty {
                blocks[index].coreTakeaways = [blocks[index].oneLiner]
            }
        }
        return true
    }

    @discardableResult
    mutating func applyTranslation(blockId: String, zh: String, note: String?, role: String?) -> Bool {
        guard let index = blocks.firstIndex(where: { $0.id == blockId }) else { return false }
        var updated = blocks[index]
        switch updated.kind {
        case "figure", "table":
            updated.captionZh = zh
            if let note, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                updated.coreTakeaways = [note]
            }
        case "equation":
            updated.plainExplanation = zh
        default:
            updated.textZh = zh
        }
        if let note, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            updated.oneLiner = note
        }
        if let role, !role.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            updated.roleInNarrative = role
        }
        guard updated != blocks[index] else { return false }
        pushUndo()
        blocks[index] = updated
        return true
    }

    static func canMerge(_ first: Block, _ second: Block) -> Bool {
        let firstHasImage = !first.imagePath.isEmpty
        let secondHasImage = !second.imagePath.isEmpty
        if firstHasImage && secondHasImage { return false }
        let firstHasTable = !first.tableHtml.isEmpty
        let secondHasTable = !second.tableHtml.isEmpty
        if firstHasTable && secondHasTable { return false }
        let mediaKinds: Set<String> = ["figure", "table"]
        if (first.kind == "equation" && mediaKinds.contains(second.kind))
            || (second.kind == "equation" && mediaKinds.contains(first.kind)) {
            return false
        }
        return true
    }

    @discardableResult
    mutating func mergeBlocks(paperId: String, firstId: String, secondId: String) -> String? {
        guard firstId != secondId,
              let firstIndex = blocks.firstIndex(where: { $0.id == firstId }),
              let secondIndex = blocks.firstIndex(where: { $0.id == secondId }) else { return nil }
        let earlyIndex = min(firstIndex, secondIndex)
        let lateIndex = max(firstIndex, secondIndex)
        let early = blocks[earlyIndex]
        let late = blocks[lateIndex]
        guard Self.canMerge(early, late) else { return nil }

        pushUndo()
        var merged = early
        merged.textOriginal = Self.smartJoinOriginal(early.textOriginal, late.textOriginal)
        merged.textZh = Self.smartJoinTranslation(early.textZh, late.textZh)
        merged.captionOriginal = Self.smartJoinOriginal(early.captionOriginal, late.captionOriginal)
        merged.captionZh = Self.smartJoinTranslation(early.captionZh, late.captionZh)
        if !late.latex.isEmpty {
            merged.latex = merged.latex.isEmpty ? late.latex : "\(merged.latex)\n\(late.latex)"
        }
        merged.plainExplanation = Self.smartJoinTranslation(early.plainExplanation, late.plainExplanation)
        merged.keywords = Self.mergeUnique(early.keywords, late.keywords)
        merged.entityRefs = Self.mergeUnique(early.entityRefs, late.entityRefs)
        merged.coreTakeaways = Self.mergeUnique(early.coreTakeaways, late.coreTakeaways)
        if merged.oneLiner.isEmpty { merged.oneLiner = late.oneLiner }
        if merged.roleInNarrative.isEmpty { merged.roleInNarrative = late.roleInNarrative }
        if merged.imagePath.isEmpty && !late.imagePath.isEmpty { merged.imagePath = late.imagePath }
        if merged.tableHtml.isEmpty && !late.tableHtml.isEmpty { merged.tableHtml = late.tableHtml }
        if merged.pageIdx == nil { merged.pageIdx = late.pageIdx }

        blocks[earlyIndex] = merged
        blocks.remove(at: lateIndex)
        renumberOrders()

        remappedBlockIds[late.id] = merged.id
        for (source, target) in remappedBlockIds where target == late.id {
            remappedBlockIds[source] = merged.id
        }
        return merged.id
    }

    @discardableResult
    mutating func splitBlock(paperId: String, blockId: String, originalOffset: Int? = nil) -> (String, String)? {
        guard let index = blocks.firstIndex(where: { $0.id == blockId }) else { return nil }
        let source = blocks[index]
        guard source.kind == "paragraph" || source.kind == "section_heading" else { return nil }

        let (origA, origB): (String, String)
        if let splitOrig = Self.splitOriginalText(source.textOriginal, preferredOffset: originalOffset) {
            (origA, origB) = splitOrig
        } else {
            return nil
        }

        let ratio = Double(origA.count) / Double(max(1, origA.count + origB.count))
        let (zhA, zhB) = Self.splitTranslationText(source.textZh, ratio: ratio)

        let newId = nextAvailableBlockId(paperId: paperId)
        pushUndo()

        var updatedFirst = source
        updatedFirst.textOriginal = origA
        updatedFirst.textZh = zhA

        var createdSecond = Block(
            id: newId,
            order: index + 1,
            kind: "paragraph",
            pageIdx: source.pageIdx,
            bbox: nil,
            sectionTitle: source.sectionTitle,
            textOriginal: origB,
            textZh: zhB,
            oneLiner: "",
            keywords: [],
            roleInNarrative: "",
            imagePath: "",
            captionOriginal: "",
            captionZh: "",
            figureType: "",
            coreTakeaways: [],
            dataReadingNotes: "",
            tableHtml: "",
            latex: "",
            plainExplanation: "",
            entityRefs: [],
            headingLevel: nil
        )

        blocks[index] = updatedFirst
        createdSecond.order = index + 1
        blocks.insert(createdSecond, at: index + 1)
        renumberOrders()
        return (updatedFirst.id, createdSecond.id)
    }

    @discardableResult
    mutating func toggleHeading(blockId: String) -> Bool {
        guard let index = blocks.firstIndex(where: { $0.id == blockId }) else { return false }
        let kind = blocks[index].kind
        guard kind == "paragraph" || kind == "section_heading" else { return false }
        pushUndo()
        if kind == "paragraph" {
            blocks[index].kind = "section_heading"
            if (blocks[index].headingLevel ?? 0) < 1 {
                blocks[index].headingLevel = 2
            }
        } else {
            blocks[index].kind = "paragraph"
            blocks[index].headingLevel = nil
        }
        return true
    }

    @discardableResult
    mutating func deleteBlocks(ids: Set<String>) -> Bool {
        guard !ids.isEmpty else { return false }
        let remaining = blocks.filter { !ids.contains($0.id) }
        guard !remaining.isEmpty, remaining.count < blocks.count else { return false }
        pushUndo()
        blocks = remaining
        renumberOrders()
        return true
    }

    private mutating func renumberOrders() {
        for i in blocks.indices { blocks[i].order = i }
    }

    private func nextAvailableBlockId(paperId: String) -> String {
        let prefix = String(paperId.prefix(6))
        let usedIds = Set(blocks.map(\.id)).union(original.map(\.id))
        var maxNumber = blocks.count
        for id in usedIds {
            if let dash = id.lastIndex(of: "-"), let parsed = Int(id[id.index(after: dash)...]) {
                maxNumber = max(maxNumber, parsed)
            }
        }
        var candidateNumber = maxNumber + 1
        var candidate = "b\(prefix)-\(String(format: "%04d", candidateNumber))"
        while usedIds.contains(candidate) {
            candidateNumber += 1
            candidate = "b\(prefix)-\(String(format: "%04d", candidateNumber))"
        }
        return candidate
    }

    // MARK: - Text Joining & Splitting Helpers

    static func smartJoinOriginal(_ first: String, _ second: String) -> String {
        let a = first.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = second.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        if a.hasSuffix("-"), !a.hasSuffix("--"), let firstScalar = b.unicodeScalars.first,
           firstScalar.value >= 97 && firstScalar.value <= 122 {
            return String(a.dropLast()) + b
        }
        if endsWithCJK(a) && startsWithCJKOrChinesePunct(b) {
            return a + b
        }
        return a + " " + b
    }

    static func smartJoinTranslation(_ first: String, _ second: String) -> String {
        let a = first.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = second.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        if let last = a.unicodeScalars.last, let first = b.unicodeScalars.first,
           isASCIIWordScalar(last) && isASCIIWordScalar(first) {
            return a + " " + b
        }
        return a + b
    }

    private static func splitOriginalText(_ text: String, preferredOffset: Int?) -> (String, String)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4 else { return nil }

        if let preferredOffset, preferredOffset > 0, preferredOffset < text.count {
            let idx = text.index(text.startIndex, offsetBy: preferredOffset)
            let left = String(text[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines)
            let right = String(text[idx...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !left.isEmpty, !right.isEmpty { return (left, right) }
        }

        for separator in ["\n\n", "\n"] {
            if let range = trimmed.range(of: separator) {
                let left = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !left.isEmpty, !right.isEmpty { return (left, right) }
            }
        }

        let midpoint = trimmed.count / 2
        if let splitIndex = bestBoundaryIndex(in: trimmed, around: midpoint, delimiters: [". ", "? ", "! ", "。", "？", "！", "; ", "；"]) {
            let left = String(trimmed[..<splitIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            let right = String(trimmed[splitIndex...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !left.isEmpty, !right.isEmpty { return (left, right) }
        }

        if let splitIndex = bestWhitespaceSplit(in: trimmed, around: midpoint) {
            let left = String(trimmed[..<splitIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            let right = String(trimmed[splitIndex...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !left.isEmpty, !right.isEmpty { return (left, right) }
        }

        let fallbackIdx = trimmed.index(trimmed.startIndex, offsetBy: midpoint)
        let left = String(trimmed[..<fallbackIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
        let right = String(trimmed[fallbackIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !left.isEmpty, !right.isEmpty else { return nil }
        return (left, right)
    }

    private static func splitTranslationText(_ text: String, ratio: Double) -> (String, String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4 else { return (trimmed, "") }

        for separator in ["\n\n", "\n"] {
            if let range = trimmed.range(of: separator) {
                let left = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !left.isEmpty, !right.isEmpty { return (left, right) }
            }
        }

        let targetOffset = max(1, min(trimmed.count - 1, Int((Double(trimmed.count) * ratio).rounded())))
        if let splitIndex = bestBoundaryIndex(in: trimmed, around: targetOffset, delimiters: ["。", "！", "？", "；", ". ", "! ", "? "]) {
            let left = String(trimmed[..<splitIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            let right = String(trimmed[splitIndex...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !left.isEmpty, !right.isEmpty { return (left, right) }
        }
        return (trimmed, "")
    }

    private static func bestBoundaryIndex(in text: String, around targetOffset: Int, delimiters: [String]) -> String.Index? {
        var candidates: [String.Index] = []
        for delimiter in delimiters {
            var searchStart = text.startIndex
            while searchStart < text.endIndex,
                  let range = text.range(of: delimiter, range: searchStart..<text.endIndex) {
                let end = range.upperBound
                if end > text.startIndex && end < text.endIndex {
                    candidates.append(end)
                }
                searchStart = end
            }
        }
        return candidates.min {
            abs(text.distance(from: text.startIndex, to: $0) - targetOffset)
                < abs(text.distance(from: text.startIndex, to: $1) - targetOffset)
        }
    }

    private static func bestWhitespaceSplit(in text: String, around targetOffset: Int) -> String.Index? {
        let candidates = text.indices.filter { index in
            index > text.startIndex && index < text.endIndex && text[index].isWhitespace
        }
        return candidates.min {
            abs(text.distance(from: text.startIndex, to: $0) - targetOffset)
                < abs(text.distance(from: text.startIndex, to: $1) - targetOffset)
        }
    }

    private static func mergeUnique(_ first: [String], _ second: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in first + second where !item.isEmpty && seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }

    private static func endsWithCJK(_ value: String) -> Bool {
        guard let scalar = value.unicodeScalars.last else { return false }
        return (0x4E00...0x9FFF).contains(scalar.value)
    }

    private static func startsWithCJKOrChinesePunct(_ value: String) -> Bool {
        guard let scalar = value.unicodeScalars.first else { return false }
        return (0x4E00...0x9FFF).contains(scalar.value) || (0x3000...0x303F).contains(scalar.value) || (0xFF00...0xFFEF).contains(scalar.value)
    }

    private static func isASCIIWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.value >= 48 && scalar.value <= 57)
            || (scalar.value >= 65 && scalar.value <= 90)
            || (scalar.value >= 97 && scalar.value <= 122)
    }
}
