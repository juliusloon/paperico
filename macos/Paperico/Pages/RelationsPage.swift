import SwiftUI

/// One focus paper, one node for each neighbour. The paths encode adjacency,
/// while the node lists every reason, including direction and review status.
struct RelationsPage: View {
    @Environment(\.palette) private var palette
    @Environment(\.containerWidth) private var containerWidth
    @Environment(AppServices.self) private var services
    @Environment(ProjectsStore.self) private var projects
    @Environment(PapersStore.self) private var store
    @Environment(SettingsStore.self) private var settings
    @Environment(Router.self) private var router
    @State private var papers: [PaperListItem] = []
    @State private var relations: [LiteratureRelation] = []
    @State private var showRejected = false
    @State private var inferring = false
    @State private var loading = true
    @State private var error = ""
    @State private var notice = ""
    @State private var linkedExperiments: [LinkedExperiment] = []
    private var comparison: [String] { router.comparison }
    @State private var reloadID = UUID()
    @State private var expandedID: String?
    @State private var experimentKind = "all"
    private var projectId: String? { store.filter.projectId }
    private var selectedPaperId: String? { router.relationFocus }
    private var mode: String { isExperiment ? "experiments" : router.relationMode }
    private var isExperiment: Bool { router.page == .experiments }
    private var narrow: Bool { containerWidth < 860 }
    private var query: String { (isExperiment ? router.experimentSearch : router.relationSearch).trimmingCharacters(in: .whitespacesAndNewlines) }
    private var focal: PaperListItem? { papers.first { $0.id == selectedPaperId } }

    private struct LinkedExperiment: Identifiable {
        let paper: PaperListItem
        let source: SourceDocument
        let record: PaperExperiment
        var id: String { paper.id + "/" + source.id + "/" + record.id }
    }

