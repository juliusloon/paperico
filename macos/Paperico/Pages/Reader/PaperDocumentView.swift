import SwiftUI
import WebKit

/// A single offline document surface preserves the web reader's typography and
/// KaTeX layout. Native stores still own papers, navigation, chat and persistence.
struct PaperDocumentView: View {
    let detail: PaperDetail
    let evidence: [ReaderEvidence]
    let selectedEvidence: Int
    let onEvidence: (ReaderEvidence) -> Void
    let annotations: [String: ReaderNodeAnnotation]
    let onAnnotation: (String, String, String, String) -> Void
    let onAnnotationFocus: (Bool) -> Void
    let layout: LibraryLayout
    let fontSize: CGFloat
    let mode: BilingualMode
    let outlineWidth: CGFloat
    let progress: Double
    let pendingTarget: String?
    let centered: Bool
    var bodyEditMode = false
    var editBlocks: [Block] = []
    var editRevision = 0
    var selectedEditBlockIds: [String] = []
    var onBodyEditSelect: ([String], EditableBlockField?) -> Void = { _, _ in }
    var onBodyEditDraft: (String, EditableBlockField, String) -> Void = { _, _, _ in }
    var onBodyEditCommit: (String, EditableBlockField, String) -> Void = { _, _, _ in }
    var onBodyEditFocus: (Bool) -> Void = { _ in }
    let onProgress: (Double, String) -> Void
    let onAttach: (AttachedContext) -> Void
    let onJump: (String) -> Void
    @Environment(\.palette) private var palette
    @Environment(\.backgroundOpacity) private var backgroundOpacity
    @Environment(\.glassOpacity) private var glassOpacity
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectionState = DocumentSelectionState()

