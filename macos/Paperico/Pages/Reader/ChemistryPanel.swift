import SwiftUI
import UniformTypeIdentifiers
import PDFKit

struct ChemistryPanel: View {
    @Environment(\.palette) private var palette
    @Environment(ReaderStore.self) private var readerStore
    @Environment(AppServices.self) private var services
    @State private var documents: [SourceDocument] = []
    @State private var revisions: [ChemistryRevision] = []
    @State private var selectedDocumentId = ""
    @State private var importing = false
    @State private var importResult = false
    @State private var busy = false
    @State private var error = ""
    @State private var preview: ChemicalSourcePreview?

    private var paperId: String { readerStore.paper?.paper.id ?? "" }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                Text("源文件").font(.system(size: 14, weight: .semibold))
                ForEach(documents) { document in
                    Label(document.originalFileName, systemImage: document.role == .main ? "doc.text" : "paperclip")
                        .font(.system(size: 12)).foregroundStyle(palette.gray600)
                        .lineLimit(2)
                }
                if !documents.isEmpty {
                    PillPicker(selection: $selectedDocumentId,
                        options: documents.map { ($0.id, $0.originalFileName) })
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { importActions }
                    VStack(alignment: .leading, spacing: 8) { importActions }
                }
                if busy { ProgressView("正在整理结构…").font(.system(size: 12)) }
                if !error.isEmpty {
                    Text(error).font(.system(size: 12)).foregroundStyle(palette.danger)
                        .textSelection(.enabled)
                }
                if revisions.flatMap(\.molecules).isEmpty && !busy {
                    Text("尚无化学识别结果。可以导入 MinerU.Chem 返回的 JSON，并与所选源文件关联。")
                        .font(.system(size: 12)).foregroundStyle(palette.gray500)
                }
                ForEach(revisions, id: \.id) { revision in
                    ForEach(revision.molecules) { molecule in
                        moleculeCard(molecule, revision: revision)
                    }
                }
            }.padding(16)
        }
        .task(id: paperId) { await reload() }
        .fileImporter(isPresented: $importing, allowedContentTypes: importResult ? [.json] : [.pdf]) { result in
            switch result {
            case .success(let url): Task { await importFile(url) }
            case .failure(let failure): error = failure.localizedDescription
            }
        }
        .sheet(item: $preview) { selection in
            ChemicalSourceSheet(selection: selection)
        }
    }

    @ViewBuilder private var importActions: some View {
        ToolbarButton(title: "添加补充材料", icon: "paperclip", disabled: busy || paperId.isEmpty) {
            importResult = false
            importing = true
        }
        ToolbarButton(title: "导入识别结果", icon: Ic.upload,
                      disabled: busy || selectedDocumentId.isEmpty) {
            importResult = true
            importing = true
        }
    }

    private func moleculeCard(_ molecule: MoleculeOccurrence, revision: ChemistryRevision) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                if let svg = molecule.computedStructure?.svg,
                   let image = NSImage(data: Data(svg.utf8)) {
                    Image(nsImage: image).resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 170)
                        .background(.white, in: RoundedRectangle(cornerRadius: 10))
                }
                if let formula = molecule.computedStructure?.formula {
                    Text("分子式 \(formula)").font(.system(size: 13))
                    Text("根据识别结构本地计算 · RDKit \(molecule.computedStructure?.version ?? "")")
                        .font(.system(size: 11)).foregroundStyle(palette.gray500)
                } else if let reason = molecule.computedStructure?.reason {
                    Text(reason).font(.system(size: 12)).foregroundStyle(palette.gray500)
                }
                Text(molecule.smilesExpanded.isEmpty ? "未获得展开结构" : molecule.smilesExpanded)
                    .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { moleculeActions(molecule, revision: revision) }
                    VStack(alignment: .leading, spacing: 8) { moleculeActions(molecule, revision: revision) }
                }
                Menu("核对状态") {
                    ForEach([ChemicalReviewState.unreviewed, .accepted, .rejected], id: \.self) { state in
                        Button(state.label) {
                            Task {
                                do {
                                    try await services.library.setMoleculeReview(paperId: paperId,
                                        occurrenceId: molecule.id, state: state)
                                    await reload()
                                } catch { self.error = error.localizedDescription }
                            }
                        }
                    }
                }.font(.system(size: 12))
            }.padding(.top, 10)
        } label: {
            HStack(spacing: 8) {
                Text(molecule.label.isEmpty ? "未标注代号" : molecule.label)
                    .font(.system(size: 14, weight: .medium))
                Spacer(minLength: 0)
                ChemicalReviewBadge(state: molecule.reviewState)
            }
        }
        .padding(12).liquidInset(cornerRadius: 14)
    }

    @ViewBuilder private func moleculeActions(_ molecule: MoleculeOccurrence, revision: ChemistryRevision) -> some View {
        if let evidence = revision.evidence.first(where: { $0.id == molecule.evidenceId }),
           let region = evidence.region,
           let source = documents.first(where: { $0.id == molecule.documentId }),
           let url = services.library.layout.fileURL(forRelativePath: source.relativePath) {
            ToolbarButton(title: "原文 P\(region.pageIndex + 1)", icon: Ic.fileText) {
                preview = ChemicalSourcePreview(url: url, name: source.originalFileName, region: region)
            }
        }
        ToolbarButton(title: "复制 SMILES", icon: "doc.on.doc", disabled: molecule.smilesExpanded.isEmpty) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(molecule.smilesExpanded, forType: .string)
        }
    }

    private func reload() async {
        let id = paperId
        guard !id.isEmpty else { return }
        do {
            let sources = try await services.library.sourceDocuments(paperId: id)
            let values = try await services.library.chemistryRevisions(paperId: id)
            guard paperId == id else { return }
            documents = sources
            revisions = values
            if !sources.contains(where: { $0.id == selectedDocumentId }) { selectedDocumentId = sources.first?.id ?? "" }
        } catch { self.error = error.localizedDescription }
    }

    private func importFile(_ url: URL) async {
        let id = paperId
        let selected = selectedDocumentId
        let isResult = importResult
        busy = true
        error = ""
        defer { busy = false }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            if isResult {
                guard let source = documents.first(where: { $0.id == selected }) else {
                    throw PipelineError("请先选择结果对应的源文件。")
                }
                try await importMolecules(data, source: source, paperId: id)
            } else {
                _ = try await services.library.addSourceDocument(paperId: id, fileName: url.lastPathComponent, data: data)
            }
            if paperId == id { await reload() }
        } catch { self.error = error.localizedDescription }
    }

    private func importMolecules(_ data: Data, source: SourceDocument, paperId: String) async throws {
        let result = try ChemClient.parseResult(data)
        let engine = ChemicalStructureService()
        let revisionId = UUID().uuidString.lowercased()
        let jobId = "import-\(revisionId)"
        var molecules: [MoleculeOccurrence] = []
        var evidence: [SourceEvidence] = []
        for raw in result.molecules {
            try Task.checkCancellation()
            let evidenceId = UUID().uuidString.lowercased()
            let occurrenceId = UUID().uuidString.lowercased()
            let region = try? raw.pageIdx.map { try EvidenceRegion(pageIndex: $0, bounds: raw.bboxNormalized) }
            evidence.append(SourceEvidence(id: evidenceId, paperId: paperId,
                documentId: source.id, documentRevision: source.revision, region: region,
                quote: "", quoteHash: ""))
            let input = raw.smilesExpanded.flatMap { $0.isEmpty ? nil : $0 } ?? raw.molBlock ?? ""
            let computed: ChemicalStructure
            if input.isEmpty {
                computed = ChemicalStructure(computable: false, reason: raw.error ?? "未获得可计算结构。", version: "2026.09.3")
            } else { computed = try await engine.analyze(input) }
            let entity = try await services.library.registerChemicalStructure(computed)
            molecules.append(MoleculeOccurrence(id: occurrenceId, documentId: source.id,
                documentRevision: source.revision, providerJobId: jobId, providerMoleculeId: raw.molId,
                label: raw.molIdt ?? "", smilesExpanded: raw.smilesExpanded ?? "",
                smilesUnexpanded: raw.smilesUnexpanded ?? "", molBlock: raw.molBlock ?? "",
                svg: raw.svg, evidenceId: evidenceId, entityId: entity?.id,
                entityRevision: entity?.revision, computedStructure: computed,
                reviewState: raw.pageIdx != nil && region == nil ? .conflict : .unreviewed))
        }
        let revision = ChemistryRevision(id: revisionId, documentId: source.id,
            documentRevision: source.revision, providerJobId: jobId, molecules: molecules,
            reactions: [], experiments: [], evidence: evidence, createdAt: PaperLibrary.now())
        try await services.library.saveChemistryRevision(revision, rawData: data, paperId: paperId)
    }
}

