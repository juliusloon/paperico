import SwiftUI
import UniformTypeIdentifiers

/// Shared collection scope for recent reading, papers and evidence exploration.
struct LibraryPage: View {
    @Environment(\.palette) private var palette
    @Environment(\.containerWidth) private var containerWidth
    @Environment(\.trafficLightClearance) private var trafficLightClearance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(ProjectsStore.self) private var projectsStore
    @Environment(PapersStore.self) private var papersStore
    @Environment(AppServices.self) private var services
    @Environment(Router.self) private var router

    @State private var showNewProject = false
    @State private var newProjectName = ""
    @State private var index: [String: ReadingIndex] = [:]
    @State private var showIndexingIndicator = false
    private var exploring: Bool { router.page == .relations || router.page == .reactions }
    private var compactContent: Bool { containerWidth < WorkspaceLayoutSpec.contentBreakpoint }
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
    @State private var chemConfirmItem: ChemConfirmItem?

    private var isCompact: Bool { containerWidth < LayoutBreakpoint.workspace }
    private var showCollapsedButtonSpacer: Bool { isCompact || router.sidebarCollapsed }

    // MARK: derived data

    private var visiblePapers: [PaperListItem] {
        let statusFilter = router.libraryStatus
        let sortMode = router.librarySort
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
        @Bindable var chrome = router.chrome
        WorkspaceSplitLayout(
            compact: isCompact,
            collapsed: router.sidebarCollapsed,
            temporarilyExpanded: $chrome.compactSidebarExpanded,
            floatingCollapsedRail: true,
            fullBleedContent: router.page == .relations,
            collapsedToggleTitle: "展开文献集",
            collapsedToggleLeadingInset: PageTitleSpec.horizontalInset(compact: compactContent),
            onExpandCollapsed: {
                if isCompact { router.chrome.compactSidebarExpanded = true }
                else { router.sidebarCollapsed = false }
            }
        ) {
            sidebar
        } content: {
            mainColumn
        }
        .task { await projectsStore.fetch(); await papersStore.fetch(); await pollLoop() }
        .onChange(of: services.chemistry.changeVersion) { _, _ in
            Task { await papersStore.fetch() }
        }
        .task(id: IndexRequest(ids: papersStore.papers.map { $0.id + $0.status }, version: services.chemistry.changeVersion)) {
            let delayTask = Task {
                try? await Task.sleep(for: .milliseconds(250))
                if !Task.isCancelled { showIndexingIndicator = true }
            }
            defer {
                delayTask.cancel()
                showIndexingIndicator = false
            }
            var entries: [String: ReadingIndex] = [:]
            for paper in papersStore.papers {
                if Task.isCancelled { return }
                do { entries[paper.id] = try await services.library.readingIndexCached(paper.id) }
                catch { actionError = "部分化学或方法数据无法加载，\(error.localizedDescription)" }
            }
            if !Task.isCancelled { index = entries }
        }
        .onChange(of: router.page) { _, _ in clearSelection(); router.chrome.compactSidebarExpanded = false }
        .onChange(of: router.librarySearch) { _, _ in clearSelection() }
        .onChange(of: router.libraryStatus) { _, _ in clearSelection() }
        .sheet(item: $editingMetadata) { paper in
            MetadataEditorSheet(paper: paper) { metadata in
                try await papersStore.editMetadata(id: paper.id, metadata: metadata)
            }
        }
        .sheet(isPresented: $showUpload) { uploadSheet.presentationDetents([.medium]) }
        .sheet(isPresented: $showZoteroImport) { ZoteroImportSheet() }
        .sheet(item: $chemConfirmItem) { item in
            ChemistryConfirmationSheet(source: item.source, recommendation: item.rec) { scope, payload, enrich in
                try await services.chemistry.submit(paperId: item.paperId, scope: scope, payload: payload, enrich: enrich)
            }
        }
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
        withAnimation(reduceMotion ? nil : LiquidMotion.sidebar) {
            router.chrome.compactSidebarExpanded = false
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack {
                Text("文献集")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.gray800)
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    PillIconButton(title: "新建项目", icon: Ic.plus, size: ControlSpec.compactHeight) {
                        withAnimation(.easeInOut(duration: 0.15)) { showNewProject = true }
                    }
                    PillIconButton(title: "收起项目分组", icon: Ic.panelLeft, size: ControlSpec.compactHeight) {
                        withAnimation(reduceMotion ? nil : LiquidMotion.sidebar) {
                            if isCompact {
                                router.chrome.compactSidebarExpanded = false
                            } else {
                                router.sidebarCollapsed = true
                                showNewProject = false
                            }
                        }
                    }
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, WorkspaceLayoutSpec.sidebarInset)
            .frame(height: WorkspaceLayoutSpec.sidebarHeaderHeight)

            if showNewProject {
                newProjectForm
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
                    .transition(.identity)
            }

            GroupSidebarScroll(pinFooter: true) {
                SidebarSelectionList(selection: papersStore.filter.projectId ?? "__all__") {
                    allPapersRow
                        .sidebarSelectionItem(id: "__all__")
                    ForEach(projectsStore.projects) { project in
                        projectRow(project)
                            .sidebarSelectionItem(id: project.id)
                            .padding(.leading, project.parentId == nil ? 0 : 14)
                            .help(project.kind.label + " · " + project.name)
                    }
                }
            } footer: {
                if !domains.isEmpty {
                    Divider().padding(.horizontal, 12)
                    DomainDistribution(domains: domains, selection: router.libraryDomain, select: selectDomain)
                        .padding(.vertical, 14)
                        .padding(.horizontal, 10)
                }
            }
        }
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
        let hInset = PageTitleSpec.horizontalInset(compact: compactContent)
        let sidebarButtonInset: CGFloat = showCollapsedButtonSpacer ? ControlSpec.height + 8 : 0
        let topBarModeInset = sidebarButtonInset + 114 + 8
        let isRelations = router.page == .relations
        let outer = WorkspaceLayoutSpec.outerMargin
        let topBarY = WorkspaceLayoutSpec.topBarOffset(trafficLightClearance: trafficLightClearance)
        let sidebarExpanded = !isCompact && !router.sidebarCollapsed
        let sidebarSafeLeading = outer + (sidebarExpanded ? (WorkspaceLayoutSpec.expandedSidebarWidth + WorkspaceLayoutSpec.columnGap) : 0)