    private var visibleRelations: [LiteratureRelation] {
        relations.filter { (showRejected || $0.reviewState != .rejected) &&
            (router.relationKind == "all" || $0.kind.rawValue == router.relationKind) }
    }
    private var names: [String: String] { Dictionary(uniqueKeysWithValues: papers.map { ($0.id, $0.displayTitle) }) }
    private var filteredRelations: [LiteratureRelation] {
        let titles = names
        return visibleRelations.filter { edge in
            query.isEmpty || [edge.explanation, titles[edge.fromPaperId] ?? "", titles[edge.toPaperId] ?? ""]
                .contains { $0.localizedStandardContains(query) }
        }
    }
    private var filteredExperiments: [LinkedExperiment] {
        linkedExperiments.filter { item in
            (experimentKind == "all" || experimentKind == item.record.kind.rawValue) &&
            (query.isEmpty || item.paper.displayTitle.localizedStandardContains(query) ||
             ReadingIndex.fields(item.record).localizedStandardContains(query))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if !isExperiment || !router.comparing { filters }
            if isExperiment && !comparison.isEmpty {
                HStack {
                    Button(router.comparing ? "返回实验列表" : "查看对比 · \(comparison.count)/2") { router.comparing.toggle() }
                        .buttonStyle(.borderedProminent)
                    if !router.comparing && comparison.count == 1 {
                        Text("再选一条即可并排对照").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("清空对比") { router.comparison = []; router.comparing = false }.buttonStyle(.link)
                }
            }
            if !notice.isEmpty { Text(notice).font(.callout).foregroundStyle(.secondary) }
            if !error.isEmpty { Text(error).font(.callout).foregroundStyle(palette.danger).textSelection(.enabled) }
            if loading {
                ProgressView("正在整理文献…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if mode == "graph" {
                graph
            } else {
                ScrollView {
                    if isExperiment { experimentsList }
                    else { relationsList }
                }.id(mode + String(router.comparing))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, narrow ? 6 : 16)
        .task(id: projectId) {
            loading = true
            notice = ""; expandedID = nil
            await reload()
        }
        .onChange(of: mode) { _, _ in router.relationSearch = ""; expandedID = nil; notice = "" }
    }

    private var header: some View {
        @Bindable var state = router
        return HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text((isExperiment ? "实验库" : "文献关系") + " · " + (projects.projects.first { $0.id == projectId }?.name ?? "全部论文"))
                    .font(.system(size: 21, weight: .bold)).lineLimit(1)
                Text("\(papers.count) 篇文献  ·  \(visibleRelations.count) 条联系  ·  \(linkedExperiments.count) 条实验")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if !isExperiment {
                Picker("浏览方式", selection: $state.relationMode) {
                    Text("关系图").tag("graph")
                    Text("清单").tag("list")
                }.pickerStyle(.segmented).labelsHidden().frame(width: 130)
            }
            Menu {
                Button("刷新") { Task { await reload() } }
                if !isExperiment { Toggle("显示已驳回联系", isOn: $showRejected) }
            } label: { Image(systemName: "ellipsis.circle").font(.title2) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
    }

    private var filters: some View {
        @Bindable var state = router
        return HStack(spacing: 10) {
            ResearchSearch(text: isExperiment ? $state.experimentSearch : $state.relationSearch, prompt: isExperiment ? "搜索论文、实验条件或结果" : "搜索论文或关联依据")
            if isExperiment {
                Picker("实验类型", selection: $experimentKind) {
                    Text("全部实验").tag("all")
                    Text("计算实验").tag("computational")
                    Text("化学实验").tag("chemical")
                }.labelsHidden().frame(width: 116)
            } else {
                Picker("关系类型", selection: $state.relationKind) {
                    Text("所有联系").tag("all")
                    ForEach(LiteratureRelation.Kind.allCases, id: \.self) { kind in Text(kind.label).tag(kind.rawValue) }
                }.labelsHidden().frame(width: 120)
            }
        }
    }

    @ViewBuilder private var graph: some View {
        let edges = filteredRelations
        let peers = Dictionary(grouping: edges.compactMap { edge -> (String, LiteratureRelation)? in
            guard let id = edge.counterpart(of: selectedPaperId ?? "") else { return nil }
            return (id, edge)
        }, by: \.0).mapValues { $0.map(\.1) }
        let neighbours = papers.filter { peers[$0.id] != nil }
            .sorted { (peers[$0.id]?.count ?? 0) > (peers[$1.id]?.count ?? 0) }
        let counts = Dictionary(grouping: visibleRelations.flatMap { [$0.fromPaperId, $0.toPaperId] }, by: { $0 }).mapValues(\.count)
        if let focal {
            HStack {
                Menu {
                    ForEach(papers) { paper in
                        Button("\(counts[paper.id] ?? 0)  ·  \(paper.displayTitle)") { focus(paper.id) }
                    }
                } label: { Label("切换中心文献", systemImage: "scope") }.fixedSize()
                Text("关联 \(neighbours.count) 篇").foregroundStyle(.secondary)
                Spacer()
                if inferring { ProgressView().controlSize(.small) }
                Button("分析上下游", systemImage: "sparkles") { Task { await inferRelations() } }
                    .disabled(inferring || papers.count < 2).help("使用当前模型分析此文与同一文献集的联系")
            }
            if !query.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(papers.filter { $0.displayTitle.localizedStandardContains(query) || $0.titleZh.localizedStandardContains(query) }) { match in
                            Button { focus(match.id) } label: { Text(match.displayTitle).lineLimit(1).frame(maxWidth: 220) }
                        }
                    }
                }.fixedSize(horizontal: false, vertical: true)
            }
            GeometryReader { geo in
                let stacked = geo.size.width < 610
                let layout = stacked ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 0))
                layout {
                    focusCard(focal, stacked: stacked)
                        .frame(width: stacked ? nil : min(245, geo.size.width * 0.32))
                        .anchorPreference(key: GraphAnchors.self, value: .bounds) { [focal.id: $0] }
                    if neighbours.isEmpty {
                        ContentUnavailableView("暂时没有匹配的联系", systemImage: "point.3.connected.trianglepath.dotted",
                            description: Text("切换中心文献、调整筛选条件，或用模型分析上下游。"))
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(neighbours) { paper in
                                    peerCard(paper, edges: peers[paper.id] ?? [])
                                        .anchorPreference(key: GraphAnchors.self, value: .bounds) { [paper.id: $0] }
                                        .padding(.leading, stacked ? 0 : 58)
                                        .padding(.vertical, 6)
                                }
                            }.padding(.trailing, 5).frame(minHeight: stacked ? 0 : geo.size.height)
                        }.id(focal.id)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlayPreferenceValue(GraphAnchors.self) { anchors in
                    if !stacked, let origin = anchors[focal.id] {
                        let source = geo[origin]
                        let endpoints = anchors.filter { $0.key != focal.id }.map { geo[$0.value] }
                        Branches(source: source, endpoints: endpoints, color: palette.accent)
                            .allowsHitTesting(false).clipped()
                    }
                }
            }
        } else { ContentUnavailableView("文献集为空", systemImage: "books.vertical") }
    }

    private func focus(_ id: String) {
        router.relationFocus = id
        router.relationSearch = ""
        expandedID = nil; notice = ""
    }

    private func focusCard(_ paper: PaperListItem, stacked: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !stacked { PaperCover(id: paper.id, width: 84) }
            Text("中心文献").font(.caption.bold()).foregroundStyle(palette.accent)
            Text(paper.displayTitle).font(.system(size: stacked ? 14 : 16, weight: .semibold, design: .serif))
                .lineLimit(stacked ? 2 : 6).help(paper.displayTitle)
            if !stacked && !paper.byline.isEmpty { Text(paper.byline).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            Button("打开论文", systemImage: "book") { router.go(.reader(paperId: paper.id)) }.buttonStyle(.link)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(palette.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 17))
            .overlay(RoundedRectangle(cornerRadius: 17).stroke(palette.accent.opacity(0.28)))
    }

    private func peerCard(_ paper: PaperListItem, edges: [LiteratureRelation]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Button { router.go(.reader(paperId: paper.id)) } label: {
                    Text(paper.displayTitle).font(.system(size: 14, weight: .semibold)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain).help(paper.displayTitle)
                Button { focus(paper.id) } label: { Image(systemName: "scope") }.help("以此文为中心")
            }
            ForEach(edges) { edge in
                Button { expandedID = edge.id == expandedID ? nil : edge.id } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(edge.kind == .upstream ? (edge.fromPaperId == selectedPaperId ? "下游 →" : "← 上游") : edge.kind.label)
                            .foregroundStyle(edge.kind == .upstream ? Color.purple : palette.accent).fontWeight(.medium)
                        Text(edge.explanation).foregroundStyle(.secondary).lineLimit(expandedID == edge.id ? nil : 2)
                        Spacer(minLength: 0)
                        Text(edge.reviewState.label).font(.caption).foregroundStyle(.secondary)
                        Image(systemName: expandedID == edge.id ? "chevron.up" : "chevron.down").font(.caption)
                    }.font(.system(size: 12)).contentShape(Rectangle())
                }.buttonStyle(.plain)
                if expandedID == edge.id { edgeTools(edge) }
            }
        }.padding(15).background(palette.gray0.opacity(0.74), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.quaternary))
    }

    private func edgeTools(_ edge: LiteratureRelation) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if edge.inferred { Text("模型推断，请对照两篇论文核实。").font(.caption).foregroundStyle(.secondary) }
            HStack {
                endpoint(edge.fromPaperId, edge.fromBlockIds, first: true)
                endpoint(edge.toPaperId, edge.toBlockIds, first: false)
                Spacer()
                Menu(edge.reviewState.label) {
                    ForEach([ChemicalReviewState.unreviewed, .accepted, .rejected], id: \.self) { state in
                        Button(state.label) { Task { await review(edge, state: state) } }
                    }
                }.fixedSize()
            }.controlSize(.small)
        }
    }

    private func endpoint(_ id: String, _ blocks: [String], first: Bool) -> some View {
        let label = mode == "graph" ? (selectedPaperId == id ? "中心" : "关联") : (first ? "文献 A" : "文献 B")
        return Button(label + (blocks.isEmpty ? "论文" : "证据")) { openEvidence(paperId: id, blockIds: blocks) }
            .help(names[id] ?? "")
    }

    private var relationsList: some View {
        let edges = filteredRelations
        let titles = names
        return LazyVStack(alignment: .leading, spacing: 10) {
            Text("\(edges.count) 条联系  ·  \(edges.filter { $0.reviewState == .unreviewed }.count) 条待核对").foregroundStyle(.secondary)
            ForEach(edges) { edge in
                VStack(alignment: .leading, spacing: 9) {
                    Text(edge.kind.label).font(.headline).foregroundStyle(palette.accent)
                    Text("A    " + (titles[edge.fromPaperId] ?? "")).fontWeight(.medium)
                    Text("B    " + (titles[edge.toPaperId] ?? "")).fontWeight(.medium)
                    Text((edge.kind == .upstream ? "A → B    " : "") + edge.explanation).foregroundStyle(.secondary).textSelection(.enabled)
                    edgeTools(edge)
                }.padding(.vertical, 8)
                Divider()
            }
        }.padding(.horizontal, 5)
    }

    private var experimentsList: some View {
        let items = filteredExperiments
        let selections = comparison.compactMap { id in linkedExperiments.first { $0.id == id } }
        return LazyVStack(alignment: .leading, spacing: 12) {
            if router.comparing && !selections.isEmpty {
                comparisonTable(selections)
            } else {
                Text("\(items.count) 条实验").foregroundStyle(.secondary)
                if items.isEmpty { Text("没有匹配的实验。可在阅读器中整理实验，或调整搜索条件。").foregroundStyle(.secondary) }
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text(item.record.kind == .computational ? "计算实验" : "化学实验").font(.caption).foregroundStyle(palette.accent)
                            ChemicalReviewBadge(state: item.record.reviewState)
                            Spacer()
                            Button(comparison.contains(item.id) ? "移除" : "对比") {
                                if comparison.contains(item.id) { router.comparison.removeAll { $0 == item.id } }
                                else { router.comparison.append(item.id) }
                            }.disabled(comparison.count >= 2 && !comparison.contains(item.id)).controlSize(.small)
                        }
                        Button { openRecord(item) } label: {
                            Text(item.record.title).font(.system(size: 15, weight: .semibold)).multilineTextAlignment(.leading)
                        }.buttonStyle(.plain)
                        Text(item.record.description).lineLimit(2).foregroundStyle(.secondary)
                        Button(item.paper.displayTitle) { openRecord(item) }.buttonStyle(.link).lineLimit(1).font(.caption)
                    }.padding(.vertical, 5)
                    Divider()
                }
            }
        }.padding(.horizontal, 6)
    }

    /// Only align exact field names. No unit conversion or semantic equivalence
    /// is assumed across records, and absent fields must never look like zeros.
    private func comparisonTable(_ items: [LinkedExperiment]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                if !narrow { Color.clear.frame(width: 100, height: 1) }
                ForEach(Array(items.enumerated()), id: \.element.id) { offset, item in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(offset == 0 ? "A" : "B").font(.headline).foregroundStyle(palette.accent)
                            ChemicalReviewBadge(state: item.record.reviewState)
                        }
                        Text(item.record.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                        Text(item.paper.displayTitle).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                        Button("核对原文", systemImage: "book") { openRecord(item) }.controlSize(.small)
                    }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
                }
            }
            comparisonSection("实验结果", values: items.map { $0.record.outcomes })
            comparisonSection("实验条件", values: items.map { $0.record.conditions })
            comparisonSection("实验说明", values: items.map { ["原始整理": $0.record.description] })
        }.padding(.bottom, 12)
    }

    private func comparisonSection(_ title: String, values: [[String: String]]) -> some View {
        let keys = Set(values.flatMap { $0.keys }).sorted()
        return VStack(alignment: .leading, spacing: 10) {
            if !keys.isEmpty {
                Text(title).font(.headline).padding(.top, 6)
                ForEach(keys, id: \.self) { key in
                    Divider()
                    if narrow { Text(key).font(.caption.weight(.medium)).foregroundStyle(.secondary) }
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        if !narrow { Text(key).foregroundStyle(.secondary).frame(width: 100, alignment: .leading) }
                        ForEach(values.indices, id: \.self) { index in
                            Text(values[index][key] ?? "未提供").monospacedDigit().lineSpacing(3)
                                .foregroundStyle(values[index][key] == nil ? palette.gray500 : palette.gray800)
                                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.font(.system(size: 13)).textSelection(.enabled)
                }
            }
        }
    }

    private func openRecord(_ item: LinkedExperiment) {
        if item.source.role == .main, let id = item.record.blockIds.first {
            router.pendingCitationSource = ChatSourceRef(token: id, kind: .block, paperId: item.paper.id, blockId: id)
        }
        router.openPaper(item.paper.id, in: .experiments, document: item.source.id, item: item.record.id)
    }

    private func reload() async {
        let token = UUID()
        reloadID = token
        let scope = projectId
        error = ""
        defer { if token == reloadID { loading = false } }
        do {
            let list = await services.library.listPapers(projectId: scope)
            let edges = try await services.library.literatureRelations(projectId: scope)
            var experiments: [LinkedExperiment] = []
            for paper in list {
                try Task.checkCancellation()
                let root = services.library.layout.paperDir(paper.id).appendingPathComponent("chem/experiments")
                guard FileManager.default.fileExists(atPath: root.path) else { continue }
                for source in try await services.library.sourceDocuments(paperId: paper.id) {
                    if let analysis = try await services.library.experimentAnalysis(paperId: paper.id, documentId: source.id),
                       analysis.documentRevision == source.revision {
                        experiments += analysis.experiments.filter { $0.reviewState != .rejected }
                            .map { LinkedExperiment(paper: paper, source: source, record: $0) }
                    }
                }
            }
            guard token == reloadID, scope == projectId, !Task.isCancelled else { return }
            papers = list; relations = edges; linkedExperiments = experiments
            let ids = Set(experiments.map(\.id))
            router.comparison = comparison.filter { ids.contains($0) }
            if comparison.isEmpty { router.comparing = false }
            if !list.contains(where: { $0.id == selectedPaperId }) {
                let counts = Dictionary(grouping: visibleRelations.flatMap { [$0.fromPaperId, $0.toPaperId] }, by: { $0 })
                router.relationFocus = list.max { (counts[$0.id]?.count ?? 0) < (counts[$1.id]?.count ?? 0) }?.id
            }
        } catch is CancellationError {} catch { if token == reloadID { self.error = error.localizedDescription } }
    }

    private func inferRelations() async {
        guard let selectedPaperId else { return }
        let selectedPapers = papers
        let scope = projectId
        inferring = true; error = ""
        defer { inferring = false }
        do {
            let paper = try await services.library.paperDetail(id: selectedPaperId, markOpened: false)
            var candidates: [PaperDetail] = []
            for candidate in selectedPapers where candidate.id != selectedPaperId {
                candidates.append(try await services.library.paperDetail(id: candidate.id, markOpened: false))
            }
            let inferred = try await ChemistryAnalysis.relations(paper: paper, candidates: candidates,
                config: settings.llmConfig(for: .translation))
            let existing = try await services.library.literatureRelations(projectId: scope)
            let reviewed = Set(existing.filter { $0.reviewState == .accepted || $0.reviewState == .rejected }.map(\.id))
            try await services.library.saveLiteratureRelations(inferred.filter { !reviewed.contains($0.id) })
            guard scope == projectId else { return }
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

private struct GraphAnchors: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct Branches: View {
    let source: CGRect
    let endpoints: [CGRect]
    let color: Color
    var body: some View {
        Canvas { context, size in
            for rect in endpoints where rect.maxY > 0 && rect.minY < size.height {
                var path = Path()
                let end = CGPoint(x: rect.minX, y: rect.midY)
                path.move(to: CGPoint(x: source.maxX, y: source.midY))
                path.addCurve(to: end, control1: CGPoint(x: source.maxX + 38, y: source.midY),
                              control2: CGPoint(x: rect.minX - 38, y: rect.midY))
                context.stroke(path, with: .color(color.opacity(0.42)), lineWidth: 1.4)
                context.fill(Path(ellipseIn: CGRect(x: end.x - 3, y: end.y - 3, width: 6, height: 6)), with: .color(color))
            }
        }.accessibilityHidden(true)
    }
}