    var body: some View {
        GeometryReader { geometry in
            PaperWebSurface(document: self, selectionState: selectionState)
                .overlay(alignment: .top) {
                    // Soften text as it moves behind the traffic lights and glass controls.
                    let base = palette.windowCanvas.opacity(reduceTransparency ? 1 : backgroundOpacity)
                    LinearGradient(stops: [
                        .init(color: base, location: 0),
                        .init(color: base.opacity(0.93), location: 0.54),
                        .init(color: .clear, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                    .frame(height: 73)
                    .allowsHitTesting(false)
                }
                .overlay {
                    if let selection = selectionState.selection {
                        SelectionActionOverlay(selectionRect: selection.rect, viewport: geometry.size) {
                            onAttach(AttachedContext(type: "text_selection", refBlockId: selection.blockId,
                                                     refEntityId: nil, snippet: selection.snippet))
                            selectionState.clear()
                        }
                    }
                }
                .overlay(alignment: .topLeading) {
                    if outlineWidth > 0, let editor = selectionState.annotationEditor {
                        ReaderAnnotationEditor(field: editor.field, value: editor.value, size: editor.rect.size,
                                               fontSize: editor.fontSize, fontWeight: editor.fontWeight) {
                            selectionState.input(editor, value: $0)
                        } onFinish: { value, commit in
                            selectionState.input(editor, value: value, phase: commit ? "commit" : "cancel")
                        } onResize: { size in
                            selectionState.resize(editor, size: size)
                        }
                        .id(editor.blockId + ":" + editor.field)
                        .offset(x: editor.rect.minX, y: editor.rect.minY)
                    } else if outlineWidth > 0, let actions = selectionState.annotationActions {
                        ReaderAnnotationActions { field in selectionState.begin(actions.blockId, field: field) }
                            onLeave: { selectionState.clearActions() }
                            .offset(x: actions.rect.minX, y: actions.rect.minY)
                    }
                }
                .clipped()
        }
    }

    fileprivate var style: [String: Any] {
        var colors: [String: String] = [:]
        let tokens: [(String, Color)] = [
            ("gray-0",palette.gray0),("gray-50",palette.gray50),("gray-100",palette.gray100),
            ("gray-200",palette.gray200),("gray-300",palette.gray300),("gray-400",palette.gray400),
            ("gray-500",palette.gray500),("gray-600",palette.gray600),("gray-700",palette.gray700),("gray-800",palette.gray800),
            ("gray-900",palette.gray900),("accent",palette.accent),("accent-foreground",palette.accentForeground),("accent-soft",palette.accentSoft),
            ("accent-faint",palette.accentFaint),("inset-surface",palette.insetSurface)
        ]
        for (key, color) in tokens {
            if let c = NSColor(color).usingColorSpace(.sRGB) {
                colors[key] = String(format: "rgba(%d,%d,%d,%.4f)", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255), c.alphaComponent)
            }
        }
        return ["colors":colors,"fontSize":Double(fontSize),"mode":mode.rawValue,
                "outlineWidth":Double(outlineWidth),"compact":false,"dark":palette.dark,
                "insetRadius":Double(CornerRadius.inset),"nativeAnnotations":true,
                "glassOpacity":reduceTransparency ? 1 : min(1, max(0, glassOpacity)),
                "reduceTransparency":reduceTransparency,"reduceMotion":reduceMotion]
    }

}

private struct DocumentSelection {
    let blockId: String?
    let snippet: String
    let rect: CGRect
}

private struct DocumentAnnotationActions {
    let blockId: String
    let rect: CGRect
}

private struct DocumentAnnotationEditor {
    let blockId: String
    let field: String
    let value: String
    let rect: CGRect
    let fontSize: CGFloat
    let fontWeight: NSFont.Weight
}

@MainActor @Observable
private final class DocumentSelectionState {
    var selection: DocumentSelection?
    var annotationEditor: DocumentAnnotationEditor?
    var annotationActions: DocumentAnnotationActions?
    @ObservationIgnored weak var webView: WKWebView?
    func clear() {
        selection = nil
        webView?.evaluateJavaScript("window.papericoClearSelection()")
    }
    func input(_ editor: DocumentAnnotationEditor, value: String, phase: String = "draft") {
        if phase == "draft", annotationEditor?.blockId == editor.blockId, annotationEditor?.field == editor.field {
            annotationEditor = DocumentAnnotationEditor(blockId: editor.blockId, field: editor.field, value: value,
                rect: editor.rect, fontSize: editor.fontSize, fontWeight: editor.fontWeight)
        }
        webView?.callAsyncJavaScript("window.papericoAnnotationInput?.(id,field,value,phase)",
                                    arguments: ["id":editor.blockId,"field":editor.field,"value":value,"phase":phase], in: nil, in: .page)
    }
    func resize(_ editor: DocumentAnnotationEditor, size: CGSize) {
        webView?.callAsyncJavaScript("window.papericoResizeAnnotation?.(id,field,width,height)",
                                    arguments: ["id":editor.blockId,"field":editor.field,"width":size.width,"height":size.height], in: nil, in: .page)
    }
    func begin(_ blockId: String, field: String) {
        annotationActions = nil
        webView?.callAsyncJavaScript("window.papericoOpenAnnotation?.(id,field)", arguments: ["id":blockId,"field":field], in: nil, in: .page)
    }
    func clearActions() {
        annotationActions = nil
        webView?.evaluateJavaScript("window.papericoClearAnnotationActions?.()")
    }
}

private struct PaperWebSurface: NSViewRepresentable {
    let document: PaperDocumentView
    let selectionState: DocumentSelectionState

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator, name: "reader")
        config.setURLSchemeHandler(context.coordinator.images, forURLScheme: "paperico-image")
        let view = AnnotationWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        // WebKit still paints its own canvas when CSS and the overscroll color
        // are clear on macOS. Keep this compatibility hook scoped to this view.
        // Guard the setter so an OS that removes it retains a usable reader.
        if view.responds(to: NSSelectorFromString("_setDrawsBackground:")) {
            view.setValue(false, forKey: "drawsBackground")
        }
        view.underPageBackgroundColor = .clear
        context.coordinator.webView = view
        selectionState.webView = view
        let resource = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Resources/Reader")
        if let resource {
            view.loadFileURL(resource, allowingReadAccessTo: resource.deletingLastPathComponent())
        }
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.parent = self
        view.underPageBackgroundColor = .clear
        context.coordinator.update()
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.parent.selectionState.annotationEditor = nil
        coordinator.parent.selectionState.annotationActions = nil
        coordinator.parent.document.onAnnotationFocus(false)
        view.configuration.userContentController.removeScriptMessageHandler(forName: "reader")
        view.navigationDelegate = nil
        view.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var parent: PaperWebSurface
        weak var webView: WKWebView?
        let images = PaperImageSchemeHandler()
        private var ready = false
        private var documentReady = false
        private var loadedDetail: PaperDetail?
        private var lastEvidence: [ReaderEvidence] = []
        private var lastSelected: Int?
        private var lastStyle: NSDictionary?
        private var lastAnnotations: NSDictionary?
        private var lastTarget: String?
        private var lastBodyEditMode: Bool?
        private var lastEditRevision: Int?
        private var lastSelectedEditBlockIds: [String] = []
        private var applyingStyle = false
        private var queuedStyle: [String: Any]?

        init(_ parent: PaperWebSurface) { self.parent = parent }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true
            update()
        }