        return ZStack(alignment: .topLeading) {
            Group {
                if isRelations {
                    RelationsPage(
                        domains: domains.map(\.0),
                        horizontalInset: hInset,
                        topBarLeadingInset: topBarModeInset,
                        canvasSafeLeading: sidebarSafeLeading,
                        isCompactWindow: isCompact
                    )
                } else if router.page == .reactions {
                    ReactionsLibraryView(domains: domains.map(\.0), horizontalInset: hInset, topBarLeadingInset: topBarModeInset)
                        .padding(.top, topBarY)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 12) {
                            papersTopBar(leadingInset: topBarModeInset)
                            paperListBanners
                        }
                        .padding(.horizontal, hInset)

                        paperListContent(horizontalInset: hInset)
                    }
                    .padding(.top, topBarY)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            libraryModes
                .offset(
                    x: (isRelations ? sidebarSafeLeading : 0) + hInset + sidebarButtonInset,
                    y: (isRelations ? outer : 0) + topBarY
                )
                .animation(reduceMotion ? nil : LiquidMotion.sidebar, value: showCollapsedButtonSpacer)
                .animation(reduceMotion ? nil : LiquidMotion.sidebar, value: sidebarExpanded)
                .environment(\.floatingSurface, isRelations)
                .zIndex(2)
        }
    }

    private func papersTopBar(leadingInset: CGFloat) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                librarySearchField
                    .frame(minWidth: 110, maxWidth: .infinity)
                libraryPickers
                importPdfButton
                managementMenu
            }
            .padding(.leading, leadingInset)
            .frame(minHeight: ControlSpec.height)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Spacer(minLength: leadingInset)
                    importPdfButton
                    managementMenu
                }
                .frame(minHeight: ControlSpec.height)
                HStack(spacing: 6) {
                    librarySearchField
                    libraryPickers
                }
            }
        }
        .animation(reduceMotion ? nil : LiquidMotion.sidebar, value: leadingInset)
    }

    private var libraryModes: some View {
        SlidingChoice(
            selection: Binding(get: {
                router.page == .reactions ? "reactions" : router.page == .relations ? "relations" : "papers"
            }, set: { value in
                router.go(value == "reactions" ? .reactions : value == "relations" ? .relations : .library)
            }),
            options: [("papers", "论文"), ("relations", "文献关系"), ("reactions", "反应库")],
            icons: [
                "papers": Ic.fileText,
                "relations": "point.3.connected.trianglepath.dotted",
                "reactions": "flask",
            ]
        )
        .frame(width: 114)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("论文库视图")
    }

    private var librarySearchField: some View {
        @Bindable var state = router
        return ResearchSearch(
            text: $state.librarySearch,
            prompt: compactContent ? "搜索文献" : "搜索文献标题、作者、DOI 或领域",
            busy: showIndexingIndicator
        )
    }

    private var importPdfButton: some View {
        Button { openUpload() } label: {
            Image.ic(Ic.save)
                .font(.system(size: ControlSpec.iconSize, weight: .semibold))
                .frame(width: ControlSpec.height, height: ControlSpec.height)
                .contentShape(Circle())
        }
        .buttonStyle(LiquidActionButtonStyle(prominent: true, horizontalPadding: 0, verticalPadding: 0))
        .buttonBorderShape(.circle)
        .keyboardShortcut("o")
        .help("导入 PDF（⌘O）")
        .accessibilityLabel("导入 PDF")
    }

    private var managementMenu: some View {
        Menu {
            Button("从 Zotero 导入") { showZoteroImport = true }
            Button("补全全部文献信息") {
                Task { await services.chemistry.enrichLibrary(includeMolecules: false, inferRelations: true) }
            }
            .disabled(services.chemistry.batchEnriching)
            if !exploring { Button("批量选择") { selectionMode = true } }
            Menu("导出") {
                Button("导出全部书目 (.bib)") { Task { await exportBibliography(visiblePapers, format: .bibtex) } }
                    .disabled(visiblePapers.isEmpty)
                Button("导出全部书目 (.ris)") { Task { await exportBibliography(visiblePapers, format: .ris) } }
                    .disabled(visiblePapers.isEmpty)
                Button("批量导出笔记 (.md)") { Task { await exportBatchNotes(visiblePapers) } }
                    .disabled(visiblePapers.isEmpty)
            }
            Divider()
            Button("处理任务") { router.libraryManagement = .tasks }
            Button("回收站") { router.libraryManagement = .trash }
            Button("未引用文件") { router.libraryManagement = .files }
        } label: {
            Image(systemName: "ellipsis")
                .font(.headline)
                .frame(width: ControlSpec.height, height: ControlSpec.height)
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .liquidTool()
        .help("导入与管理")
        .accessibilityLabel("导入与管理")
    }

    @ViewBuilder private var paperListBanners: some View {
        if selectionMode || !selectedIds.isEmpty {
            selectionBar
        }
        if router.libraryStatus != "all" || !router.libraryDomain.isEmpty {
            HStack(spacing: 10) {
                if router.libraryStatus != "all" { Button("清除状态筛选") { router.libraryStatus = "all" }.buttonStyle(.link) }
                if !router.libraryDomain.isEmpty {
                    Button(router.libraryDomain, systemImage: "xmark.circle.fill") { router.libraryDomain = ""; clearSelection() }
                        .buttonStyle(.link)
                }
                Spacer()
            }.foregroundStyle(.secondary).font(.subheadline)
        }
        if services.chemistry.batchEnriching || !services.chemistry.batchStatus.isEmpty {
            HStack(spacing: 8) {
                if services.chemistry.batchEnriching {
                    ProgressView().controlSize(.small)
                } else {
                    Image.ic(Ic.sparkles).font(.system(size: 12)).foregroundStyle(palette.accent)
                }
                Text(services.chemistry.batchStatus).font(.system(size: 12)).foregroundStyle(palette.gray700).lineLimit(1)
                Spacer(minLength: 0)
                if services.chemistry.batchEnriching {
                    Button("停止") { services.chemistry.stopBatchEnrichment() }
                        .font(.system(size: 11.5)).buttonStyle(.link)
                } else {
                    Button("关闭") { services.chemistry.clearBatchStatus() }
                        .font(.system(size: 11.5)).buttonStyle(.link)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .liquidInset(cornerRadius: CornerRadius.inset)
        }
    }

    private func paperListContent(horizontalInset: CGFloat) -> some View {
        @Bindable var state = router
        return contentArea(horizontalInset: horizontalInset)
            .scrollPosition(id: $state.libraryPosition, anchor: .top)
    }

    private var libraryPickers: some View {
        @Bindable var state = router
        return GlassGroup(spacing: 6) {
            HStack(spacing: 6) {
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

                PillIconMenu(title: "排序论文", icon: "arrow.up.arrow.down", selection: $state.librarySort, options: [
                    ("recent", "最近添加"), ("opened", "最近阅读"),
                    ("title", "标题排序"),
                    ("year", "年份排序"),
                    ("status", "状态排序"),
                ], active: router.librarySort != "recent")
            }
        }
    }

    private func openUpload() {
        uploadError = ""
        showUpload = true
    }

    private var selectionBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button { toggleSelectAll() } label: {
                    Label("选择当前结果", systemImage: allVisibleSelected ? Ic.checkSquare : Ic.square)
                        .font(.system(size: 12)).foregroundStyle(palette.accent)
                }.buttonStyle(.plain)
                Text(selectedIds.isEmpty ? "点击论文进行选择" : "已选择 \(selectedIds.count) 篇")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                RoundIconButton(systemName: Ic.close, size: 28, title: "完成选择") { clearSelection() }
            }
            .padding(.leading, 4)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    selectionProjectPicker
                    Spacer(minLength: 0)
                    selectionActionButtons
                }
                VStack(alignment: .leading, spacing: 8) {
                    selectionProjectPicker
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) { selectionActionButtons }
                    }
                }
            }
            .controlSize(.small)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidInset(cornerRadius: CornerRadius.floating)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private var selectionProjectPicker: some View {
        PillPicker(selection: $targetProjectId, options: [
            ("", "移出项目分组"),
        ] + projectsStore.projects.map { ($0.id, "移动到：\($0.name)") }, maxWidth: 240)
    }

    @ViewBuilder
    private var selectionActionButtons: some View {
        Menu {
            Button("加入所选文献集", systemImage: Ic.plus) {
                Task { await addToCollection(ids: Array(selectedIds), projectId: targetProjectId) }
            }
            .disabled(selectedIds.isEmpty || targetProjectId.isEmpty)
            Button("移动到所选文献集", systemImage: Ic.folderInput) {
                Task { await move(ids: Array(selectedIds), projectId: targetProjectId.isEmpty ? nil : targetProjectId) }
            }
            .disabled(selectedIds.isEmpty)
        } label: {
            HStack(spacing: 5) {
                if moving { ProgressView().controlSize(.small) }
                else { Image.ic(Ic.folderInput) }
                Text("分组")
            }
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(palette.gray800)
            .padding(.horizontal, 12)
            .frame(minHeight: 28)
            .contentShape(Capsule(style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .liquidTool()
        .disabled(selectedIds.isEmpty || moving)

        ToolbarButton(title: "识别元数据", icon: Ic.refresh, busy: recognizingMetadata, disabled: selectedIds.isEmpty) {
            Task { await recognizeMetadata(ids: Array(selectedIds).sorted()) }
        }
        Menu {
            let chosen = visiblePapers.filter { selectedIds.contains($0.id) }
            Button("导出 BibTeX (.bib)") { Task { await exportBibliography(chosen, format: .bibtex) } }
            Button("导出 RIS (.ris)") { Task { await exportBibliography(chosen, format: .ris) } }
            Button("批量导出笔记 (.md)") { Task { await exportBatchNotes(chosen) } }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: Ic.upload)
                Text("导出")
            }
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(palette.gray800)
            .padding(.horizontal, 12)
            .frame(minHeight: 28)
            .contentShape(Capsule(style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .liquidTool()
        .disabled(selectedIds.isEmpty)

        ToolbarButton(title: "删除", icon: Ic.trash, kind: .danger, busy: deleting, disabled: selectedIds.isEmpty) {
            showBatchDeleteConfirm = true
        }
    }

    private var allVisibleSelected: Bool {
        let ids = visiblePapers.map(\.id)
        return !ids.isEmpty && ids.allSatisfy { selectedIds.contains($0) }
    }

    private var paperColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 360), spacing: 12)]
    }

    @ViewBuilder
    private func contentArea(horizontalInset: CGFloat) -> some View {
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
            .padding(.horizontal, horizontalInset + WorkspaceLayoutSpec.scrollShadowBleed)
            .padding(.top, 14)
            .padding(.bottom, 76)
        }
        .padding(.horizontal, -WorkspaceLayoutSpec.scrollShadowBleed)
        .padding(.top, -6)
        .scrollEdgeFade(top: 24)
        .liquidScrollEdge(for: [.top, .bottom])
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
                .background(RoundedRectangle(cornerRadius: CornerRadius.chip, style: .continuous).strokeBorder(palette.danger))
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(palette.danger)
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .liquidInset(cornerRadius: CornerRadius.section, tint: palette.danger.opacity(0.08))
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
                .background(RoundedRectangle(cornerRadius: CornerRadius.inset, style: .continuous).strokeBorder(palette.gray500))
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

    private func domainColor(_ tag: String) -> Color {
        guard let idx = domains.firstIndex(where: { $0.0 == tag }) else { return palette.accent }
        return palette.seriesColor(idx < 6 ? idx : -1)
    }

    private var paperGrid: some View {
        let list = visiblePapers
        let showSpotlight = !selectionMode && router.librarySearch.isEmpty && router.libraryDomain.isEmpty && router.libraryStatus == "all"
        let spotlightPaper = list.first { $0.id == router.lastPaperId }
            ?? list.filter { $0.lastOpenedAt != nil }.max { ($0.lastOpenedAt ?? "") < ($1.lastOpenedAt ?? "") }
            ?? list.first
        return LazyVStack(alignment: .leading, spacing: 0) {
            if showSpotlight, let spotlightPaper {
                ReadingSpotlight(paper: spotlightPaper, compact: compactContent)
                    .id("resume-" + spotlightPaper.id)
            }
            ForEach(list) { paper in
                let data = index[paper.id] ?? ReadingIndex()
                let ids = selectedIds.contains(paper.id) ? Array(selectedIds) : [paper.id]
                let open = {
                    if selectionMode { toggleSelection(paper.id) }
                    else { router.go(.reader(paperId: paper.id)) }
                }
                LibraryPaperRow(
                    paper: paper,
                    compact: compactContent,
                    status: services.pipeline.statusLabel(for: paper),
                    projects: projectsStore.projects.filter { paper.collectionIds.contains($0.id) }.map(\.name),
                    domainColor: domainColor,
                    moleculeCount: data.molecules.count,
                    reactionCount: data.reactions.count,
                    pendingChemPages: data.pendingChemPages,
                    onOpenMolecules: { openResult(data.molecules, tab: .molecules, paper: paper) },
                    onOpenReactions: { openResult(data.reactions, tab: .reactions, paper: paper) },
                    onConfirmChem: { openChemConfirm(paperId: paper.id) },
                    onRetryError: { retryFailedPaper(paper) },
                    isProcessing: services.pipeline.isProcessing(paper.id),
                    selected: selectedIds.contains(paper.id),
                    selectionMode: selectionMode,
                    dragIds: ids,
                    onOpen: open,
                    onToggle: { toggleSelection(paper.id) },
                    menu: { paperMenu(paper) }
                )
            }
        }.scrollTargetLayout()
    }

    @ViewBuilder private func paperMenu(_ paper: PaperListItem) -> some View {
        Button("阅读论文") { router.go(.reader(paperId: paper.id)) }
        Button("分子结构") { router.openPaper(paper.id, in: .molecules) }
        Button("反应记录") { router.openPaper(paper.id, in: .reactions) }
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
        Menu("导出") {
            Button("导出 BibTeX (.bib)") { Task { await exportBibliography([paper], format: .bibtex) } }
            Button("导出 RIS (.ris)") { Task { await exportBibliography([paper], format: .ris) } }
            Button("导出笔记 (.md)") { Task { await exportBatchNotes([paper]) } }
        }
        if paper.statusEnum == .error || paper.statusEnum == .uploaded {
            Divider()
            let busy = services.pipeline.isProcessing(paper.id)
            Button("继续处理") { services.pipeline.continueAnalysis(paperId: paper.id) }
                .disabled(busy)
            Button("重新翻译") { services.pipeline.retranslate(paperId: paper.id) }
                .disabled(busy)
            Button("重新解析 PDF") { services.pipeline.reparse(paperId: paper.id) }
                .disabled(busy)
        }
        Divider()
        Button("移到回收站", role: .destructive) { paperPendingDelete = paper }
    }

    private func retryFailedPaper(_ paper: PaperListItem) {
        if paper.errorCode == ErrorCode.pdfMissing.rawValue {
            services.pipeline.reparse(paperId: paper.id)
        } else {
            services.pipeline.continueAnalysis(paperId: paper.id)
        }
    }

    private func exportBibliography(_ papers: [PaperListItem], format: BibliographyExporter.Format) async {
        guard !papers.isEmpty else { return }
        actionError = ""
        do {
            try await BibliographyExporter.export(papers, format: format)
        } catch {
            actionError = "书目导出失败：\(ApiFailure.wrap(error).localizedDescription)"
        }
    }

    private func exportBatchNotes(_ papers: [PaperListItem]) async {
        guard !papers.isEmpty else { return }
        actionError = ""
        do {
            var collected: [(paper: PaperListItem, notes: [Note])] = []
            for paper in papers {
                let paperNotes = try await services.library.notes(paperId: paper.id)
                if !paperNotes.isEmpty {
                    collected.append((paper, paperNotes))
                }
            }
            guard !collected.isEmpty else {
                actionError = "所选论文暂无已生成的笔记可导出。"
                return
            }
            _ = try await MarkdownExporter.exportBatch(collected)
        } catch {
            actionError = "批量导出笔记失败：\(ApiFailure.wrap(error).localizedDescription)"
        }
    }

    private func openChemConfirm(paperId: String) {
        Task {
            do {
                let sources = try await services.library.sourceDocuments(paperId: paperId)
                guard let source = sources.first(where: { $0.role == .main }) else { return }
                if let rec = try await services.library.chemistryRecommendation(paperId: paperId, documentId: source.id) {
                    chemConfirmItem = ChemConfirmItem(paperId: paperId, source: source, rec: rec)
                }
            } catch {
                actionError = ApiFailure.wrap(error).localizedDescription
            }
        }
    }

    private func openResult(_ entries: [ReadingIndex.Entry], tab: Router.Inspector, paper: PaperListItem) {
        guard let first = entries.first else { return }
        let terms = router.librarySearch.split(whereSeparator: \.isWhitespace)
        let match = entries.first { value in terms.contains { value.text.localizedStandardContains(String($0)) } } ?? first
        router.openPaper(paper.id, in: tab, document: match.document, item: match.id)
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
        router.libraryPosition = nil
        router.relationFocus = nil
        router.relationSearch = ""
        router.reactionSearch = ""
        var f = papersStore.filter
        f.projectId = projectId
        papersStore.setFilter(f)
        Task { await papersStore.fetch() }
        withAnimation(reduceMotion ? nil : LiquidMotion.sidebar) { router.chrome.compactSidebarExpanded = false }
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
        .frame(width: SheetSpec.width(preferred: 384, containerWidth: containerWidth))
        .background(Color.clear)
        .environment(\.insideGlassPanel, true)
        .interactiveDismissDisabled(uploading)
        // 文件面板必须由当前活动的 sheet 呈现;主页面已有 sheet 时无法再次呈现。
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.pdf], allowsMultipleSelection: true) {
            handleImportResult($0)
        }
    }
}

