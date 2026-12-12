import SwiftUI
import Charts
import UniformTypeIdentifiers

/// Shared collection scope for recent reading, papers and evidence exploration.
struct LibraryPage: View {
    @Environment(\.palette) private var palette
    @Environment(\.containerWidth) private var containerWidth
    @Environment(ProjectsStore.self) private var projectsStore
    @Environment(PapersStore.self) private var papersStore
    @Environment(AppServices.self) private var services
    @Environment(Router.self) private var router

    @State private var showNewProject = false
    @State private var projectSidebarCollapsed = false
    @State private var temporarilyExpanded = false
    @State private var newProjectName = ""
    @State private var index: [String: ReadingIndex] = [:]
    @State private var indexing = false
    private var home: Bool { router.page == .home }
    private var exploring: Bool { router.page == .relations || router.page == .experiments }
    private var compactContent: Bool { containerWidth < 850 }
    private var projectName: String {
        projectsStore.projects.first { $0.id == papersStore.filter.projectId }?.name ?? "全部论文"
    }
    @State private var showUpload = false
    @State private var showZoteroImport = false
    @State private var uploading = false
    @State private var uploadError = ""
    @State private var selectionMode = false
    @State private var selectedIds: Set<String> = []

    @State private var targetProjectId = ""
    @State private var newCollectionKind = LiteratureCollectionKind.project.rawValue
    @State private var newCollectionParentId = ""
    @State private var moving = false
    @State private var deleting = false
    @State private var actionError = ""
    @State private var renamingProjectId: String?
    @State private var renamingProjectName = ""
    @State private var paperPendingDelete: PaperListItem?
    @State private var projectPendingDelete: ProjectGroup?
    @State private var showBatchDeleteConfirm = false
    @State private var showFileImporter = false
    @State private var editingMetadata: PaperListItem?
    @State private var metadataFeedback = ""
    @State private var recognizingMetadata = false
    @State private var showMetadataFeedback = false
    @State private var dropTarget: String?

    private var isCompact: Bool { containerWidth < LayoutBreakpoint.workspace }
    private var sidebarCollapsed: Bool { isCompact ? !temporarilyExpanded : projectSidebarCollapsed }

    // MARK: derived data

    private var visiblePapers: [PaperListItem] {
        let statusFilter = router.libraryStatus
        let sortMode = home ? "opened" : router.librarySort
        var list = statusFilter == "all" ? papersStore.papers : papersStore.papers.filter { $0.status == statusFilter }
        let query = router.librarySearch
        if !router.libraryDomain.isEmpty { list = list.filter { $0.domainTags.contains(router.libraryDomain) } }
        if !query.isEmpty { list = list.filter { (index[$0.id] ?? ReadingIndex()).matches($0, query: query) } }
        list.sort { a, b in
            switch sortMode {
            case "opened":
                if (a.id == router.lastPaperId) != (b.id == router.lastPaperId) { return a.id == router.lastPaperId }
                return (a.lastOpenedAt ?? "", a.createdAt) > (b.lastOpenedAt ?? "", b.createdAt)
            case "title": return a.displayTitle.localizedCaseInsensitiveCompare(b.displayTitle) == .orderedAscending
            case "year": return (b.year ?? 0) < (a.year ?? 0)
            case "status": return statusLabel(a).compare(statusLabel(b)) == .orderedAscending
            default: return b.createdAt > a.createdAt
            }
        }
        return list
    }

    private func statusLabel(_ paper: PaperListItem) -> String {
        paper.statusEnum.label == "未知" ? paper.status : paper.statusEnum.label
    }

    private var hasActivePapers: Bool {
        papersStore.papers.contains { $0.statusEnum.isActive || services.pipeline.isProcessing($0.id) }
    }

    private var pipelineReady: Bool {
        services.pipeline.isConfigured
    }

    private var totalProjectPapers: Int {
        projectsStore.totalPaperCount
    }

    // MARK: body

