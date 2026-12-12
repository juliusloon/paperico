import SwiftUI
import UniformTypeIdentifiers

/// Searchable method rows with their source locations always visible.
/// 窄窗口沿用桌面侧栏轨道，展开后点击空白收回。
struct MethodsPage: View {
    @Environment(\.palette) private var palette
    @Environment(\.containerWidth) private var containerWidth
    @Environment(AppServices.self) private var services

    @State private var error = ""
    @State private var items: [MethodIndexItem] = []
    @State private var loading = true
    @State private var query = ""
    @State private var categoryFilter = ""
    @State private var sidebarCollapsed = false
    @State private var temporarilyExpanded = false
    @State private var sortMode = "recent"
    @State private var selectionMode = false
    @State private var selectedIds: [String] = []
    @State private var editingId: String?
    @State private var deletingItem: MethodIndexItem?
    @State private var mergeItems: [MethodIndexItem]?
    @State private var saving = false
    @State private var groups: [MethodGroup] = MethodGroup.presets
    @State private var showNewGroup = false
    @State private var groupName = ""
    @State private var renamingGroup: String?
    @State private var deletingGroup: MethodGroup?
    @State private var groupBusy = false
    @State private var dropTarget: String?


    private var isCompact: Bool { containerWidth < LayoutBreakpoint.workspace }
    private var effectiveSidebarCollapsed: Bool { isCompact ? !temporarilyExpanded : sidebarCollapsed }

    private var categoryCounts: [String: Int] {
        var counts: [String: Int] = [:]
        for item in items { counts[item.category, default: 0] += 1 }
        return counts
    }

