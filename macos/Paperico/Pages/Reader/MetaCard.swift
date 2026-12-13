import SwiftUI

/// Paper overview: publication, title, compact facts and a readable summary.
struct MetaCard: View {
    @Environment(\.palette) private var palette
    @Environment(ReaderStore.self) private var readerStore
    @Environment(AppServices.self) private var services
    @Environment(Router.self) private var router

    var onOpenChemistry: ((Router.Inspector, String?, String?) -> Void)? = nil

    init(onOpenChemistry: ((Router.Inspector, String?, String?) -> Void)? = nil) {
        self.onOpenChemistry = onOpenChemistry
    }

    private struct ChemistryOverview {
        struct MoleculeChip: Identifiable {
            let id: String
            let documentId: String
            let label: String
            let tooltip: String
        }
        struct ReactionChip: Identifiable {
            let id: String
            let documentId: String
            let label: String
            let tooltip: String
        }
        var molecules: [MoleculeChip] = []
        var reactions: [ReactionChip] = []
        var primaryDocumentId: String?
        var recommendation: ChemistryRecommendation?
    }

    private struct OverviewMetrics: Equatable {
        var key: String = ""
        var minutes: Int = 1
        var outlineCount: Int = 0
    }

    @State private var chemOverview = ChemistryOverview()
    @State private var metrics = OverviewMetrics()