    var body: some View {
        WorkspaceSplitLayout(compact: isCompact, collapsed: projectSidebarCollapsed, temporarilyExpanded: $temporarilyExpanded) {
            sidebar
        } content: {
            mainColumn
        }
        .task { await projectsStore.fetch(); await papersStore.fetch(); await pollLoop() }
        .task(id: IndexRequest(ids: papersStore.papers.map { $0.id + $0.status }, version: services.chemistry.changeVersion)) {
            indexing = true
            var entries: [String: ReadingIndex] = [:]
            for paper in papersStore.papers {
                if Task.isCancelled { return }
                do { entries[paper.id] = try await services.library.readingIndex(paper.id) }
                catch { actionError = "部分化学或方法数据无法加载，\(error.localizedDescription)" }
            }
            if !Task.isCancelled { index = entries; indexing = false }
        }
        .onChange(of: router.page) { _, _ in clearSelection(); temporarilyExpanded = false }
        .onChange(of: router.librarySearch) { _, _ in clearSelection() }
        .onChange(of: router.libraryStatus) { _, _ in clearSelection() }
        .sheet(item: $editingMetadata) { paper in
            MetadataEditorSheet(paper: paper) { metadata in
                try await papersStore.editMetadata(id: paper.id, metadata: metadata)
            }
        }
        .sheet(isPresented: $showUpload) { uploadSheet.presentationDetents([.medium]) }
        .sheet(isPresented: $showZoteroImport) { ZoteroImportSheet() }
        .alert("识别元数据", isPresented: $showMetadataFeedback) {
            Button("确定", role: .cancel) {}
        } message: { Text(metadataFeedback) }
        .alert("删除论文", isPresented: .init(get: { paperPendingDelete != nil }, set: { if !$0 { paperPendingDelete = nil } })) {
            Button("取消", role: .cancel) { paperPendingDelete = nil }
            Button("删除", role: .destructive) { if let paper = paperPendingDelete { Task { await deletePaper(paper) } } }
        } message: {
            Text("论文将移入回收站，PDF、解析结果、对话与笔记均可恢复。")
        }
        .alert("删除项目", isPresented: .init(get: { projectPendingDelete != nil }, set: { if !$0 { projectPendingDelete = nil } })) {
            Button("取消", role: .cancel) { projectPendingDelete = nil }
            Button("删除", role: .destructive) { if let project = projectPendingDelete { Task { await deleteProject(project) } } }
        } message: {
            Text(projectPendingDelete.map { "确定删除项目「\($0.name)」?项目内的论文不会被删除，只会移出该分组。" } ?? "")
        }
        .alert("批量删除", isPresented: $showBatchDeleteConfirm) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { Task { await batchDelete() } }
        } message: {
            Text("确定删除选中的 \(selectedIds.count) 篇论文？论文及对应的数据会保留在回收站中。")
        }
    }

    // MARK: polling (4s while any paper is processing)

    private func pollLoop() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if Task.isCancelled { return }
            if hasActivePapers {
                await papersStore.fetch()
            }
        }
    }

    // MARK: sidebar

    private struct IndexRequest: Equatable { let ids: [String]; let version: Int }
    private var domains: [(String, Int)] {
        let tags = papersStore.papers.flatMap { Set($0.domainTags) }
        return Dictionary(grouping: tags, by: { $0 }).map { ($0.key, $0.value.count) }
            .sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }
    }

    private func selectDomain(_ tag: String) {
        clearSelection()
        router.libraryDomain = router.libraryDomain == tag ? "" : tag
        router.comparing = false
        temporarilyExpanded = false
    }

    private var domainList: some View {
        DomainDistribution(domains: domains, selection: router.libraryDomain, select: selectDomain)
            .padding(.horizontal, 10).padding(.bottom, 12)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack {
                if !sidebarCollapsed {
                    Text("文献集")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.gray800)
                        .transition(.identity)
                }
                Spacer(minLength: 0)
                HStack(spacing: 2) {
                    if !sidebarCollapsed {
                        RoundIconButton(systemName: Ic.plus, size: 30, title: "新建项目") {
                            withAnimation(.easeInOut(duration: 0.15)) { showNewProject = true }
                        }
                        .tint(palette.accent)
                        .transition(.identity)
                    }
                    RoundIconButton(
                        systemName: Ic.panelLeft,
                        size: 30,
                        title: sidebarCollapsed ? "展开项目分组" : "收起项目分组",
                        animatesSymbolChange: false
                    ) {
                        if isCompact {
                            temporarilyExpanded.toggle()
                        } else {
                            withAnimation(.easeInOut(duration: 0.18)) { projectSidebarCollapsed.toggle() }
                            if projectSidebarCollapsed { showNewProject = false }
                        }
                    }
                }
            }
            .padding(.horizontal, sidebarCollapsed ? 11 : 15)
            .frame(minHeight: 50)

            if !sidebarCollapsed && showNewProject {
                newProjectForm
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
                    .transition(.identity)
            }

            if !sidebarCollapsed {
                ScrollView {
                    VStack(spacing: 2) {
                        allPapersRow
                        ForEach(projectsStore.projects) { project in
                            projectRow(project).padding(.leading, project.parentId == nil ? 0 : 14)
                                .help(project.kind.label + " · " + project.name)
                        }
                        if !domains.isEmpty { Divider().padding(9); domainList }
                    }
                    .padding(8)
                }
                .transition(.identity)
            }
        }
        .clipped()
        .liquidPanel(elevated: true)
    }

    private var newProjectForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            SlidingChoice(selection: $newCollectionKind,
                options: LiteratureCollectionKind.allCases.map { ($0.rawValue, $0.label) })
            PillPicker(selection: $newCollectionParentId,
                options: [("", "根级文献集")] + projectsStore.projects.map { ($0.id, $0.name) }, maxWidth: .infinity)
            WorkspaceGroupEditor(name: $newProjectName, creating: true,
                onSave: { Task { await createProject() } },
                onCancel: { showNewProject = false; newProjectName = "" })
        }
    }

    private var allPapersRow: some View {
        WorkspaceGroupRow(name: "全部论文", count: papersStore.filter.projectId == nil ? papersStore.papers.count : totalProjectPapers,
            active: papersStore.filter.projectId == nil, onSelect: { filterByProject(nil) })
    }

    private func projectRow(_ project: ProjectGroup) -> some View {
        Group {
            if renamingProjectId == project.id {
                WorkspaceGroupEditor(name: $renamingProjectName,
                    onSave: { Task { await confirmRenameProject() } }, onCancel: cancelRenameProject)
            } else {
                WorkspaceGroupRow(name: project.name, count: project.paperCount,
                    active: papersStore.filter.projectId == project.id,
                    color: project.colorTag.isEmpty ? palette.accent : (Color(hex: project.colorTag) ?? palette.accent),
                    targeted: dropTarget == project.id, onSelect: { filterByProject(project.id) },
                    onRename: { renamingProjectId = project.id; renamingProjectName = project.name },
                    onDelete: { projectPendingDelete = project })
                #if os(macOS)
                .onDrop(of: [WorkspaceDragKind.papers.type], delegate: WorkspaceGroupDropDelegate(kind: .papers, target: $dropTarget, groupId: project.id) { ids in
                    Task { await move(ids: ids, projectId: project.id) }
                })
                #endif
            }
        }
    }

    // MARK: main column

    private var mainColumn: some View {
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text(home ? "最近阅读" : projectName).font(.system(size: 23, weight: .bold)).lineLimit(1)
                if home && papersStore.filter.projectId != nil { Text(projectName).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                if !home && !compactContent { libraryModes }
                Button("导入 PDF", systemImage: "plus") { openUpload() }.keyboardShortcut("o").buttonStyle(.borderedProminent)
                Menu {
                    Button("从 Zotero 导入") { showZoteroImport = true }
                    if !exploring { Button("批量选择") { selectionMode = true } }
                    Divider()
                    Button("处理任务") { router.libraryManagement = .tasks }
                    Button("回收站") { router.libraryManagement = .trash }
                    Button("未引用文件") { router.libraryManagement = .files }
                } label: { Image(systemName: "ellipsis.circle").font(.title2) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("导入与管理")
            }
            if !home && compactContent { libraryModes.frame(maxWidth: .infinity, alignment: .leading) }
            if exploring {
                RelationsPage(domains: domains.map(\.0))
            } else {
                paperList
            }
        }.padding(.horizontal, compactContent ? 8 : 18).trafficLightTopPadding(4)
    }

    private var libraryModes: some View {
        Picker("论文库视图", selection: Binding(get: { router.page }, set: { router.go($0) })) {
            Text("论文").tag(Router.Page.library)
            Text("文献关系").tag(Router.Page.relations)
            Text("实验库").tag(Router.Page.experiments)
        }.labelsHidden().pickerStyle(.segmented).frame(width: 238)
    }

    @ViewBuilder private var paperList: some View {
        @Bindable var state = router
        HStack {
            ResearchSearch(text: $state.librarySearch, prompt: compactContent ? "搜索文献、分子或实验" : "搜索标题、作者、DOI、方法、分子或实验")
            libraryPickers
            if indexing { ProgressView().controlSize(.small) }
        }
        if selectionMode || !selectedIds.isEmpty {
            ScrollView(.horizontal) { selectionBar.fixedSize(horizontal: true, vertical: false) }
        }
        HStack {
            Text("\(visiblePapers.count) 篇").monospacedDigit()
            if router.libraryStatus != "all" { Button("清除状态筛选") { router.libraryStatus = "all" }.buttonStyle(.link) }
            if !router.libraryDomain.isEmpty {
                Button(router.libraryDomain, systemImage: "xmark.circle.fill") { router.libraryDomain = ""; clearSelection() }
                    .buttonStyle(.link)
            }
            Spacer()
            if !selectionMode { Button("多选") { selectionMode = true }.buttonStyle(.link) }
        }.foregroundStyle(.secondary).font(.subheadline)
        contentArea
            .scrollPosition(id: home ? $state.recentPosition : $state.libraryPosition, anchor: .top)
    }

    private var libraryPickers: some View {
        @Bindable var state = router
        return HStack(spacing: 6) {
            PillIconMenu(title: "筛选论文状态", icon: Ic.listFilter, selection: $state.libraryStatus, options: [
                ("all", "全部状态"),
                ("uploaded", "待解析"),
                ("ready", "已就绪"),
                ("parsed", "已解析"),
                ("normalizing", "清洗中"),
                ("analyzing", "分析中"),
                ("reducing", "归纳中"),
                ("parsing", "解析中"),
                ("error", "出错"),
            ], active: router.libraryStatus != "all")

            if !home { PillIconMenu(title: "排序论文", icon: "arrow.up.arrow.down", selection: $state.librarySort, options: [
                ("recent", "最近添加"), ("opened", "最近阅读"),
                ("title", "标题排序"),
                ("year", "年份排序"),
                ("status", "状态排序"),
            ], active: router.librarySort != "recent") }
        }
    }

    private func openUpload() {
        uploadError = ""
        showUpload = true
    }

    private var selectionBar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button { toggleSelectAll() } label: {
                    Label("选择当前结果", systemImage: allVisibleSelected ? Ic.checkSquare : Ic.square)
                        .font(.system(size: 12)).foregroundStyle(palette.accent)
                }.buttonStyle(.plain)
                Text(selectedIds.isEmpty ? "点击论文进行选择" : "已选择 \(selectedIds.count) 篇")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                RoundIconButton(systemName: Ic.close, size: 24, title: "完成选择") { clearSelection() }
            }
            HStack(spacing: 8) {
                PillPicker(selection: $targetProjectId, options: [
                    ("", "移出项目分组"),
                ] + projectsStore.projects.map { ($0.id, "移动到：\($0.name)") }, maxWidth: 240)
                Spacer(minLength: 0)
                ToolbarButton(title: "加入文献集", icon: Ic.plus, busy: moving,
                              disabled: selectedIds.isEmpty || targetProjectId.isEmpty) {
                    Task { await addToCollection(ids: Array(selectedIds), projectId: targetProjectId) }
                }
                ToolbarButton(title: "移动", icon: Ic.folderInput, kind: .primary, busy: moving, disabled: selectedIds.isEmpty) {
                    Task { await move(ids: Array(selectedIds), projectId: targetProjectId.isEmpty ? nil : targetProjectId) }
                }
                ToolbarButton(title: "识别元数据", icon: Ic.refresh, busy: recognizingMetadata, disabled: selectedIds.isEmpty) {
                    Task { await recognizeMetadata(ids: Array(selectedIds).sorted()) }
                }
                ToolbarButton(title: "删除", icon: Ic.trash, kind: .danger, busy: deleting, disabled: selectedIds.isEmpty) {
                    showBatchDeleteConfirm = true
                }
            }
        }
        .padding(12)
        .liquidInset(cornerRadius: 16)
        .padding(.horizontal, 10).padding(.bottom, 8)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private var allVisibleSelected: Bool {
        let ids = visiblePapers.map(\.id)
        return !ids.isEmpty && ids.allSatisfy { selectedIds.contains($0) }
    }

    private var paperColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 360), spacing: 12)]
    }

    @ViewBuilder
    private var contentArea: some View {
        ScrollView {
            VStack(spacing: 10) {
                if (!papersStore.error.isEmpty || !actionError.isEmpty) && !papersStore.papers.isEmpty {
                    inlineError
                }
                if papersStore.loading && papersStore.papers.isEmpty {
                    LazyVGrid(columns: paperColumns, spacing: 12) {
                        ForEach(0..<3) { _ in SkeletonCard() }
                    }
                } else if !papersStore.error.isEmpty && papersStore.papers.isEmpty {
                    errorState
                } else if visiblePapers.isEmpty {
                    emptyState
                } else {
                    paperGrid
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
    }

    private var inlineError: some View {
        HStack(spacing: 8) {
            Image.ic(Ic.shieldAlert).font(.system(size: 13))
            Text(actionError.isEmpty ? papersStore.error : actionError)
                .font(.system(size: 12))
                .lineLimit(2)
            Spacer(minLength: 0)
            Button {
                actionError = ""
                Task { await papersStore.fetch() }
            } label: {
                HStack(spacing: 5) {
                    Image.ic(Ic.refresh).font(.system(size: 12))
                    Text("重试")
                }
                .font(.system(size: 12))
                .foregroundStyle(palette.danger)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: CornerRadius.inset, style: .continuous).stroke(palette.danger))
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(palette.danger)
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .liquidInset(tint: palette.danger.opacity(0.08))
    }

    private var errorState: some View {
        VStack(spacing: 8) {
            Image.ic(Ic.shieldAlert).font(.system(size: 40))
            Text("论文条目暂时无法载入").font(.system(size: 16.5)).foregroundStyle(palette.gray600)
            Text(papersStore.error).font(.system(size: 13)).foregroundStyle(palette.gray400).multilineTextAlignment(.center)
            Button {
                Task { await papersStore.fetch() }
            } label: {
                HStack(spacing: 5) {
                    Image.ic(Ic.refresh).font(.system(size: 13))
                    Text("重新载入")
                }
                .font(.system(size: 12))
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: CornerRadius.inset, style: .continuous).stroke(palette.gray500))
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(palette.gray400)
        .frame(maxWidth: .infinity, minHeight: 380)
        .padding(.top, 40)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image.ic(Ic.fileText)
                .font(.system(size: 44))
                .foregroundStyle(palette.gray400.opacity(0.3))
            Text("没有符合条件的论文").font(.system(size: 16.5)).foregroundStyle(palette.gray600)
            Text("调整筛选条件，或上传 PDF 开始阅读").font(.system(size: 13)).foregroundStyle(palette.gray500)
        }
        .frame(maxWidth: .infinity, minHeight: 380)
        .padding(.top, 40)
    }

    private var paperGrid: some View {
        let list = visiblePapers
        let spotlight = home && !selectionMode && router.librarySearch.isEmpty && router.libraryDomain.isEmpty && router.libraryStatus == "all" && (list.first?.lastOpenedAt != nil || list.first?.id == router.lastPaperId)
        return LazyVStack(alignment: .leading, spacing: 0) {
            if spotlight, let first = list.first {
                ReadingSpotlight(paper: first, compact: compactContent, index: index[first.id] ?? ReadingIndex())
                    .id("resume-" + first.id)
            }
            ForEach(list.dropFirst(spotlight ? 1 : 0)) { paper in
                let data = index[paper.id] ?? ReadingIndex()
                let ids = selectedIds.contains(paper.id) ? Array(selectedIds) : [paper.id]
                let open = {
                    if selectionMode { toggleSelection(paper.id) }
                    else { router.go(.reader(paperId: paper.id)) }
                }
                VStack(spacing: 0) {
                    HStack(spacing: 14) {
                        if selectionMode {
                            Button { toggleSelection(paper.id) } label: {
                                Image(systemName: selectedIds.contains(paper.id) ? "checkmark.circle.fill" : "circle")
                            }.buttonStyle(.plain)
                        }
                        PaperRow(paper: paper, compact: compactContent, status: services.pipeline.statusLabel(for: paper),
                                 projects: projectsStore.projects.filter { paper.collectionIds.contains($0.id) }.map(\.name))
                            .accessibilityElement(children: .combine)
                            .onTapGesture(perform: open)
                            .accessibilityAddTraits(.isButton).accessibilityAction { open() }
                            .workspaceDraggable(kind: .papers, ids: ids, title: paper.displayTitle, subtitle: paper.titleZh,
                                                enabled: true, palette: palette, onClick: open)
                        if !selectionMode { paperTools(paper, index: data) }
                    }.padding(.horizontal, 8).padding(.vertical, 12)
                        .background(selectedIds.contains(paper.id) ? palette.accentFaint : .clear, in: RoundedRectangle(cornerRadius: 10))
                        .contextMenu { paperMenu(paper) }
                    Divider()
                }
            }
        }.scrollTargetLayout()
    }

    @ViewBuilder private func paperMenu(_ paper: PaperListItem) -> some View {
        Button("阅读论文") { router.go(.reader(paperId: paper.id)) }
        Button("分子结构") { router.openPaper(paper.id, in: .molecules) }
        Button("实验记录") { router.openPaper(paper.id, in: .experiments) }
        Button("查看关联文献") { router.explore(paper.id) }
        Divider()
        Button(selectedIds.contains(paper.id) ? "取消选择" : "多选") { toggleSelection(paper.id) }
        Menu("加入文献集") {
            ForEach(projectsStore.projects) { project in
                Button(project.name) { Task { await addToCollection(ids: [paper.id], projectId: project.id) } }
                    .disabled(paper.collectionIds.contains(project.id))
            }
        }
        Button("编辑条目") { editingMetadata = paper }
        Button("识别元数据") { Task { await recognizeMetadata(ids: [paper.id]) } }
            .disabled(!["parsed", "ready"].contains(paper.status))
        Button("移到回收站", role: .destructive) { paperPendingDelete = paper }
    }

    private func paperTools(_ paper: PaperListItem, index: ReadingIndex) -> some View {
        VStack(alignment: .trailing, spacing: 9) {
            HStack(spacing: 12) {
                Button { router.explore(paper.id) } label: { Image(systemName: "point.3.connected.trianglepath.dotted") }
                    .buttonStyle(.plain).help("查看关联文献")
                Menu { paperMenu(paper) } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("论文操作")
            }.foregroundStyle(.secondary)
            resultLink(index.molecules, tab: .molecules, paper: paper)
            resultLink(index.experiments, tab: .experiments, paper: paper)
        }.fixedSize()
    }

    @ViewBuilder private func resultLink(_ entries: [ReadingIndex.Entry], tab: Router.Inspector, paper: PaperListItem) -> some View {
        if let first = entries.first {
            Button(tab == .molecules ? "\(entries.count) 个分子" : "\(entries.count) 条实验") {
                let terms = router.librarySearch.split(whereSeparator: \.isWhitespace)
                let match = entries.first { value in terms.contains { value.text.localizedStandardContains(String($0)) } } ?? first
                router.openPaper(paper.id, in: tab, document: match.document, item: match.id)
            }.font(.system(size: 12, weight: .medium)).buttonStyle(.link)
        }
    }

    // MARK: actions

    private func toggleSelection(_ id: String) {
        selectionMode = true
        if selectedIds.contains(id) { selectedIds.remove(id) } else { selectedIds.insert(id) }
    }

    private func toggleSelectAll() {
        let ids = visiblePapers.map(\.id)
        if allVisibleSelected {
            ids.forEach { selectedIds.remove($0) }
        } else {
            ids.forEach { selectedIds.insert($0) }
        }
    }

    private func clearSelection() {
        selectedIds = []
        selectionMode = false
        targetProjectId = ""
    }

    private func filterByProject(_ projectId: String?) {
        clearSelection()
        router.libraryDomain = ""
        router.comparison = []; router.comparing = false
        router.libraryPosition = nil; router.recentPosition = nil
        router.relationFocus = nil
        router.relationSearch = ""
        router.experimentSearch = ""
        var f = papersStore.filter
        f.projectId = projectId
        papersStore.setFilter(f)
        Task { await papersStore.fetch() }
        withAnimation(.easeInOut(duration: 0.18)) { temporarilyExpanded = false }
    }

    private func createProject() async {
        let name = newProjectName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        do {
            _ = try await projectsStore.create(name: name, kind: LiteratureCollectionKind(rawValue: newCollectionKind) ?? .project,
                parentId: newCollectionParentId.isEmpty ? nil : newCollectionParentId)
        }
        catch { actionError = ApiFailure.wrap(error).localizedDescription; return }
        newProjectName = ""
        withAnimation(.easeInOut(duration: 0.15)) { showNewProject = false }
    }

    private func confirmRenameProject() async {
        let name = renamingProjectName.trimmingCharacters(in: .whitespaces)
        guard let id = renamingProjectId, !name.isEmpty else { return }
        do { try await projectsStore.renameProject(id: id, name: name) }
        catch { actionError = ApiFailure.wrap(error).localizedDescription; return }
        renamingProjectId = nil
        renamingProjectName = ""
    }

    private func cancelRenameProject() {
        renamingProjectId = nil
        renamingProjectName = ""
    }

    private func deleteProject(_ project: ProjectGroup) async {
        do { try await projectsStore.deleteProject(id: project.id) }
        catch { actionError = ApiFailure.wrap(error).localizedDescription; return }
        if papersStore.filter.projectId == project.id {
            filterByProject(nil)
        }
        projectPendingDelete = nil
    }

    private func recognizeMetadata(ids: [String]) async {
        guard !recognizingMetadata else { return }
        recognizingMetadata = true
        defer { recognizingMetadata = false }
        var results: [String] = []
        for id in ids {
            if Task.isCancelled { break }
            guard let paper = papersStore.papers.first(where: { $0.id == id }) else { continue }
            do {
                let outcome = try await papersStore.recognizeMetadata(id: id)
                let message: String
                if paper.metaSource == MetaSource.manual { message = "已跳过：手动编辑的元数据会保持不变" }
                else {
                    switch outcome {
                    case .noIdentifier: message = "原文未找到 DOI / arXiv 标识符"
                    case .recognized: message = "标识符已保存；可获取的作者、年份与期刊已回填"
                    case .duplicate(let existing): message = "与《\(existing.displayTitle)》重复（\(existing.id)）"
                    }
                }
                results.append("\(paper.displayTitle)：\(message)")
            } catch is CancellationError { break }
            catch { results.append("\(paper.displayTitle)：\(ApiFailure.wrap(error).localizedDescription)") }
        }
        metadataFeedback = results.joined(separator: "\n")
        showMetadataFeedback = !results.isEmpty
    }

    private func deletePaper(_ paper: PaperListItem) async {
        do { try await papersStore.deletePaper(id: paper.id) }
        catch { actionError = ApiFailure.wrap(error).localizedDescription; return }
        selectedIds.remove(paper.id)
        await projectsStore.fetch()
        paperPendingDelete = nil
    }

    private func move(ids: [String], projectId: String?) async {
        guard !ids.isEmpty else { return }
        moving = true
        actionError = ""
        defer { moving = false }
        do {
            try await papersStore.movePapers(paperIds: ids, projectId: projectId)
            await projectsStore.fetch()
            clearSelection()
        } catch {
            actionError = ApiFailure.wrap(error).errorDescription ?? "移动论文失败，请重试。"
        }
    }

    private func addToCollection(ids: [String], projectId: String) async {
        moving = true
        actionError = ""
        defer { moving = false }
        do {
            try await papersStore.addPapers(paperIds: ids, toProject: projectId)
            await projectsStore.fetch()
            clearSelection()
        } catch { actionError = ApiFailure.wrap(error).localizedDescription }
    }

    private func batchDelete() async {
        let ids = Array(selectedIds)
        guard !ids.isEmpty else { return }
        deleting = true
        actionError = ""
        defer { deleting = false }
        for id in ids {
            do { try await papersStore.deletePaper(id: id) }
            catch { actionError = ApiFailure.wrap(error).localizedDescription; break }
        }
        await projectsStore.fetch()
        clearSelection()
    }

    // MARK: upload

    private func handleImportResult(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard !urls.isEmpty, !uploading else { return }
            Task { await uploadFiles(urls) }
        case .failure(let error):
            let failure = error as NSError
            guard !(failure.domain == NSCocoaErrorDomain && failure.code == NSUserCancelledError) else { return }
            uploadError = "无法选择 PDF：\(error.localizedDescription)"
        }
    }

    private func uploadFiles(_ urls: [URL]) async {
        uploading = true
        uploadError = ""
        var failures: [String] = []
        defer { uploading = false }
        for url in urls {
            let secured = url.startAccessingSecurityScopedResource()
            defer { if secured { url.stopAccessingSecurityScopedResource() } }
            do {
                // Read large PDFs away from the UI executor.
                let data = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: url) }.value
                _ = try await papersStore.upload(fileData: data, fileName: url.lastPathComponent, projectId: papersStore.filter.projectId)
            } catch {
                failures.append("\(url.lastPathComponent)：\(ApiFailure.wrap(error).localizedDescription)")
            }
        }
        await papersStore.fetch()
        await projectsStore.fetch()
        uploadError = failures.joined(separator: "\n")
        if failures.isEmpty { showUpload = false }
    }

    private var uploadSheet: some View {
        VStack(spacing: 16) {
            HStack {
                Text("上传论文").font(SheetSpec.titleFont).foregroundStyle(palette.gray900)
                Spacer(minLength: 0)
                RoundIconButton(systemName: Ic.close, size: 30, title: "关闭上传论文") { showUpload = false }
                    .disabled(uploading)
            }
            Button {
                showFileImporter = true
            } label: {
                VStack(spacing: 6) {
                    if uploading {
                        ProgressView().controlSize(.regular).frame(height: 28)
                    } else {
                        Image.ic(Ic.upload).font(.system(size: 22)).foregroundStyle(palette.gray500)
                        Text("点击选择 PDF 文件").font(.system(size: 14)).foregroundStyle(palette.gray600)
                        Text("支持多选批量上传").font(.system(size: 12)).foregroundStyle(palette.gray500)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 130)
                .background(
                    RoundedRectangle(cornerRadius: CornerRadius.inset, style: .continuous)
                        .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .foregroundStyle(palette.gray300)
                )
            }
            .buttonStyle(.plain)

            .disabled(uploading)

            if !pipelineReady {
                HStack(alignment: .top, spacing: 8) {
                    Image.ic(Ic.fileText).font(.system(size: 14)).foregroundStyle(palette.gray500)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("可直接导入本地论文库").font(.system(size: 12, weight: .medium)).foregroundStyle(palette.gray700)
                        Text("配置 AI 模型和 PDF 解析服务后，可在处理任务中开始解析。")
                            .font(.system(size: 11)).foregroundStyle(palette.gray500)
                    }
                    Spacer(minLength: 0)
                    Button {
                        showUpload = false
                        router.go(.settings)
                    } label: {
                        HStack(spacing: 4) {
                            Text("去设置")
                            Image.ic(Ic.arrowRight).font(.system(size: 10))
                        }
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(palette.accent)
                    }
                    .buttonStyle(.plain)

                    .disabled(uploading)
                }
                .padding(12)
                .liquidInset(cornerRadius: CornerRadius.inset)
            }

            if !uploadError.isEmpty {
                Text(uploadError)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Text("导入到： \(projectsStore.projects.first { $0.id == papersStore.filter.projectId }?.name ?? "全部论文")")
                .font(.system(size: 12))
                .foregroundStyle(palette.gray500)
                .frame(maxWidth: .infinity)
        }
        .padding(SheetSpec.padding)
        .frame(width: 384)
        .background(Color.clear)
        .interactiveDismissDisabled(uploading)
        // 文件面板必须由当前活动的 sheet 呈现;主页面已有 sheet 时无法再次呈现。
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.pdf], allowsMultipleSelection: true) {
            handleImportResult($0)
        }
    }
}