    private var filteredItems: [MethodIndexItem] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter {
            (categoryFilter.isEmpty || $0.category == categoryFilter) &&
            (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.definitionZh.localizedCaseInsensitiveContains(search))
        }.sorted {
            if sortMode == "name" {
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
            if $0.addedAt != $1.addedAt { return ($0.addedAt ?? "") > ($1.addedAt ?? "") }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    var body: some View {
        WorkspaceSplitLayout(compact: isCompact, collapsed: sidebarCollapsed, temporarilyExpanded: $temporarilyExpanded) {
            sidebar
        } content: {
            mainColumn
        }
        .task { await load() }
        .accessibilityHidden(mergeItems != nil)
        .overlay {
            if let mergeItems {
                GeometryReader { geometry in
                    ZStack {
                        OutsideDismissArea(label: "取消合并方法", dimOpacity: palette.dark ? 0.28 : 0.12) {
                            if !saving { self.mergeItems = nil }
                        }
                        MethodMergePanel(items: mergeItems, saving: saving, onCancel: {
                            if !saving { self.mergeItems = nil }
                        }) { target, name, definition in
                            Task { await merge(mergeItems, keeping: target, name: name, definition: definition) }
                        }
                        .frame(width: min(540, max(0, geometry.size.width - 40)))
                        .frame(height: min(520, max(280, geometry.size.height - 48)))
                    }
                }.transition(.opacity)
            }
        }
        .alert("删除方法分组", isPresented: .init(get: { deletingGroup != nil }, set: { if !$0 { deletingGroup = nil } })) {
            Button("取消", role: .cancel) { deletingGroup = nil }
            Button("删除", role: .destructive) { Task { await deleteGroup() } }
        } message: {
            Text("删除「\(deletingGroup?.name ?? "")」会同时删除里面的所有方法条目。论文原文和解析结果会保留。此操作无法撤销。")
        }
        .alert("方法索引", isPresented: .init(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) {
            Button("好") { error = "" }
        } message: { Text(error) }
        .alert("删除方法条目", isPresented: .init(get: { deletingItem != nil }, set: { if !$0 { deletingItem = nil } })) {
            Button("取消", role: .cancel) { deletingItem = nil }
            Button("删除", role: .destructive) {
                if let item = deletingItem { Task { await delete(item) } }
            }
        } message: { Text("从方法索引删除「\(deletingItem?.name ?? "")」。论文原文和解析结果会保留。") }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            items = try await services.library.methodIndex()
            groups = await services.library.listMethodGroups()
            if !categoryFilter.isEmpty && !groups.contains(where: { $0.id == categoryFilter }) { categoryFilter = "" }
            selectedIds.removeAll { id in !items.contains { $0.id == id } }
        } catch {
            self.error = ApiFailure.wrap(error).errorDescription ?? "方法索引读取失败"
        }
    }

    private func selectCategory(_ category: String) {
        categoryFilter = category
        withAnimation(.easeInOut(duration: 0.18)) { temporarilyExpanded = false }
    }

    private func toggleSelection(_ id: String) {
        selectionMode = true
        if selectedIds.contains(id) { selectedIds.removeAll { $0 == id } }
        else { selectedIds.append(id) }
    }

    private func save(_ item: MethodIndexItem, name: String, definition: String) async {
        saving = true
        defer { saving = false }
        do {
            try await services.library.editMethod(key: item.id, name: name, definitionZh: definition)
            editingId = nil
            await load()
        } catch { self.error = ApiFailure.wrap(error).localizedDescription }
    }

    private func delete(_ item: MethodIndexItem) async {
        do {
            try await services.library.deleteMethod(key: item.id)
            deletingItem = nil
            await load()
        } catch { self.error = ApiFailure.wrap(error).localizedDescription }
    }

    private func merge(_ pair: [MethodIndexItem], keeping target: String, name: String, definition: String) async {
        saving = true
        defer { saving = false }
        do {
            try await services.library.mergeMethods(keys: pair.map(\.id), keeping: target, name: name, definitionZh: definition)
            mergeItems = nil
            selectedIds = []; selectionMode = false
            await load()
        } catch { self.error = ApiFailure.wrap(error).localizedDescription }
    }

    private func saveGroup() async {
        guard !groupBusy else { return }
        groupBusy = true
        defer { groupBusy = false }
        do {
            if let id = renamingGroup { try await services.library.renameMethodGroup(id: id, name: groupName) }
            else { _ = try await services.library.createMethodGroup(name: groupName) }
            cancelGroupEdit()
            await load()
        } catch { self.error = ApiFailure.wrap(error).localizedDescription }
    }

    private func cancelGroupEdit() { renamingGroup = nil; showNewGroup = false; groupName = "" }

    private func deleteGroup() async {
        guard let group = deletingGroup, !groupBusy else { return }
        groupBusy = true
        defer { groupBusy = false }
        do {
            try await services.library.deleteMethodGroup(id: group.id)
            deletingGroup = nil
            await load()
        } catch { self.error = ApiFailure.wrap(error).localizedDescription }
    }

    private func move(_ ids: [String], to group: String) async {
        guard !groupBusy else { return }
        groupBusy = true
        defer { groupBusy = false }
        do {
            try await services.library.moveMethods(keys: ids, groupId: group)
            selectedIds = []; selectionMode = false
            await load()
        } catch { self.error = ApiFailure.wrap(error).localizedDescription }
    }

    private func groupColor(_ id: String) -> Color {
        palette.seriesColor(groups.firstIndex { $0.id == id } ?? -1)
    }

    private var groupSlices: [DistributionRing.Slice] {
        let counts = categoryCounts
        return groups.enumerated().map { index, group in
            .init(id: index, label: group.name, count: counts[group.id] ?? 0, color: groupColor(group.id))
        }
    }

    // MARK: sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack {
                if !effectiveSidebarCollapsed {
                    Text("方法分组").font(.system(size: 14, weight: .semibold)).foregroundStyle(palette.gray800)
                }
                Spacer(minLength: 0)
                HStack(spacing: 2) {
                    if !effectiveSidebarCollapsed {
                        RoundIconButton(systemName: Ic.plus, size: 30, title: "新建方法分组") {
                            cancelGroupEdit(); showNewGroup = true
                        }
                    }
                    RoundIconButton(systemName: Ic.panelLeft, size: 30,
                        title: effectiveSidebarCollapsed ? "展开方法分组" : "收起方法分组", animatesSymbolChange: false) {
                        if isCompact { temporarilyExpanded.toggle() }
                        else { withAnimation(.easeInOut(duration: 0.18)) { sidebarCollapsed.toggle() } }
                    }
                }
            }.padding(.horizontal, effectiveSidebarCollapsed ? 11 : 15).frame(minHeight: 50)
            if !effectiveSidebarCollapsed {
                if showNewGroup {
                    WorkspaceGroupEditor(name: $groupName, creating: true, busy: groupBusy,
                        onSave: { Task { await saveGroup() } }, onCancel: cancelGroupEdit)
                        .padding(.horizontal, 8).padding(.bottom, 6)
                }
                GroupSidebarScroll {
                    WorkspaceGroupRow(name: "全部方法", count: items.count, active: categoryFilter.isEmpty,
                        onSelect: { selectCategory("") })
                    ForEach(groups) { group in
                        if renamingGroup == group.id {
                            WorkspaceGroupEditor(name: $groupName, busy: groupBusy,
                                onSave: { Task { await saveGroup() } }, onCancel: cancelGroupEdit)
                        } else {
                            WorkspaceGroupRow(name: group.name, count: categoryCounts[group.id] ?? 0,
                                active: categoryFilter == group.id, color: groupColor(group.id),
                                targeted: dropTarget == group.id, onSelect: { selectCategory(group.id) },
                                onRename: { cancelGroupEdit(); renamingGroup = group.id; groupName = group.name },
                                onDelete: { deletingGroup = group })
                            #if os(macOS)
                            .onDrop(of: [WorkspaceDragKind.methods.type], delegate: WorkspaceGroupDropDelegate(kind: .methods, target: $dropTarget, groupId: group.id) { ids in
                                Task { await move(ids, to: group.id) }
                            })
                            #endif
                        }
                    }
                } footer: {
                    if !items.isEmpty {
                        Divider().padding(9)
                        Text("方法分布").font(.subheadline.bold()).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                        DistributionRing(values: groupSlices, selected: groups.firstIndex { $0.id == categoryFilter },
                                         total: items.count, unit: "个方法") { index in
                            let id = groups[index].id
                            selectCategory(categoryFilter == id ? "" : id)
                        }.padding(.vertical, 10)
                    }
                }
            } else { Spacer(minLength: 0) }
        }.clipped().liquidPanel(elevated: true)
    }

    // MARK: main

    private var mainColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            toolbar
            if selectionMode {
                HStack(spacing: 8) {
                    Text(selectedIds.isEmpty ? "选择两个方法进行合并" : "已选择 \(selectedIds.count) 个方法")
                        .font(.system(size: 12)).foregroundStyle(palette.gray600)
                    Spacer(minLength: 0)
                    ToolbarButton(title: "合并", icon: "arrow.triangle.merge", kind: .primary, disabled: selectedIds.count != 2 || saving) {
                        mergeItems = selectedIds.compactMap { id in items.first { $0.id == id } }
                    }
                    RoundIconButton(systemName: Ic.close, size: 28, title: "退出选择") { selectionMode = false; selectedIds = [] }
                }
                .padding(10).liquidInset(cornerRadius: 14).padding(.horizontal, 10).padding(.bottom, 6)
            }
            contentArea
        }
        .padding(.horizontal, containerWidth < 850 ? 8 : 18).trafficLightTopPadding(4)
    }

    private var toolbar: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("方法索引").font(.system(size: 23, weight: .bold)).frame(minHeight: 38)
            HStack {
                ResearchSearch(text: $query, prompt: "搜索方法名称或定义")
                PillIconMenu(title: "排序方法", icon: "arrow.up.arrow.down", selection: $sortMode,
                    options: [("name", "首字母（A–Z）"), ("recent", "最近添加（新到旧）")], active: sortMode == "name")
            }
            HStack {
                Text("\(filteredItems.count) 个方法").monospacedDigit()
                Spacer()
                if !selectionMode { Button("多选") { selectionMode = true }.buttonStyle(.link) }
            }.foregroundStyle(.secondary).font(.subheadline)
        }
    }

    @ViewBuilder
    private var contentArea: some View {
        ScrollView {
            if loading {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(0..<8) { _ in Capsule().fill(.quaternary).frame(height: 14).padding(18) }
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
            } else if filteredItems.isEmpty {
                VStack(spacing: 12) {
                    Image.ic(Ic.layers).font(.system(size: 42)).foregroundStyle(palette.gray400.opacity(0.3))
                    Text(query.isEmpty && categoryFilter.isEmpty ? "暂无方法索引" : "没有符合条件的方法").font(.system(size: 16.5)).foregroundStyle(palette.gray600)
                    Text(query.isEmpty && categoryFilter.isEmpty ? "上传并分析论文后，方法实体将自动归集于此" : "调整关键词或方法分组后重新搜索").font(.system(size: 13)).foregroundStyle(palette.gray500)
                }
                .frame(maxWidth: .infinity, minHeight: 380)
                .padding(.top, 40)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(filteredItems) { item in
                        MethodRow(item: item, categoryColor: groupColor(item.category), groupName: groups.first { $0.id == item.category }?.name ?? MethodCategory.label(item.category), selected: selectedIds.contains(item.id), selectionMode: selectionMode,
                            editing: editingId == item.id, saving: saving,
                            onToggle: { toggleSelection(item.id) }, onEdit: { editingId = item.id },
                            onDelete: { deletingItem = item },
                            onSave: { name, definition in Task { await save(item, name: name, definition: definition) } },
                            onCancel: { editingId = nil },
                            dragIds: selectedIds.contains(item.id) ? selectedIds : [item.id])
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
            }
        }
    }
}