        func update() {
            guard ready, let webView else { return }
            let doc = parent.document
            let needsFullLoad: Bool
            if let existing = loadedDetail {
                needsFullLoad = existing.paper.id != doc.detail.paper.id
            } else {
                needsFullLoad = true
            }

            if needsFullLoad {
                parent.selectionState.annotationEditor = nil
                parent.selectionState.annotationActions = nil
                documentReady = false
                images.urls = Dictionary(uniqueKeysWithValues: doc.detail.blocks.compactMap { block in
                    guard !block.imagePath.isEmpty, let url = doc.layout.fileURL(forRelativePath: block.imagePath) else { return nil }
                    return (block.id, url)
                })
                let encoder = JSONEncoder()
                encoder.keyEncodingStrategy = .convertToSnakeCase
                guard let data = try? encoder.encode(doc.detail),
                      var payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
                lastEvidence = doc.evidence
                payload["evidence"] = evidencePayload()
                lastSelected = nil
                payload["annotations"] = annotationPayload()
                payload["progress"] = doc.progress
                payload["excluded_block_ids"] = zip(doc.detail.blocks, PaperContentScope.regions(doc.detail.blocks))
                    .filter { $0.1 != .body }.map { $0.0.id }
                if let outlines = try? encoder.encode(PaperOutline.entries(doc.detail.blocks)),
                   let values = try? JSONSerialization.jsonObject(with: outlines) {
                    payload["outline_entries"] = values
                }
                payload["edit_mode"] = doc.bodyEditMode
                payload["selected_block_ids"] = doc.selectedEditBlockIds
                loadedDetail = doc.detail
                lastBodyEditMode = doc.bodyEditMode
                lastEditRevision = doc.editRevision
                lastSelectedEditBlockIds = doc.selectedEditBlockIds
                lastTarget = nil
                webView.callAsyncJavaScript("window.papericoLoad(payload)", arguments: ["payload":payload], in: nil, in: .page) { [weak self] _ in
                    self?.applyPendingJump()
                }
            } else {
                if loadedDetail?.paper != doc.detail.paper {
                    loadedDetail?.paper = doc.detail.paper
                    let metaEncoder = JSONEncoder()
                    metaEncoder.keyEncodingStrategy = .convertToSnakeCase
                    if let data = try? metaEncoder.encode(doc.detail.paper),
                       let paperPayload = try? JSONSerialization.jsonObject(with: data) {
                        webView.callAsyncJavaScript("window.papericoUpdateMeta?.(paper)", arguments: ["paper": paperPayload], in: nil, in: .page)
                    }
                }
                let effectiveBlocks = doc.bodyEditMode ? doc.editBlocks : doc.detail.blocks
                if lastEditRevision != doc.editRevision || loadedDetail?.blocks != doc.detail.blocks || loadedDetail?.entities != doc.detail.entities {
                    lastEditRevision = doc.editRevision
                    lastBodyEditMode = doc.bodyEditMode
                    lastSelectedEditBlockIds = doc.selectedEditBlockIds
                    loadedDetail = doc.detail
                    images.urls = Dictionary(uniqueKeysWithValues: effectiveBlocks.compactMap { block in
                        guard !block.imagePath.isEmpty, let url = doc.layout.fileURL(forRelativePath: block.imagePath) else { return nil }
                        return (block.id, url)
                    })
                    if let payload = blocksUpdatePayload(blocks: effectiveBlocks, entities: doc.detail.entities,
                                                           editMode: doc.bodyEditMode, selectedIds: doc.selectedEditBlockIds) {
                        webView.callAsyncJavaScript("window.papericoUpdateBlocks(payload)", arguments: ["payload": payload], in: nil, in: .page)
                    }
                } else if lastBodyEditMode != doc.bodyEditMode {
                    lastBodyEditMode = doc.bodyEditMode
                    lastSelectedEditBlockIds = doc.selectedEditBlockIds
                    webView.callAsyncJavaScript("window.papericoSetEditMode(active, selectedIds)",
                                                arguments: ["active": doc.bodyEditMode, "selectedIds": doc.selectedEditBlockIds],
                                                in: nil, in: .page)
                } else if lastSelectedEditBlockIds != doc.selectedEditBlockIds, doc.bodyEditMode {
                    lastSelectedEditBlockIds = doc.selectedEditBlockIds
                    webView.callAsyncJavaScript("window.papericoSetEditMode(active, selectedIds)",
                                                arguments: ["active": true, "selectedIds": doc.selectedEditBlockIds],
                                                in: nil, in: .page)
                }
            }
            if lastEvidence != doc.evidence {
                lastEvidence = doc.evidence
                lastSelected = nil
                webView.callAsyncJavaScript("window.papericoEvidence(records)", arguments: ["records": evidencePayload()], in: nil, in: .page)
            }
            if lastSelected != doc.selectedEvidence {
                lastSelected = doc.selectedEvidence
                webView.callAsyncJavaScript("window.papericoSelectEvidence(index)", arguments: ["index": doc.selectedEvidence], in: nil, in: .page)
            }
            let annotations = annotationPayload()
            if lastAnnotations != annotations as NSDictionary {
                lastAnnotations = annotations as NSDictionary
                webView.callAsyncJavaScript("window.papericoAnnotations(values)", arguments: ["values": annotations], in: nil, in: .page)
            }
            let style = doc.style
            if lastStyle != style as NSDictionary {
                lastStyle = style as NSDictionary
                queuedStyle = style
                applyStyle()
            }
            applyPendingJump()
        }