private struct PaperRow: View {
    @Environment(\.palette) private var palette
    let paper: PaperListItem
    let compact: Bool
    let status: String
    let projects: [String]
    @State private var hovered = false
    var body: some View {
        HStack(spacing: 16) {
            if !compact { PaperCover(id: paper.id, width: 52) }
            VStack(alignment: .leading, spacing: 5) {
                Text(paper.displayTitle).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                    .foregroundStyle(hovered ? palette.accent : palette.gray900)
                if !paper.titleZh.isEmpty && paper.displayTitle != paper.titleZh {
                    Text(paper.titleZh).foregroundStyle(.secondary).lineLimit(1)
                }
                HStack(spacing: 8) {
                    if !projects.isEmpty { Text(projects.joined(separator: " · ")).foregroundStyle(palette.accent) }
                    if !paper.byline.isEmpty { Text(paper.byline) }
                    if !compact { Text(paper.domainTags.prefix(2).joined(separator: " · ")) }
                    if paper.statusEnum != .ready { StatusDot(status: paper.statusEnum); Text(status) }
                    else if paper.readingProgress > 0 { Text("已读 \(Int(paper.readingProgress.rounded()))%") }
                }.font(.system(size: 11.5)).lineLimit(1).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.contentShape(Rectangle()).onHover { hovered = $0 }.help(paper.displayTitle)
    }
}

enum DomainColors {
    static let colors: [Color] = [.blue, .teal, .orange, .purple, .pink, .indigo]
    static func color(_ index: Int) -> Color {
        colors.indices.contains(index) ? colors[index] : .gray
    }
}

private struct DomainDistribution: View {
    let domains: [(String, Int)]
    let selection: String
    let select: (String) -> Void
    @State private var expanded = false
    @State private var angle: Int?

    private struct Slice: Identifiable {
        let id: Int
        let label: String
        let count: Int
        let other: Bool
    }

    private var slices: [Slice] {
        let n = DomainColors.colors.count
        var result = domains.prefix(n).enumerated().map { Slice(id: $0.offset, label: $0.element.0, count: $0.element.1, other: false) }
        if domains.count > n {
            result.append(Slice(id: n, label: "其余领域", count: domains.dropFirst(n).reduce(0) { $0 + $1.1 }, other: true))
        }
        return result
    }

    var body: some View {
        let selected = domains.firstIndex { $0.0 == selection }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("领域分布").font(.subheadline.bold())
                Spacer()
                if !selection.isEmpty { Button("清除") { select(selection) }.buttonStyle(.link).font(.caption) }
            }
            Chart(slices) { slice in
                SectorMark(angle: .value("标注次数", slice.count), innerRadius: .ratio(0.64),
                           outerRadius: .ratio(selected.map { min($0, DomainColors.colors.count) == slice.id } == true ? 1 : 0.93),
                           angularInset: 1.1)
                    .cornerRadius(3)
                    .foregroundStyle(DomainColors.color(slice.id))
                    .accessibilityLabel(slice.label)
                    .accessibilityValue("\(slice.count) 次")
            }
            .chartAngleSelection(value: $angle)
            .frame(height: 138)
            .overlay {
                VStack(spacing: 1) {
                    Text("\(domains.count)").font(.title2.bold().monospacedDigit())
                    Text("个领域").font(.caption).foregroundStyle(.secondary)
                }.allowsHitTesting(false)
            }
            .onChange(of: angle) { _, value in
                guard var value else { return }
                defer { angle = nil }
                for slice in slices {
                    if value < slice.count {
                        if slice.other { expanded = true }
                        else { select(slice.label) }
                        break
                    }
                    value -= slice.count
                }
            }
            Text("按标签次数占比，一篇可属多个领域").font(.system(size: 10)).foregroundStyle(.secondary)
            ForEach(Array(domains.enumerated()), id: \.element.0) { index, pair in
                if expanded || index < DomainColors.colors.count || index == selected {
                    Button { select(pair.0) } label: {
                        HStack {
                            Circle().fill(DomainColors.color(index)).frame(width: 8, height: 8)
                            Text(pair.0).lineLimit(1)
                            Spacer()
                            Text("\(pair.1)").monospacedDigit().foregroundStyle(.secondary)
                        }.font(.callout).padding(.horizontal, 5).frame(height: 23)
                            .background(index == selected ? Color.accentColor.opacity(0.13) : .clear, in: Capsule())
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).help("筛选 \(pair.0) · \(pair.1) 篇")
                }
            }
            if domains.count > DomainColors.colors.count {
                Button { expanded.toggle() } label: {
                    HStack {
                        if !expanded { Circle().fill(.gray).frame(width: 8, height: 8) }
                        Text(expanded ? "收起领域" : "其余 \(domains.count - DomainColors.colors.count) 个领域")
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    }.padding(.horizontal, 5)
                }.buttonStyle(.link).font(.caption)
            }
        }
    }
}