private struct ChemConfirmItem: Identifiable {
    let paperId: String
    let source: SourceDocument
    let rec: ChemistryRecommendation
    var id: String { "\(paperId)-\(source.id)" }
}

private struct LibraryPaperRow<MenuContent: View>: View {
    @Environment(\.palette) private var palette
    let paper: PaperListItem
    let compact: Bool
    let status: String
    let projects: [String]
    let domainColor: (String) -> Color
    let moleculeCount: Int
    let reactionCount: Int
    let pendingChemPages: Int
    let onOpenMolecules: () -> Void
    let onOpenReactions: () -> Void
    let onConfirmChem: () -> Void
    let onRetryError: () -> Void
    let isProcessing: Bool
    let selected: Bool
    let selectionMode: Bool
    let dragIds: [String]
    let onOpen: () -> Void
    let onToggle: () -> Void
    @ViewBuilder let menu: () -> MenuContent
    @State private var hovered = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                if selectionMode {
                    Button(action: onToggle) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    }.buttonStyle(.plain).foregroundStyle(palette.accent)
                }
                PaperRow(paper: paper, compact: compact, status: status, projects: projects,
                         domainColor: domainColor, moleculeCount: moleculeCount, reactionCount: reactionCount,
                         pendingChemPages: pendingChemPages,
                         onOpenMolecules: onOpenMolecules, onOpenReactions: onOpenReactions, onConfirmChem: onConfirmChem,
                         onRetryError: onRetryError, isProcessing: isProcessing,
                         selectionMode: selectionMode, hovered: hovered)
                    .accessibilityElement(children: .combine)
                    .onTapGesture(perform: onOpen)
                    .accessibilityAddTraits(.isButton).accessibilityAction(.default, onOpen)
                    .workspaceDraggable(kind: .papers, ids: dragIds, title: paper.displayTitle, subtitle: paper.titleZh,
                                        enabled: true, palette: palette, onClick: onOpen)
            }
            .padding(.vertical, 12)
            .background {
                RoundedRectangle(cornerRadius: CornerRadius.inset, style: .continuous)
                    .fill(selected ? palette.accentSoft : (hovered ? palette.accentFaint : .clear))
                    .padding(.horizontal, -8)
            }
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .contextMenu { menu() }
            Divider()
        }
    }
}