        private func blocksUpdatePayload(blocks: [Block], entities: [MethodEntity], editMode: Bool, selectedIds: [String]) -> [String: Any]? {
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            guard let blockData = try? encoder.encode(blocks),
                  let blockValues = try? JSONSerialization.jsonObject(with: blockData),
                  let entityData = try? encoder.encode(entities),
                  let entityValues = try? JSONSerialization.jsonObject(with: entityData),
                  let outlineData = try? encoder.encode(PaperOutline.entries(blocks)),
                  let outlineValues = try? JSONSerialization.jsonObject(with: outlineData) else { return nil }
            let excluded = zip(blocks, PaperContentScope.regions(blocks)).filter { $0.1 != .body }.map { $0.0.id }
            return [
                "blocks": blockValues,
                "entities": entityValues,
                "excluded_block_ids": excluded,
                "outline_entries": outlineValues,
                "evidence": evidencePayload(),
                "edit_mode": editMode,
                "selected_block_ids": selectedIds
            ]
        }

        private func evidencePayload() -> [[String: Any]] {
            guard let data = try? JSONEncoder().encode(lastEvidence),
                  let records = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
            return records
        }

        private func annotationPayload() -> [String: Any] {
            guard let data = try? JSONEncoder().encode(parent.document.annotations),
                  let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
            return payload
        }

        // Coalesce rapid layout updates rather than queuing a JS call for every
        // pointer event. The native splitter itself never animates while dragging.
        private func applyStyle() {
            guard !applyingStyle, let style = queuedStyle, let webView else { return }
            queuedStyle = nil
            applyingStyle = true
            webView.callAsyncJavaScript("window.papericoStyle(style)", arguments: ["style":style], in: nil, in: .page) { [weak self] _ in
                guard let self else { return }
                self.applyingStyle = false
                self.applyStyle()
            }
        }