private struct ChemicalSourcePreview: Identifiable {
    let id = UUID()
    let url: URL
    let name: String
    let region: EvidenceRegion
}

private struct ChemicalSourceSheet: View {
    @Environment(\.dismiss) private var dismiss
    let selection: ChemicalSourcePreview

    var body: some View {
        VStack(alignment: .leading, spacing: SheetSpec.spacing) {
            HStack {
                Text("\(selection.name) · P\(selection.region.pageIndex + 1)").font(SheetSpec.titleFont)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            ChemicalSourcePDF(url: selection.url, region: selection.region)
        }
        .padding(SheetSpec.padding)
        .frame(minWidth: 460, idealWidth: 720, minHeight: 520)
    }
}

private struct ChemicalSourcePDF: NSViewRepresentable {
    let url: URL
    let region: EvidenceRegion

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayBox = .mediaBox
        view.document = PDFDocument(url: url)
        if let page = view.document?.page(at: region.pageIndex) {
            view.go(to: page)
            if let bounds = PDFEvidenceGeometry.rectangle(for: region,
                    mediaBox: page.bounds(for: .mediaBox), rotation: page.rotation) {
                let annotation = PDFAnnotation(bounds: bounds, forType: .square, withProperties: nil)
                annotation.color = .clear
                annotation.interiorColor = NSColor.controlAccentColor.withAlphaComponent(0.25)
                page.addAnnotation(annotation)
            }
        }
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {}
}