// MARK: - Method row

struct MethodRow: View {
    @Environment(\.palette) private var palette
    @Environment(Router.self) private var router

    let item: MethodIndexItem
    let categoryColor: Color
    let groupName: String
    let selected: Bool
    let selectionMode: Bool
    let editing: Bool
    let saving: Bool
    let onToggle: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    let onSave: (String, String) -> Void
    let onCancel: () -> Void
    var dragIds: [String] = []

    @State private var hovered = false
    @State private var draftName = ""
    @State private var draftDefinition = ""

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if editing {
                WorkspaceItemEditor(name: $draftName, namePrompt: "方法名称", detail: $draftDefinition,
                                    detailPrompt: "方法说明", busy: saving, onSave: save, onCancel: onCancel)
            } else {
                if selectionMode {
                    Button(action: onToggle) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    }.buttonStyle(.plain).foregroundStyle(palette.accent)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Circle().fill(categoryColor).frame(width: 8, height: 8)
                        Text(item.name).font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.gray900).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                    .workspaceDraggable(kind: .methods, ids: dragIds, title: item.name, subtitle: groupName,
                                        enabled: true, palette: palette, onClick: { if selectionMode { onToggle() } })
                    if !item.definitionZh.isEmpty && item.definitionZh != item.name {
                        Text(item.definitionZh).font(.system(size: 13)).foregroundStyle(palette.gray600)
                            .lineSpacing(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    ForEach(item.papers, id: \.paperId) { paper in
                        Button {
                            if let id = paper.blockIds.first {
                                router.pendingCitationSource = ChatSourceRef(token: id, kind: .block, paperId: paper.paperId, blockId: id)
                            }
                            router.go(.reader(paperId: paper.paperId))
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "doc.text")
                                Text(paper.title).lineLimit(1)
                                if !paper.blockIds.isEmpty {
                                    Text("·  \(paper.blockIds.count) 处").fixedSize().foregroundStyle(palette.gray500)
                                }
                            }.font(.system(size: 11.5)).foregroundStyle(palette.accent)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).help(paper.title).disabled(selectionMode)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 8) {
                    if !selectionMode {
                        Menu { actions } label: {
                            Image(systemName: "ellipsis").frame(width: 30, height: 30).contentShape(Circle())
                        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                            .liquidTool().help("方法操作").accessibilityLabel("方法操作")
                    }
                    Text(groupName).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        .multilineTextAlignment(.trailing).frame(maxWidth: 102, alignment: .trailing)
                }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected || editing ? palette.accentSoft : (hovered ? palette.accentFaint : .clear),
                    in: RoundedRectangle(cornerRadius: 12))
        .overlay(alignment: .bottom) { Divider() }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .contextMenu { actions }
        .onChange(of: editing) { _, active in
            if active { draftName = item.name; draftDefinition = item.definitionZh }
        }
    }

    @ViewBuilder private var actions: some View {
        Button(selected ? "取消选择" : "多选", systemImage: selected ? Ic.checkSquare : Ic.square, action: onToggle)
            .disabled(editing)
        Button("编辑条目", systemImage: Ic.pencil, action: onEdit).disabled(editing)
        Button("删除条目", systemImage: Ic.trash, role: .destructive, action: onDelete).disabled(editing)
    }

    private func save() {
        guard !saving, !draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        onSave(draftName, draftDefinition)
    }
}