        private func applyPendingJump() {
            guard documentReady else { return }
            guard let target = parent.document.pendingTarget else { lastTarget = nil; return }
            guard target != lastTarget, let webView else { return }
            lastTarget = target
            webView.callAsyncJavaScript("window.papericoJump(id,centered)", arguments: ["id":target,"centered":parent.document.centered], in: nil, in: .page)
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let data = message.body as? [String: Any], data["paperId"] as? String == parent.document.detail.paper.id,
                  let type = data["type"] as? String else { return }
            let blockId = data["blockId"] as? String
            let block = parent.document.detail.blocks.first { $0.id == blockId }
            switch type {
            case "evidence":
                guard let blockId, block != nil, let match = parent.document.evidence.first(where: {
                    $0.item == data["item"] as? String && $0.document == data["document"] as? String &&
                    $0.kind.rawValue == data["kind"] as? String && $0.blocks.contains(blockId)
                }) else { return }
                parent.document.onEvidence(match)
            case "annotationActions":
                guard data["active"] as? Bool == true else { parent.selectionState.annotationActions = nil; return }
                guard let blockId, block != nil, parent.selectionState.annotationEditor == nil,
                      let values = data["rect"] as? [String: Double], let x = values["x"], let y = values["y"],
                      x.isFinite, y.isFinite else { return }
                parent.selectionState.annotationActions = DocumentAnnotationActions(blockId: blockId, rect: CGRect(x: x, y: y, width: 30, height: 30))
            case "annotationEditor":
                guard data["active"] as? Bool == true else {
                    parent.selectionState.annotationEditor = nil
                    return
                }
                guard let blockId, block != nil,
                      let field = data["field"] as? String, ["title", "note"].contains(field),
                      let values = data["rect"] as? [String: Double],
                      let x = values["x"], let y = values["y"], let width = values["width"], let height = values["height"],
                      [x, y, width, height].allSatisfy({ $0.isFinite }), width > 0, height >= 64 else { return }
                parent.selectionState.selection = nil
                parent.selectionState.annotationActions = nil
                let weight = data["fontWeight"] as? Double ?? 400
                let size = data["fontSize"] as? Double ?? 14
                parent.selectionState.annotationEditor = DocumentAnnotationEditor(blockId: blockId, field: field,
                    value: data["value"] as? String ?? "", rect: CGRect(x: x, y: y, width: width, height: height),
                    fontSize: min(40, max(8, size.isFinite ? size : 14)),
                    fontWeight: weight >= 650 ? .bold : (weight >= 600 ? .semibold : (weight >= 500 ? .medium : .regular)))
            case "annotationFocus":
                (webView as? AnnotationWebView)?.editingNodeNote = (data["note"] as? Bool ?? false) && !(data["native"] as? Bool ?? false)
                parent.document.onAnnotationFocus(data["editing"] as? Bool ?? false)
            case "annotation":
                guard let blockId, block != nil, let phase = data["phase"] as? String,
                      ["draft", "commit", "cancel"].contains(phase) else { return }
                parent.document.onAnnotation(blockId, data["field"] as? String ?? "", data["value"] as? String ?? "", phase)
            case "loaded":
                documentReady = true
                applyPendingJump()
            case "progress":
                if let value = data["progress"] as? Double { parent.document.onProgress(value,blockId ?? "") }
            case "jump":
                if let blockId, block != nil { parent.document.onJump(blockId) }
            case "selectionChanged":
                guard let snippet = data["snippet"] as? String, !snippet.isEmpty,
                      let values = data["rect"] as? [String: Double],
                      let x = values["x"], let y = values["y"], let width = values["width"], let height = values["height"],
                      [x, y, width, height].allSatisfy({ $0.isFinite }), width > 0, height > 0 else {
                    parent.selectionState.selection = nil
                    return
                }
                parent.selectionState.selection = DocumentSelection(blockId: block?.id, snippet: String(snippet.prefix(6000)),
                                                                    rect: CGRect(x: x, y: y, width: width, height: height))
            case "selection":
                guard let snippet = data["snippet"] as? String, !snippet.isEmpty else { return }
                parent.document.onAttach(AttachedContext(type: "text_selection",refBlockId: block?.id,refEntityId: nil,snippet: String(snippet.prefix(6000))))
            case "figure":
                guard let block else { return }
                parent.document.onAttach(AttachedContext(type: "figure",refBlockId: block.id,refEntityId: nil,snippet: nil))
            case "entity":
                guard let id = data["id"] as? String, let entity = parent.document.detail.entities.first(where: { $0.id == id }) else { return }
                parent.document.onAttach(AttachedContext(type: "method_card",refBlockId: block?.id,refEntityId: id,snippet: entity.name))
            case "bodyEditSelect":
                let ids = data["blockIds"] as? [String] ?? []
                let focusedField = (data["focusedField"] as? String).flatMap { EditableBlockField(rawValue: $0) }
                lastSelectedEditBlockIds = ids
                parent.document.onBodyEditSelect(ids, focusedField)
            case "bodyEditFocus":
                parent.document.onBodyEditFocus(data["editing"] as? Bool ?? false)
            case "bodyEditDraft":
                guard let blockId, let fieldRaw = data["field"] as? String,
                      let field = EditableBlockField(rawValue: fieldRaw) else { return }
                parent.document.onBodyEditDraft(blockId, field, data["value"] as? String ?? "")
            case "bodyEditCommit":
                guard let blockId, let fieldRaw = data["field"] as? String,
                      let field = EditableBlockField(rawValue: fieldRaw) else { return }
                parent.document.onBodyEditCommit(blockId, field, data["value"] as? String ?? "")
            default: break
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url else { decisionHandler(.cancel); return }
            if action.navigationType == .linkActivated {
                if ["https","http","mailto"].contains(url.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(url) }
                decisionHandler(.cancel)
            } else {
                decisionHandler(url.isFileURL ? .allow : .cancel)
            }
        }
    }
}