private struct PaperRow: View {
    @Environment(\.palette) private var palette
    let paper: PaperListItem
    let compact: Bool
    let status: String
    let projects: [String]
    let domainColor: (String) -> Color
    let moleculeCount: Int
    let reactionCount: Int
    let pendingChemPages: Int
    let onOpenMolecules: () -> Void
    let onOpenReactions: () -> Void
    let onConfirmChem: () -> Void
    let onRetryError: () -> Void
    var isProcessing = false
    var selectionMode = false
    var hovered = false

    private var hasLeftLabels: Bool {
        !projects.isEmpty || !paper.domainTags.isEmpty || paper.statusEnum != .ready
    }

    private var hasChemLabels: Bool {
        moleculeCount > 0 || reactionCount > 0 || (moleculeCount == 0 && pendingChemPages > 0)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            if !compact { PaperCover(id: paper.id, width: 52) }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(paper.displayTitle).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                            .foregroundStyle(hovered ? palette.accent : palette.gray900)
                        if !paper.titleZh.isEmpty && paper.displayTitle != paper.titleZh {
                            Text(paper.titleZh).font(.system(size: 12.5)).foregroundStyle(palette.gray600).lineLimit(1)
                        }
                        if !paper.byline.isEmpty {
                            Text(paper.byline).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(palette.gray500).lineLimit(1)
                        }
                        if paper.statusEnum == .error && !paper.errorMessage.isEmpty {
                            Text(paper.errorMessage)
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.danger)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if !selectionMode && paper.statusEnum == .ready {
                        ReadingProgressRing(progress: paper.readingProgress)
                    }
                }
                if hasLeftLabels || hasChemLabels {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 8) {
                            if hasLeftLabels {
                                HStack(spacing: 6) { leftLabels }
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            Spacer(minLength: 0)
                            if hasChemLabels {
                                HStack(spacing: 6) { chemLabels }
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            if hasLeftLabels {
                                FlowChips(spacing: 6) { leftLabels }
                            }
                            if hasChemLabels {
                                HStack(spacing: 6) {
                                    Spacer(minLength: 0)
                                    chemLabels
                                }
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.contentShape(Rectangle()).help(paper.displayTitle)
    }

    @ViewBuilder
    private var leftLabels: some View {
        ForEach(projects, id: \.self) { name in
            Label(name, systemImage: "folder")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.accent)
                .lineLimit(1)
                .padding(.horizontal, 8).padding(.vertical, 3.5)
                .background(palette.accentFaint, in: Capsule(style: .continuous))
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(palette.accent.opacity(palette.dark ? 0.30 : 0.22), lineWidth: 0.5)
                }
        }
        ForEach(Array(paper.domainTags.prefix(compact ? 2 : 3)), id: \.self) { tag in
            let color = domainColor(tag)
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 5, height: 5)
                Text(tag).lineLimit(1)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(palette.gray700)
            .padding(.horizontal, 8).padding(.vertical, 3.5)
            .background(color.opacity(palette.dark ? 0.16 : 0.10), in: Capsule(style: .continuous))
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(color.opacity(palette.dark ? 0.34 : 0.22), lineWidth: 0.5)
            }
        }
        if paper.statusEnum != .ready {
            HStack(spacing: 5) {
                StatusDot(status: paper.statusEnum)
                Text(status).lineLimit(1)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(palette.gray700)
            .padding(.horizontal, 8).padding(.vertical, 3.5)
            .background(palette.insetSurface, in: Capsule(style: .continuous))
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(palette.hairlineBorder, lineWidth: 0.5)
            }
            .help(paper.errorMessage.isEmpty ? status : paper.errorMessage)

            if paper.statusEnum == .error {
                let canResume = paper.errorCode != ErrorCode.pdfMissing.rawValue
                Button(action: onRetryError) {
                    Label(canResume ? "继续" : "重试", systemImage: canResume ? "play.fill" : Ic.rotateCcw)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.accent)
                        .lineLimit(1)
                        .padding(.horizontal, 8).padding(.vertical, 3.5)
                        .background(palette.accentFaint, in: Capsule(style: .continuous))
                        .overlay {
                            Capsule(style: .continuous)
                                .strokeBorder(palette.accent.opacity(palette.dark ? 0.34 : 0.24), lineWidth: 0.5)
                        }
                }
                .buttonStyle(.plain)
                .disabled(selectionMode || isProcessing)
                .help(canResume ? "继续处理（复用已有结果）" : "重新解析 PDF")
            }
        }
    }

    @ViewBuilder
    private var chemLabels: some View {
        if moleculeCount > 0 {
            Button(action: onOpenMolecules) {
                Label("\(moleculeCount) 分子", systemImage: "hexagon")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.success)
                    .lineLimit(1)
                    .padding(.horizontal, 8).padding(.vertical, 3.5)
                    .background(palette.success.opacity(palette.dark ? 0.16 : 0.10), in: Capsule(style: .continuous))
                    .overlay {
                        Capsule(style: .continuous)
                            .strokeBorder(palette.success.opacity(palette.dark ? 0.34 : 0.24), lineWidth: 0.5)
                    }
            }
            .buttonStyle(.plain)
            .disabled(selectionMode)
        }
        if reactionCount > 0 {
            Button(action: onOpenReactions) {
                Label("\(reactionCount) 反应", systemImage: "arrow.triangle.branch")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.amber)
                    .lineLimit(1)
                    .padding(.horizontal, 8).padding(.vertical, 3.5)
                    .background(palette.amber.opacity(palette.dark ? 0.16 : 0.10), in: Capsule(style: .continuous))
                    .overlay {
                        Capsule(style: .continuous)
                            .strokeBorder(palette.amber.opacity(palette.dark ? 0.34 : 0.24), lineWidth: 0.5)
                    }
            }
            .buttonStyle(.plain)
            .disabled(selectionMode)
        }
        if moleculeCount == 0 && pendingChemPages > 0 {
            Button(action: onConfirmChem) {
                Label("待确认化学解析 · \(pendingChemPages)页", systemImage: "sparkles")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.accent)
                    .lineLimit(1)
                    .padding(.horizontal, 8).padding(.vertical, 3.5)
                    .background(palette.accentFaint, in: Capsule(style: .continuous))
                    .overlay {
                        Capsule(style: .continuous)
                            .strokeBorder(palette.accent.opacity(palette.dark ? 0.34 : 0.24), lineWidth: 0.5)
                    }
            }
            .buttonStyle(.plain)
            .disabled(selectionMode)
            .help("确认页码范围后解析化学结构")
        }
    }
}