private struct MethodMergePanel: View {
    @Environment(\.palette) private var palette
    let items: [MethodIndexItem]
    let saving: Bool
    let onCancel: () -> Void
    let onConfirm: (String, String, String) -> Void
    @State private var choice = "first"
    @State private var name = ""
    @State private var definition = ""
    @FocusState private var panelFocused: Bool

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text("合并方法").font(SheetSpec.titleFont).foregroundStyle(palette.gray900)
                Spacer(minLength: 0)
                RoundIconButton(systemName: Ic.close, size: 30, title: "取消合并", action: onCancel)
                    .disabled(saving)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        HStack(alignment: .top, spacing: 8) {
                            Text("\(index + 1)").font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(palette.accent).frame(width: 24, height: 24)
                                .background(palette.accentSoft, in: Circle())
                            Text(item.name).font(.system(size: 13, weight: .medium))
                                .foregroundStyle(palette.gray700).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    SlidingChoice(selection: $choice, options: [("first", "保留第一个"), ("second", "保留第二个"), ("custom", "重新编写")])
                    TextField("合并后的名称", text: $name, axis: .vertical)
                        .textFieldStyle(.plain).font(.system(size: 17, weight: .medium)).lineLimit(1...4)
                        .padding(11).liquidInset(cornerRadius: 12)
                        .accessibilityLabel("合并后的名称")
                    TextField("合并后的说明", text: $definition, axis: .vertical)
                        .textFieldStyle(.plain).font(.system(size: 14)).lineLimit(4...12)
                        .padding(11).liquidInset(cornerRadius: 12)
                        .accessibilityLabel("合并后的说明")
                    Text("两条方法的论文来源和段落定位会一并保留。")
                        .font(.system(size: 12)).foregroundStyle(palette.gray500)
                }
            }.scrollIndicators(.hidden)
            HStack {
                ToolbarButton(title: "取消", disabled: saving, action: onCancel)
                Spacer(minLength: 0)
                ToolbarButton(title: "合并", icon: "arrow.triangle.merge", kind: .primary, busy: saving,
                              disabled: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                    guard items.count == 2 else { return }
                    onConfirm(items[choice == "second" ? 1 : 0].id, name, definition)
                }
            }
        }
        .padding(SheetSpec.padding).liquidPanel(cornerRadius: 22).environment(\.floatingSurface, true)
        .focusable().focusEffectDisabled().focused($panelFocused)
        .onAppear { applyChoice(); panelFocused = true }
        .onChange(of: choice) { _, _ in applyChoice() }
        .onExitCommand { if !saving { onCancel() } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("合并方法面板")
    }

    private func applyChoice() {
        guard items.count == 2 else { return }
        if choice == "custom" { name = ""; definition = "" }
        else {
            let item = items[choice == "second" ? 1 : 0]
            name = item.name; definition = item.definitionZh
        }
    }
}