@MainActor private final class AnnotationWebView: WKWebView {
    var editingNodeNote = false
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if editingNodeNote, event.modifierFlags.intersection([.command, .control, .option]) == .command,
           let key = event.charactersIgnoringModifiers?.lowercased(), ["b", "i", "h"].contains(key) {
            callAsyncJavaScript("window.papericoFormatNodeNote?.(key)", arguments: ["key": key], in: nil, in: .page)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Exposes only this paper's validated local image URLs to the document; it
/// cannot read arbitrary paths or fetch remote images supplied by Markdown.
@MainActor
final class PaperImageSchemeHandler: NSObject, WKURLSchemeHandler {
    var urls: [String: URL] = [:]
    private var active: [ObjectIdentifier: WKURLSchemeTask] = [:]

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let request = task.request.url, request.host == "block",
              let url = urls[String(request.path.dropFirst()).removingPercentEncoding ?? ""] else {
            task.didFailWithError(URLError(.fileDoesNotExist)); return
        }
        let id = ObjectIdentifier(task)
        active[id] = task
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try Data(contentsOf: url) }
            DispatchQueue.main.async {
                guard let self, let task = self.active.removeValue(forKey: id) else { return }
                switch result {
                case .success(let data):
                    let mime = Self.mimeType(for: url, data: data)
                    task.didReceive(URLResponse(url: request, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil))
                    task.didReceive(data)
                    task.didFinish()
                case .failure(let error): task.didFailWithError(error)
                }
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        active.removeValue(forKey: ObjectIdentifier(task))
    }

    private static func mimeType(for url: URL, data: Data) -> String {
        switch url.pathExtension.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        default:
            if data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) { return "image/png" }
            if data.starts(with: [255, 216, 255]) { return "image/jpeg" }
            if data.starts(with: Data("GIF8".utf8)) { return "image/gif" }
            if data.count >= 12, data.prefix(4) == Data("RIFF".utf8), data[8..<12] == Data("WEBP".utf8) { return "image/webp" }
            return "image/jpeg"
        }
    }
}