    var body: some View {
        if let detail = readerStore.paper {
            ScrollView {
                overview(detail).padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 18)
            }
            .scrollEdgeFade(top: 18)
            .onAppear { refreshMetrics(for: detail) }
            .onChange(of: metricsKey(for: detail)) { _, _ in refreshMetrics(for: detail) }
            .task(id: "\(detail.paper.id)-\(services.chemistry.changeVersion)") {
                await loadChemistryOverview(paperId: detail.paper.id)
            }
        }
    }

    private func metricsKey(for detail: PaperDetail) -> String {
        "\(detail.paper.id)-\(detail.blocks.count)"
    }

    private func computeMetrics(for detail: PaperDetail) -> OverviewMetrics {
        let characters = detail.blocks.reduce(0) { $0 + $1.textOriginal.count }
        let minutes = max(1, Int((Double(characters) / 1100).rounded()))
        let outlineCount = PaperOutline.entries(detail.blocks).count
        return OverviewMetrics(key: metricsKey(for: detail), minutes: minutes, outlineCount: outlineCount)
    }

    private func refreshMetrics(for detail: PaperDetail) {
        let key = metricsKey(for: detail)
        guard metrics.key != key else { return }
        metrics = computeMetrics(for: detail)
    }

    private func overview(_ detail: PaperDetail) -> some View {
        let paper = detail.paper
        let activeMetrics = metrics.key == metricsKey(for: detail) ? metrics : computeMetrics(for: detail)
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Text(paper.displayTitle)
                    .font(.system(size: 18, weight: .semibold)).foregroundStyle(palette.gray900)
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                if !paper.titleZh.isEmpty && paper.titleZh != paper.displayTitle {
                    Text(paper.titleZh).font(.system(size: 13)).foregroundStyle(palette.gray600)
                        .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                }
                if !paper.venue.isEmpty || paper.year != nil {
                    HStack(spacing: 8) {
                        if !paper.venue.isEmpty { Text(paper.venue) }
                        if let year = paper.year { Text(String(year)) }
                    }
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(palette.gray600)
                }
                if !paper.authors.isEmpty {
                    Text(paper.authors.joined(separator: " · "))
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.gray500)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                FlowChips(spacing: 8) {
                    if let doi = paper.doi, !doi.isEmpty {
                        Text("DOI · \(doi)")
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(palette.gray500)
                    }
                    if let arxiv = paper.arxivId, !arxiv.isEmpty {
                        Text("arXiv · \(arxiv)")
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(palette.gray500)
                    }
                    Text(paper.metaSource == MetaSource.manual ? "手动录入" : (paper.metaSource == MetaSource.auto ? "自动识别" : "本地记录"))
                        .font(.system(size: 11))
                        .foregroundStyle(palette.gray400)
                }
            }
            FlowChips(spacing: 7) {
                fact("\(activeMetrics.minutes) 分钟", icon: "clock")
                fact("\(activeMetrics.outlineCount) 节点", icon: "text.alignleft")
                if !paper.difficultyEstimate.isEmpty { fact(paper.difficultyEstimate, icon: "gauge.with.dots.needle.50percent") }
            }
            if !paper.tldr.isEmpty {
                HStack(alignment: .top, spacing: 12) {
                    Capsule().fill(palette.accent.opacity(0.7)).frame(width: 3)
                    VStack(alignment: .leading, spacing: 7) {
                        Text("研究要点").font(.system(size: 11, weight: .semibold)).foregroundStyle(palette.accent)
                        Text(paper.tldr).font(.system(size: 14, weight: .medium))
                            .foregroundStyle(palette.gray800).lineSpacing(5)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(13).liquidInset(cornerRadius: CornerRadius.inset, tint: palette.accentFaint)
            }
            if !paper.domainTags.isEmpty {
                FlowChips {
                    ForEach(paper.domainTags, id: \.self) { tag in
                        Text(tag).font(.system(size: 11)).foregroundStyle(palette.gray600)
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(Capsule(style: .continuous).fill(palette.insetSurface))
                            .overlay(Capsule(style: .continuous).strokeBorder(palette.hairlineBorder, lineWidth: 0.5))
                    }
                }
            }
            if hasChemistrySummary {
                chemistryOverviewSection
            }
            if !paper.narrativeSummary.isEmpty {
                summary("全文主线") { Text(paper.narrativeSummary).summaryBody(palette: palette) }
            }
            if !paper.contributions.isEmpty {
                summary("核心贡献") {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(paper.contributions.enumerated()), id: \.offset) { index, item in
                            HStack(alignment: .firstTextBaseline, spacing: 9) {
                                Text("\(index + 1)").font(.system(size: 11, weight: .medium)).foregroundStyle(palette.gray500)
                                Text(item).summaryBody(palette: palette)
                            }
                        }
                    }
                }
            }
            if !detail.entities.isEmpty {
                summary("方法与实体 · \(detail.entities.count)") {
                    FlowChips {
                        ForEach(detail.entities.prefix(18)) { entity in
                            Button {
                                readerStore.highlightEntities([entity.id])
                                if let first = entity.blockRefs.first { readerStore.scrollToBlock(first, centered: true) }
                            } label: {
                                Text(entity.name).font(.system(size: 11)).foregroundStyle(palette.accent)
                                    .lineLimit(2)
                            }.controlSize(.small).readerAction()
                                .help(entity.definitionZh.isEmpty ? entity.category : entity.definitionZh)
                        }
                    }
                }
            }
        }
        .textSelection(.enabled)
    }

    private func fact(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon).font(.system(size: 11)).foregroundStyle(palette.gray500)
            .lineLimit(1).padding(.horizontal, 10).padding(.vertical, 6)
            .background(Capsule(style: .continuous).fill(palette.insetSurface))
            .overlay(Capsule(style: .continuous).strokeBorder(palette.hairlineBorder, lineWidth: 0.5))
    }

    private func summary<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Divider().opacity(0.5)
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(palette.gray500)
            content()
        }
    }

    private var hasChemistrySummary: Bool {
        !chemOverview.molecules.isEmpty ||
        !chemOverview.reactions.isEmpty ||
        (chemOverview.recommendation != nil && chemOverview.recommendation?.decision != .notRecommended)
    }

    @ViewBuilder
    private var chemistryOverviewSection: some View {
        summary("化学信息概览") {
            VStack(alignment: .leading, spacing: 9) {
                FlowChips(spacing: 7) {
                    Button {
                        openChemistry(.molecules, document: chemOverview.molecules.first?.documentId ?? chemOverview.primaryDocumentId,
                                      item: chemOverview.molecules.first?.id)
                    } label: {
                        Label("\(chemOverview.molecules.count) 个识别分子", systemImage: "hexagon")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .controlSize(.small).readerAction()
                    Button {
                        openChemistry(.reactions, document: chemOverview.reactions.first?.documentId ?? chemOverview.primaryDocumentId,
                                      item: chemOverview.reactions.first?.id)
                    } label: {
                        Label("\(chemOverview.reactions.count) 条反应", systemImage: "flask")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .controlSize(.small).readerAction()
                }
                if !chemOverview.molecules.isEmpty {
                    FlowChips(spacing: 6) {
                        ForEach(chemOverview.molecules.prefix(12)) { mol in
                            Button {
                                openChemistry(.molecules, document: mol.documentId, item: mol.id)
                            } label: {
                                Text(mol.label)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(palette.accent)
                                    .lineLimit(1)
                            }
                            .controlSize(.small).readerAction()
                            .help(mol.tooltip.isEmpty ? mol.label : mol.tooltip)
                        }
                    }
                }
                if !chemOverview.reactions.isEmpty {
                    FlowChips(spacing: 6) {
                        ForEach(chemOverview.reactions.prefix(6)) { rxn in
                            Button {
                                openChemistry(.reactions, document: rxn.documentId, item: rxn.id)
                            } label: {
                                Text(rxn.label)
                                    .font(.system(size: 11))
                                    .foregroundStyle(palette.gray700)
                                    .lineLimit(1)
                            }
                            .controlSize(.small).readerAction()
                            .help(rxn.tooltip.isEmpty ? rxn.label : rxn.tooltip)
                        }
                    }
                }
                if chemOverview.molecules.isEmpty,
                   let rec = chemOverview.recommendation,
                   rec.decision != .notRecommended {
                    let pages = rec.suggestedPages.prefix(5).map { "P\($0 + 1)" }.joined(separator: ",")
                    let promptTitle = pages.isEmpty ? "AI 建议进行化学解析" : "AI 建议进行化学解析 · \(pages)"
                    Button {
                        openChemistry(.overview, document: chemOverview.primaryDocumentId, item: nil)
                    } label: {
                        Label(promptTitle, systemImage: "sparkles")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(palette.accent)
                    }
                    .controlSize(.small).readerAction()
                    .help("点击此处或主工具栏分子/反应按钮打开化学解析与任务")
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidInset(cornerRadius: CornerRadius.inset, tint: palette.accentFaint)
        }
    }

    private func openChemistry(_ tab: Router.Inspector, document: String?, item: String?) {
        if let onOpenChemistry {
            onOpenChemistry(tab, document, item)
        } else {
            router.inspector = Router.Destination(tab: tab, document: document, item: item)
        }
    }

    private func loadChemistryOverview(paperId: String) async {
        guard !paperId.isEmpty else { chemOverview = ChemistryOverview(); return }
        do {
            let sources = try await services.library.sourceDocuments(paperId: paperId)
            let revisions = try await services.library.chemistryRevisions(paperId: paperId)
            guard !Task.isCancelled else { return }

            let orderedSources = sources.sorted { ($0.role == .main ? 0 : 1) < ($1.role == .main ? 0 : 1) }
            let primary = orderedSources.first

            var molecules: [ChemistryOverview.MoleculeChip] = []
            var reactions: [ChemistryOverview.ReactionChip] = []

            for source in orderedSources {
                if let revision = revisions.first(where: { $0.documentId == source.id && $0.documentRevision == source.revision }) {
                    for mol in revision.molecules where mol.reviewState != .rejected {
                        let code = !mol.label.isEmpty
                            ? mol.label
                            : (mol.name?.value ?? mol.computedStructure?.formula ?? "分子")
                        let tooltip = [mol.name?.value, mol.role, mol.computedStructure?.formula]
                            .compactMap { $0 }
                            .filter { !$0.isEmpty }
                            .joined(separator: " · ")
                        molecules.append(.init(id: mol.id, documentId: source.id, label: code, tooltip: tooltip))
                    }
                }
                if let analysis = try? await services.library.reactionAnalysis(paperId: paperId, documentId: source.id),
                   analysis.documentRevision == source.revision {
                    for rxn in analysis.reactions where rxn.reviewState != .rejected {
                        let label = !rxn.reactionType.isEmpty ? rxn.reactionType : rxn.title
                        let tooltip = [rxn.title, rxn.yieldText]
                            .compactMap { $0 }
                            .filter { !$0.isEmpty }
                            .joined(separator: " · ")
                        reactions.append(.init(id: rxn.id, documentId: source.id, label: label, tooltip: tooltip))
                    }
                }
            }

            var rec: ChemistryRecommendation?
            if let primary {
                let candidate = try? await services.library.chemistryRecommendation(paperId: paperId, documentId: primary.id)
                if candidate?.documentRevision == primary.revision { rec = candidate }
            }

            guard !Task.isCancelled else { return }
            chemOverview = ChemistryOverview(
                molecules: molecules,
                reactions: reactions,
                primaryDocumentId: primary?.id,
                recommendation: rec
            )
        } catch {
            if !Task.isCancelled { chemOverview = ChemistryOverview() }
        }
    }
}

extension Text {
    func summaryBody(palette: Palette) -> some View {
        font(.system(size: 13)).lineSpacing(5).foregroundStyle(palette.gray700)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Wrap at each chip's intrinsic width so names do not break into tiny columns.
struct FlowChips<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content
    init(spacing: CGFloat = 6, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }
    var body: some View { WrappingChipsLayout(spacing: spacing) { content() } }
}

private struct WrappingChipsLayout: Layout {
    struct Cache {
        var idealSizes: [CGSize] = []
    }

    var spacing: CGFloat = 6

    func makeCache(subviews: Subviews) -> Cache {
        Cache(idealSizes: subviews.map { $0.sizeThatFits(.unspecified) })
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.idealSizes = subviews.map { $0.sizeThatFits(.unspecified) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        if cache.idealSizes.count != subviews.count {
            updateCache(&cache, subviews: subviews)
        }
        return arrange(subviews, width: proposal.width ?? .greatestFiniteMagnitude, cache: cache).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        if cache.idealSizes.count != subviews.count {
            updateCache(&cache, subviews: subviews)
        }
        let result = arrange(subviews, width: bounds.width, cache: cache)
        for (index, point) in result.positions.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y),
                                  anchor: .topLeading, proposal: ProposedViewSize(result.sizes[index]))
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat, cache: Cache) -> (size: CGSize, positions: [CGPoint], sizes: [CGSize]) {
        var positions: [CGPoint] = []
        var sizes: [CGSize] = []
        positions.reserveCapacity(subviews.count)
        sizes.reserveCapacity(subviews.count)
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, usedWidth: CGFloat = 0
        for (index, view) in subviews.enumerated() {
            let ideal = cache.idealSizes[index]
            let size = ideal.width <= width ? ideal : view.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0 && x + size.width > width {
                x = 0; y += rowHeight + spacing; rowHeight = 0
            }
            positions.append(CGPoint(x: x, y: y))
            sizes.append(size)
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: min(width, usedWidth), height: y + rowHeight), positions, sizes)
    }
}