private struct DomainDistribution: View {
    @Environment(\.palette) private var palette
    let domains: [(String, Int)]
    let selection: String
    let select: (String) -> Void
    @State private var showOverflowDomains = false
    private let limit = 6

    private func color(_ index: Int) -> Color { palette.seriesColor(index < limit ? index : -1) }

    private var slices: [DistributionRing.Slice] {
        var result = domains.prefix(limit).enumerated().map {
            DistributionRing.Slice(id: $0.offset, label: $0.element.0, count: $0.element.1, color: color($0.offset))
        }
        if domains.count > limit {
            result.append(.init(id: limit, label: "其他", count: domains.dropFirst(limit).reduce(0) { $0 + $1.1 }, color: color(limit)))
        }
        return result
    }

    var body: some View {
        let selected = domains.firstIndex { $0.0 == selection }
        DistributionRing(values: slices, selected: selected.map { min($0, limit) }, total: domains.count, unit: "个领域") { index in
            if index == limit { showOverflowDomains.toggle() }
            else { select(domains[index].0) }
        }
        .popover(isPresented: $showOverflowDomains, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 4) {
                Text("更多领域")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(palette.gray500)
                    .padding(.horizontal, 6)
                    .padding(.bottom, 2)
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(Array(domains.dropFirst(limit).enumerated()), id: \.element.0) { offset, pair in
                            let index = limit + offset
                            let active = pair.0 == selection
                            Button {
                                showOverflowDomains = false
                                select(pair.0)
                            } label: {
                                HStack(spacing: 8) {
                                    Circle().fill(color(index)).frame(width: 7, height: 7)
                                    Text(pair.0)
                                        .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                                        .foregroundStyle(active ? palette.accent : palette.gray800)
                                        .lineLimit(1)
                                    Spacer(minLength: 10)
                                    Text("\(pair.1)")
                                        .font(.system(size: 11.5))
                                        .monospacedDigit()
                                        .foregroundStyle(palette.gray500)
                                }
                                .padding(.horizontal, 8)
                                .frame(height: 28)
                                .background(active ? palette.accentSoft : .clear, in: RoundedRectangle(cornerRadius: CornerRadius.chip, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 240)
            }
            .padding(10)
            .frame(minWidth: 180)
        }
    }
}
