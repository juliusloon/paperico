import SwiftUI

struct RelationsPage: View {
    @Environment(\.palette) private var palette
    @Environment(\.containerWidth) private var containerWidth
    @Environment(AppServices.self) private var services
    @Environment(ProjectsStore.self) private var projects
    @Environment(SettingsStore.self) private var settings
    @Environment(ReaderStore.self) private var reader
    @Environment(Router.self) private var router
    @State private var papers: [PaperListItem] = []
    @State private var relations: [LiteratureRelation] = []
    @State private var projectId = ""
    @State private var kind = "all"
    @State private var mode = "graph"
    @State private var selectedPaperId: String?
    @State private var selectedRelationId: String?
    @State private var showRejected = false
    @State private var inferring = false
    @State private var error = ""
    @State private var notice = ""
    @State private var linkedExperiments: [LinkedExperiment] = []

    private struct LinkedExperiment: Identifiable {
        let paper: PaperListItem
        let record: PaperExperiment
        var id: String { paper.id + record.id }
    }
    private var visibleRelations: [LiteratureRelation] {
        relations.filter { (showRejected || $0.reviewState != .rejected) && (kind == "all" || $0.kind.rawValue == kind) }
    }
    private var names: [String: String] { Dictionary(uniqueKeysWithValues: papers.map { ($0.id, $0.displayTitle) }) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                statistics
                if !notice.isEmpty { Text(notice).font(.system(size: 12)).foregroundStyle(palette.gray600) }
                if !error.isEmpty { Text(error).font(.system(size: 12)).foregroundStyle(palette.danger).textSelection(.enabled) }
                if mode == "experiments" { experimentsList }
                else {
                    if mode == "graph" { graph.frame(height: containerWidth < 800 ? 460 : 500).liquidPanel() }
                    relationsList
                }
            }
            .padding(22).frame(maxWidth: 1280).frame(maxWidth: .infinity)
            .trafficLightTopPadding(6).padding(.bottom, 64)
        }
        .liquidScrollEdge()
        .overlay(alignment: .bottomLeading) { WorkspaceNav().padding(14) }
        .task { await projects.fetch(); await reload() }
        .task(id: projectId) { await reload() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("文献关系").font(PageTitleSpec.font)
                Spacer()
                ToolbarButton(title: "分析上下游", icon: "sparkles", busy: inferring, disabled: selectedPaperId == nil) {
                    Task { await inferRelations() }
                }
                ToolbarButton(title: "刷新", icon: "arrow.clockwise") { Task { await reload() } }
            }
            Toggle("显示已驳回联系", isOn: $showRejected).font(.system(size: 12)).toggleStyle(.checkbox)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { filters }
                VStack(alignment: .leading, spacing: 10) { filters }
            }
        }
    }

    @ViewBuilder private var filters: some View {
        PillPicker(selection: $projectId, options: [("", "全部文献集")] + projects.projects.map { ($0.id, $0.name) }, maxWidth: 220)
        SlidingChoice(selection: $mode, options: [("graph", "关系图"), ("list", "关系清单"), ("experiments", "实验库")])
            .frame(maxWidth: 310)
        PillPicker(selection: $kind, options: [("all", "所有联系")] + LiteratureRelation.Kind.allCases.map { ($0.rawValue, $0.label) }, maxWidth: 180)
    }

    private var statistics: some View {
        HStack(spacing: 24) {
            metric("篇文献", value: papers.count)
            metric("条联系", value: visibleRelations.count)
            metric("条实验", value: linkedExperiments.count)
            metric("条联系待核对", value: relations.filter { $0.reviewState == .unreviewed }.count)
            Spacer(minLength: 0)
        }.padding(18).liquidPanel()
    }

    private func metric(_ label: String, value: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(value)").font(.system(size: 24, weight: .medium)).monospacedDigit()
            Text(label).font(.system(size: 12)).foregroundStyle(palette.gray500)
        }
    }

    private var graph: some View {
        GeometryReader { geometry in
            let nodes = graphNodes
            let center = selectedPaperId ?? nodes.first?.id
            let points = positions(nodes: nodes, center: center, size: geometry.size)
            ZStack {
                Canvas { context, _ in
                    for edge in visibleRelations.prefix(200) {
                        guard let a = points[edge.fromPaperId], let b = points[edge.toPaperId] else { continue }
                        var path = Path(); path.move(to: a); path.addLine(to: b)
                        let selected = selectedRelationId == edge.id
                        context.stroke(path, with: .color(selected ? palette.accent : palette.gray400.opacity(0.5)),
                            style: StrokeStyle(lineWidth: selected ? 2.5 : 1.2, dash: edge.inferred ? [5, 4] : []))
                        if edge.kind == .upstream {
                            let direction = atan2(b.y - a.y, b.x - a.x)
                            let tip = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                            var arrow = Path(); arrow.move(to: CGPoint(x: tip.x - 10 * cos(direction - 0.4), y: tip.y - 10 * sin(direction - 0.4)))
                            arrow.addLine(to: tip); arrow.addLine(to: CGPoint(x: tip.x - 10 * cos(direction + 0.4), y: tip.y - 10 * sin(direction + 0.4)))
                            context.stroke(arrow, with: .color(palette.accent), lineWidth: 1.5)
                        }
                    }
                }.accessibilityHidden(true)
                ForEach(nodes) { paper in
                    if let point = points[paper.id] {
                        Button { selectedPaperId = paper.id } label: {
                            Text(paper.displayTitle).font(.system(size: paper.id == center ? 13 : 11, weight: .medium))
                                .lineLimit(3).multilineTextAlignment(.center)
                                .foregroundStyle(paper.id == center ? palette.accent : palette.gray800)
                                .padding(10).frame(width: paper.id == center ? 176 : 136, height: paper.id == center ? 84 : 70)
                                .liquidPanel(cornerRadius: 18)
                        }.buttonStyle(.plain).position(point)
                            .accessibilityLabel("文献节点 \(paper.displayTitle)")
                            .contextMenu { Button("打开论文") { router.go(.reader(paperId: paper.id)) } }
                    }
                }
                if nodes.isEmpty { Text("导入论文后查看文献联系").foregroundStyle(palette.gray500) }
            }
        }.padding(12)
    }

    private var graphNodes: [PaperListItem] {
        guard papers.count > 12, let selectedPaperId else { return Array(papers.prefix(12)) }
        let related = Set(visibleRelations.filter { $0.fromPaperId == selectedPaperId || $0.toPaperId == selectedPaperId }
            .flatMap { [$0.fromPaperId, $0.toPaperId] })
        let sorted = papers.sorted { ($0.id == selectedPaperId ? 0 : related.contains($0.id) ? 1 : 2, $0.displayTitle)
            < ($1.id == selectedPaperId ? 0 : related.contains($1.id) ? 1 : 2, $1.displayTitle) }
        return Array(sorted.prefix(12))
    }

    private func positions(nodes: [PaperListItem], center: String?, size: CGSize) -> [String: CGPoint] {
        let midpoint = CGPoint(x: size.width / 2, y: size.height / 2)
        var result: [String: CGPoint] = [:]
        let others = nodes.filter { $0.id != center }
        if let center { result[center] = midpoint }
        for (index, paper) in others.enumerated() {
            let angle = Double(index) * 2 * .pi / Double(max(1, others.count)) - .pi / 2
            result[paper.id] = CGPoint(x: midpoint.x + max(50, size.width / 2 - 84) * cos(angle),
                                      y: midpoint.y + max(50, size.height / 2 - 52) * sin(angle))
        }
        return result
    }

    private var relationsList: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            if let selectedPaperId, let paper = papers.first(where: { $0.id == selectedPaperId }) {
                HStack {
                    Text(paper.displayTitle).font(.system(size: 14, weight: .medium)).lineLimit(2)
                    Spacer()
                    Button("打开论文") { router.go(.reader(paperId: paper.id)) }
                }.padding(.bottom, 8)
            }
            if papers.count > 12 { Text("关系图聚焦12篇文献；完整结果见下方清单，可按文献集缩小范围。")
                .font(.system(size: 12)).foregroundStyle(palette.gray500) }
            if visibleRelations.isEmpty { Text("当前范围暂无已提取的联系，可选择论文分析上下游。")
                .font(.system(size: 13)).foregroundStyle(palette.gray500) }
            ForEach(visibleRelations) { edge in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(edge.kind.label).font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.accent)
                        if edge.inferred { Text("推断").font(.system(size: 11)).foregroundStyle(palette.gray500) }
                        Spacer()
                        ChemicalReviewBadge(state: edge.reviewState)
                    }
                    Text("\(names[edge.fromPaperId] ?? "来源") \(edge.kind == .upstream ? "→" : "↔") \(names[edge.toPaperId] ?? "目标")")
                        .font(.system(size: 13, weight: .medium)).lineLimit(3)
                    Text(edge.explanation).font(.system(size: 12)).foregroundStyle(palette.gray600).textSelection(.enabled)
                    HStack {
                        Button("来源证据") { openEvidence(paperId: edge.fromPaperId, blockIds: edge.fromBlockIds) }
                        Button("目标证据") { openEvidence(paperId: edge.toPaperId, blockIds: edge.toBlockIds) }
                        Spacer()
                        Button("未核对") { Task { await review(edge, state: .unreviewed) } }
                        Button("接受") { Task { await review(edge, state: .accepted) } }
                        Button("驳回") { Task { await review(edge, state: .rejected) } }
                    }.font(.system(size: 12))
                }.padding(14).liquidInset(cornerRadius: 16)
                    .onTapGesture { selectedRelationId = edge.id }
            }
        }
    }

    private var experimentsList: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            if linkedExperiments.isEmpty { Text("在阅读器的化学面板中整理实验后，可在这里跨论文查看。")
                .font(.system(size: 13)).foregroundStyle(palette.gray500) }
            ForEach(linkedExperiments) { item in
                VStack(alignment: .leading, spacing: 10) {
                    Text(item.record.title).font(.system(size: 16, weight: .medium))
                    HStack {
                        Text(item.record.kind == .computational ? "计算实验" : "化学实验").font(.system(size: 12)).foregroundStyle(palette.accent)
                        Spacer()
                        ChemicalReviewBadge(state: item.record.reviewState)
                    }
                    Text(item.record.description).font(.system(size: 13)).textSelection(.enabled)
                    ForEach(item.record.outcomes.sorted { $0.key < $1.key }, id: \.key) { key, value in
                        Text("\(key) · \(value)").font(.system(size: 12))
                    }
                    Button(item.paper.displayTitle) { openEvidence(paperId: item.paper.id, blockIds: item.record.blockIds) }
                        .font(.system(size: 12)).foregroundStyle(palette.accent)
                }.padding(18).liquidPanel()
            }
        }
    }

    private func reload() async {
        do {
            papers = await services.library.listPapers(projectId: projectId.isEmpty ? nil : projectId)
            relations = try await services.library.literatureRelations(projectId: projectId.isEmpty ? nil : projectId)
            if !papers.contains(where: { $0.id == selectedPaperId }) {
                selectedPaperId = papers.first { $0.id == reader.paper?.paper.id }?.id ?? papers.first?.id
            }
            var experiments: [LinkedExperiment] = []
            for paper in papers {
                for source in try await services.library.sourceDocuments(paperId: paper.id) {
                    if let analysis = try await services.library.experimentAnalysis(paperId: paper.id, documentId: source.id) {
                        experiments += analysis.experiments.filter { $0.reviewState != .rejected }.map { LinkedExperiment(paper: paper, record: $0) }
                    }
                }
            }
            linkedExperiments = experiments
        } catch { self.error = error.localizedDescription }
    }

    private func inferRelations() async {
        guard let selectedPaperId else { return }
        inferring = true; error = ""
        defer { inferring = false }
        do {
            let paper = try await services.library.paperDetail(id: selectedPaperId, markOpened: false)
            var candidates: [PaperDetail] = []
            for candidate in papers where candidate.id != selectedPaperId {
                candidates.append(try await services.library.paperDetail(id: candidate.id, markOpened: false))
            }
            let inferred = try await ChemistryAnalysis.relations(paper: paper, candidates: candidates,
                config: settings.llmConfig(for: .translation))
            let existing = try await services.library.literatureRelations()
            let reviewed = Set(existing.filter { $0.reviewState == .accepted || $0.reviewState == .rejected }.map(\.id))
            try await services.library.saveLiteratureRelations(inferred.filter { !reviewed.contains($0.id) })
            await reload()
            notice = inferred.isEmpty ? "本次未发现具有双向原文证据的上下游联系。" : "本次提取\(inferred.count)条上下游联系，请核对原文依据。"
        } catch { self.error = error.localizedDescription }
    }

    private func review(_ edge: LiteratureRelation, state: ChemicalReviewState) async {
        var updated = edge; updated.reviewState = state
        do { try await services.library.saveLiteratureRelations([updated]); await reload() }
        catch { self.error = error.localizedDescription }
    }

    private func openEvidence(paperId: String, blockIds: [String]) {
        if let id = blockIds.first {
            router.pendingCitationSource = ChatSourceRef(token: id, kind: .block, paperId: paperId, blockId: id)
        }
        router.go(.reader(paperId: paperId))
    }
}
