import AppKit
import SwiftUI

@main
struct PromptShelfApp: App {
    private let storeResult: Result<PromptStore, Error>

    init() {
        storeResult = Result { try PromptStore() }
    }

    var body: some Scene {
        WindowGroup("PromptShelf") {
            Group {
                switch storeResult {
                case .success(let store): LibraryView(store: store)
                case .failure(let error):
                    ContentUnavailableView("无法打开提示词数据", systemImage: "externaldrive.badge.exclamationmark",
                                           description: Text(error.localizedDescription))
                }
            }
            .frame(minWidth: 980, minHeight: 620)
        }
        .windowStyle(.titleBar)
        .commands {
            CommandGroup(replacing: .newItem) { }
        }
    }
}

private enum Sheet: Identifiable {
    case newFolder, renameFolder, newBranch, renameBranch, commit
    var id: Int {
        switch self { case .newFolder: 0; case .renameFolder: 1; case .newBranch: 2; case .renameBranch: 3; case .commit: 4 }
    }
}

private enum PendingRoute {
    case revision(Int), branch(Int), newBranch(Int, String), removeVersion(Int)
}

struct LibraryView: View {
    @ObservedObject var store: PromptStore
    @State private var workbench = WorkbenchState()
    @State private var workbenchMode = false
    @State private var workbenchUndo: [WorkbenchState] = []
    @State private var workbenchSaveTask: Task<Void, Never>?
    @State private var showSaveWorkbench = false
    @State private var workbenchTitle = ""
    @State private var workbenchTags = ""
    @State private var workbenchFolderID: Int?
    @State private var workbenchSavedID: Int?
    @State private var selectedWorkbenchID: UUID?
    @State private var folderID: Int?
    @State private var promptID: Int?
    @State private var revisionID: Int?
    @State private var search = ""
    @State private var title = ""
    @State private var draftBody = ""
    @State private var tags = ""
    @State private var placeholderStyles: [PlaceholderStyle] = []
    @State private var placeholderInsertion: PlaceholderInsertion?
    @State private var placeholderLabel = ""
    @State private var placeholderColor = Color(red: 0.91, green: 0.64, blue: 0.23)
    @State private var showPlaceholderPopover = false
    @AppStorage("placeholderFavoriteColors") private var favoriteColorsJSON = "[\"#E8A23A\",\"#5DADE2\",\"#66BB88\",\"#BF85D5\",\"#E87686\"]"
    @State private var sheet: Sheet?
    @State private var folderName = ""
    @State private var branchName = ""
    @State private var branchTargetID: Int?
    @State private var renamedBranchID: Int?
    @State private var pendingRoute: PendingRoute?
    @State private var showRouteChoice = false
    @State private var commitThenRoute = false
    @State private var versionName = ""
    @State private var commitSummary = ""
    @State private var commitDetails = ""
    @State private var selectedFoldIDs: Set<Int> = []
    @State private var expandedGroups: Set<Int> = []
    @State private var historyWidth: CGFloat = 260
    @State private var libraryVisible = true
    @State private var historyVisible = true
    @State private var showingTrash = false
    @State private var resizeStart: CGFloat?
    @FocusState private var titleFocused: Bool
    @State private var errorMessage: String?
    @State private var confirmPurgePromptID: Int?
    @State private var confirmDeleteFolder = false

    private var selectedPrompt: Prompt? { store.prompts.first { $0.id == promptID } }
    private var selectedRevision: Revision? { store.revisions.first { $0.id == revisionID } }
    private var draftDiffersFromBase: Bool {
        guard let prompt = selectedPrompt else { return false }
        guard let base = store.revisions.first(where: { $0.id == prompt.baseID }) else {
            return title != "未命名提示词" || !draftBody.isEmpty || !tags.isEmpty || !placeholderStyles.isEmpty
        }
        return title != base.title || draftBody != base.body || normalizedTags(tags) != base.tags
            || placeholderStyles != base.placeholderStyles
    }
    private var hasChanges: Bool {
        guard let prompt = selectedPrompt else { return false }
        return prompt.title != title
            || prompt.body != draftBody || prompt.tags != normalizedTags(tags)
            || prompt.placeholderStyles != placeholderStyles
    }
    private var visiblePrompts: [Prompt] {
        store.prompts.filter { prompt in
            (showingTrash ? prompt.deletedAt != nil : prompt.deletedAt == nil)
                && (showingTrash || folderID == nil || prompt.folderID == folderID)
                && (search.isEmpty || [prompt.title, prompt.body, prompt.tags].contains {
                    $0.localizedCaseInsensitiveContains(search)
                })
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            if libraryVisible {
                folderPane.frame(width: 180)
                Divider()
                promptPane.frame(width: 205)
                Divider()
            }
            Group {
                if workbenchMode {
                    VStack(spacing: 0) {
                        HStack { sidebarControls; if !historyVisible { modePicker }; Spacer(); Button("保存工作台") { saveWorkbenchNow() }
                            .keyboardShortcut("s", modifiers: .command) }
                            .padding(.horizontal, 18).frame(height: 54)
                        Divider()
                        WorkbenchEditorView(state: $workbench, source: selectedPrompt, selectedID: $selectedWorkbenchID,
                                            copy: { copy(workbench.combined().body) }, saveAs: { workbenchFolderID = folderID; showSaveWorkbench = true })
                    }.frame(maxWidth: .infinity)
                } else { editorPane.frame(maxWidth: .infinity) }
            }
            if historyVisible {
                Rectangle().fill(Color.gray.opacity(0.3)).frame(width: 5)
                    .gesture(DragGesture().onChanged { value in
                        if resizeStart == nil { resizeStart = historyWidth }
                        historyWidth = min(700, max(240, (resizeStart ?? historyWidth) - value.translation.width))
                    }.onEnded { _ in resizeStart = nil })
                VStack(spacing: 0) {
                    HStack { modePicker; Spacer() }.padding(.horizontal, 12).frame(height: 44)
                    Divider()
                    if workbenchMode {
                        WorkbenchPanel(state: workbench, selectedID: $selectedWorkbenchID,
                                       prompts: store.prompts.filter { $0.deletedAt == nil },
                                       change: changeWorkbench, undo: undoWorkbench, canUndo: !workbenchUndo.isEmpty,
                                       invalidDrop: { errorMessage = $0 })
                    } else { historyPane }
                }.frame(width: historyWidth)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(item: $sheet) { kind in formSheet(kind) }
        .sheet(isPresented: $showSaveWorkbench) { saveWorkbenchSheet }
        .alert("已保存为新提示词草稿", isPresented: Binding(get: { workbenchSavedID != nil }, set: { if !$0 { workbenchSavedID = nil } })) {
            Button("查看新提示词") { if let id = workbenchSavedID { choosePrompt(id) }; workbenchSavedID = nil }
            Button("继续编辑工作台") { workbenchSavedID = nil }
        }
        .alert("操作失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
        .confirmationDialog("永久删除这个提示词及全部版本？", isPresented: Binding(
            get: { confirmPurgePromptID != nil }, set: { if !$0 { confirmPurgePromptID = nil } })) {
            Button("永久删除", role: .destructive) { if let id = confirmPurgePromptID { purgePrompt(id) } }
            Button("取消", role: .cancel) { confirmPurgePromptID = nil }
        } message: { Text("此操作无法恢复。") }
        .confirmationDialog("删除文件夹？", isPresented: $confirmDeleteFolder) {
            Button("删除文件夹", role: .destructive) { deleteSelectedFolder() }
        } message: { Text("其中的提示词和子文件夹会移到「全部提示词」下，不会删除。") }
        .confirmationDialog("草稿尚未正式提交", isPresented: $showRouteChoice) {
            Button("提交后切换") {
                commitThenRoute = true
                sheet = .commit
            }
            Button("放弃修改并切换", role: .destructive) { completeRoute() }
            Button("取消", role: .cancel) { pendingRoute = nil }
        } message: { Text("切换工作起点会替换当前草稿。") }
        .onReceive(Timer.publish(every: 300, on: .main, in: .common).autoconnect()) { _ in
            if hasChanges { _ = saveDraft() }
        }
        .onAppear { workbench = (try? store.loadWorkbench()) ?? WorkbenchState() }
        .onChange(of: workbench) { _, _ in scheduleWorkbenchSave() }
        .onChange(of: promptID) { _, id in
            expandedGroups.removeAll()
            selectPrompt(id)
            DispatchQueue.main.async { titleFocused = selectedPrompt?.version == 0 }
        }
        .onChange(of: folderID) { _, id in if id != nil { showingTrash = false } }
        .onChange(of: showingTrash) { _, _ in promptID = nil }
        .onDisappear { if hasChanges { _ = saveDraft() }; saveWorkbenchNow() }
    }

    private var folderPane: some View {
        VStack(spacing: 0) {
            paneHeader("文件夹", systemImage: "folder") {
                Button { folderName = ""; sheet = .newFolder } label: { Image(systemName: "plus") }
                    .help("新建文件夹")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    Button { showingTrash = false; folderID = nil } label: {
                        Label("全部提示词", systemImage: "tray.full")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(FolderButtonStyle(selected: folderID == nil && !showingTrash))
                    ForEach(store.folders.filter { $0.parentID == nil }) { folder in
                        FolderRow(folder: folder, folders: store.folders, selectedID: $folderID)
                    }
                    Divider().padding(.vertical, 5)
                    Button { showingTrash = true; folderID = nil; promptID = nil } label: {
                        Label("垃圾桶（\(store.prompts.filter { $0.deletedAt != nil }.count)）", systemImage: "trash")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(FolderButtonStyle(selected: showingTrash))
                }
                .padding(8)
            }
            Divider()
            HStack {
                if showingTrash { Text("垃圾桶").foregroundStyle(.secondary) }
                else if let folder = store.folders.first(where: { $0.id == folderID }) {
                    Text(folder.name).lineLimit(1).foregroundStyle(.secondary)
                } else { Text("\(store.prompts.filter { $0.deletedAt == nil }.count) 个提示词").foregroundStyle(.secondary) }
                Spacer()
                Menu {
                    Button("新建文件夹") { folderName = ""; sheet = .newFolder }
                    if folderID != nil {
                        Button("重命名文件夹") {
                            folderName = store.folders.first { $0.id == folderID }?.name ?? ""
                            sheet = .renameFolder
                        }
                        Button("删除文件夹", role: .destructive) { confirmDeleteFolder = true }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .frame(width: 24)
            }
            .font(.caption)
            .padding(10)
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var promptPane: some View {
        VStack(spacing: 0) {
            paneHeader(showingTrash ? "垃圾桶" : "提示词", systemImage: showingTrash ? "trash" : "text.alignleft") {
                if !showingTrash {
                    Button { createPrompt() } label: { Image(systemName: "plus") }
                    .help("新建提示词")
                }
            }
            TextField("搜索标题、内容、标签", text: $search)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            Divider()
            if visiblePrompts.isEmpty {
                ContentUnavailableView(search.isEmpty ? (showingTrash ? "垃圾桶为空" : "这里还没有提示词") : "没有搜索结果",
                                       systemImage: search.isEmpty ? (showingTrash ? "trash" : "text.badge.plus") : "magnifyingglass",
                                       description: Text(search.isEmpty ? (showingTrash ? "删除的提示词会出现在这里" : "点击右上角的 + 添加") : "试试其他关键词"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(visiblePrompts) { prompt in
                            HStack(spacing: 4) {
                                VStack(alignment: .leading, spacing: 5) {
                                        Text(prompt.title).fontWeight(.medium).lineLimit(1)
                                        Text(prompt.body.isEmpty ? "空内容" : prompt.body)
                                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                        HStack {
                                            Text(prompt.version == 0 ? "未提交" : "基于 #\(prompt.version)")
                                            Spacer()
                                            if prompt.version > 0 { Text(prompt.updatedAt, style: .date) }
                                        }
                                        .font(.caption2).foregroundStyle(.tertiary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                                .onTapGesture { choosePrompt(prompt.id) }
                                .draggable("prompt:\(prompt.id)")
                                if !showingTrash {
                                    if workbenchMode {
                                        Image(systemName: "line.3.horizontal")
                                            .foregroundStyle(.secondary)
                                            .frame(width: 22, height: 28)
                                            .contentShape(Rectangle())
                                            .draggable("prompt:\(prompt.id)")
                                            .help("拖入工作台空模块")
                                    }
                                    if workbenchMode {
                                        Button {
                                            guard let empty = workbench.modules.first(where: { $0.body.isEmpty && $0.sourceID == nil }) else {
                                                errorMessage = "请先在工作台新增空模块"; return
                                            }
                                            var next = workbench
                                            if next.fill(empty.id, from: prompt) { changeWorkbench(next); selectedWorkbenchID = empty.id }
                                        } label: { Image(systemName: "plus.square.on.square") }
                                        .buttonStyle(.plain).help("加入第一个空模块")
                                    }
                                    Button { copy(prompt.body) } label: { Image(systemName: "doc.on.doc") }
                                        .buttonStyle(.plain)
                                        .help("复制提示词")
                                }
                            }
                            .padding(9)
                            .background(promptID == prompt.id ? Color.accentColor.opacity(0.18) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 7))
                            .contextMenu {
                                if showingTrash {
                                    Button("恢复提示词") { restorePrompt(prompt.id) }
                                    Button("永久删除", role: .destructive) { confirmPurgePromptID = prompt.id }
                                } else {
                                    Menu("移动到文件夹") {
                                        Button("未分类") { perform { try store.movePrompt(prompt.id, to: nil) } }
                                        ForEach(store.folders) { folder in
                                            Button(folder.name) { perform { try store.movePrompt(prompt.id, to: folder.id) } }
                                        }
                                    }
                                    Button("删除整个提示词", role: .destructive) { trashPrompt(prompt.id) }
                                }
                            }
                        }
                    }.padding(7)
                }
            }
        }
    }

    private var editorPane: some View {
        VStack(spacing: 0) {
            if let prompt = selectedPrompt {
                HStack {
                    sidebarControls
                    if !historyVisible { modePicker }
                    Spacer()
                    if prompt.deletedAt != nil {
                        Button("恢复提示词") { restorePrompt(prompt.id) }
                        Button("永久删除", role: .destructive) { confirmPurgePromptID = prompt.id }
                    } else if selectedRevision == nil {
                        Button("复制") { copy(draftBody) }.disabled(draftBody.isEmpty)
                            .keyboardShortcut("c", modifiers: [.command, .shift])
                        Button("保存草稿") { _ = saveDraft() }
                            .disabled(!hasChanges)
                            .keyboardShortcut("s", modifiers: .command)
                        Button("提交版本") { commitThenRoute = false; sheet = .commit }
                    } else if let revision = selectedRevision {
                        Button("复制此版本") { copy(revision.body) }
                        if revision.archived {
                            Button("恢复灰色节点") { perform { try store.unarchive(revision.id, promptID: revision.promptID) } }
                        } else {
                            Button("回到此版本") { requestRoute(.revision(revision.id)) }
                            Button("从这里新建分支") { branchTargetID = revision.id; branchName = ""; sheet = .newBranch }
                        }
                    }
                }
                .padding(.horizontal, 18).frame(height: 54)
                Divider()
                if prompt.deletedAt != nil {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(prompt.title).font(.title2)
                        if !prompt.tags.isEmpty { Text(prompt.tags).foregroundStyle(.secondary) }
                        Divider()
                        ScrollView { Text(prompt.body).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    }
                    .padding(18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else if let revision = selectedRevision {
                    revisionPreview(revision)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        TextField("标题", text: $title).font(.title2).textFieldStyle(.plain)
                            .focused($titleFocused)
                        HStack {
                            Image(systemName: "tag").foregroundStyle(.secondary)
                            TextField("标签，用英文逗号分隔", text: $tags).textFieldStyle(.plain)
                        }
                        .font(.subheadline)
                        Divider()
                        PlaceholderEditor(promptID: prompt.id, text: $draftBody,
                                          styles: $placeholderStyles, insertion: $placeholderInsertion)
                    }
                    .padding(18)
                }
                if prompt.deletedAt == nil {
                    Divider()
                    HStack {
                        if selectedRevision == nil {
                            Button { placeholderLabel = ""; showPlaceholderPopover = true } label: {
                                Label("插入占位符", systemImage: "tag")
                            }
                            .popover(isPresented: $showPlaceholderPopover, arrowEdge: .top) { placeholderComposer }
                        }
                        Spacer()
                        Button(role: .destructive) {
                            if let id = selectedRevision?.id ?? prompt.baseID { requestRoute(.removeVersion(id)) }
                        } label: { Label("删除当前版本", systemImage: "trash") }
                        .disabled(removeVersionReason != nil)
                        .help(removeVersionReason ?? "移到灰色节点并回到上一版")
                    }
                    .font(.caption).padding(12)
                }
            } else {
                HStack { sidebarControls; if !historyVisible { modePicker }; Spacer() }.padding(.horizontal, 18).frame(height: 54)
                Divider()
                ContentUnavailableView("选择一个提示词", systemImage: "doc.text",
                                       description: Text("可以从左侧文件夹中查找，或点击 + 新建"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var sidebarControls: some View {
        HStack(spacing: 12) {
            Button { libraryVisible.toggle() } label: { Image(systemName: "sidebar.left") }
                .help(libraryVisible ? "隐藏文件夹侧栏" : "显示文件夹侧栏")
                .accessibilityLabel(libraryVisible ? "隐藏文件夹侧栏" : "显示文件夹侧栏")
                .keyboardShortcut("b", modifiers: .command)
            Button { historyVisible.toggle() } label: { Image(systemName: "sidebar.right") }
                .help(historyVisible ? "隐藏版本树" : "显示版本树")
                .accessibilityLabel(historyVisible ? "隐藏版本树" : "显示版本树")
                .keyboardShortcut("b", modifiers: [.command, .shift])
        }
        .buttonStyle(.plain)
    }

    private var modePicker: some View {
        Picker("右侧区域", selection: Binding(get: { workbenchMode }, set: { value in
            if value && hasChanges && !saveDraft() { return }
            if !value { saveWorkbenchNow() }
            workbenchMode = value
        })) {
            Text("版本树").tag(false)
            Text("工作台").tag(true)
        }
        .pickerStyle(.segmented).labelsHidden().frame(width: 150)
    }

    private func changeWorkbench(_ next: WorkbenchState) {
        guard next != workbench else { return }
        workbenchUndo.append(workbench)
        workbench = next
        saveWorkbenchNow()
    }

    private func undoWorkbench() {
        guard let previous = workbenchUndo.popLast() else { return }
        workbench = previous
        saveWorkbenchNow()
    }

    private func scheduleWorkbenchSave() {
        workbenchSaveTask?.cancel()
        workbenchSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { saveWorkbenchNow() }
        }
    }

    private func saveWorkbenchNow() {
        workbenchSaveTask?.cancel()
        do { try store.saveWorkbench(workbench) }
        catch { errorMessage = error.localizedDescription }
    }

    private var saveWorkbenchSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("另存为新提示词").font(.headline)
            TextField("标题", text: $workbenchTitle)
            TextField("标签，用英文逗号分隔", text: $workbenchTags)
            Picker("文件夹", selection: $workbenchFolderID) {
                Text("未分类").tag(Int?.none)
                ForEach(store.folders) { folder in Text(folder.name).tag(Optional(folder.id)) }
            }
            HStack {
                Spacer()
                Button("取消") { showSaveWorkbench = false }
                Button("保存草稿") {
                    do {
                        let id = try store.saveWorkbenchAsPrompt(workbench, title: workbenchTitle,
                            tags: workbenchTags, folderID: workbenchFolderID)
                        workbenchSavedID = id
                        showSaveWorkbench = false
                        workbenchTitle = ""; workbenchTags = ""
                    } catch { errorMessage = error.localizedDescription }
                }.disabled(workbenchTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(20).frame(width: 380)
    }

    private var removeVersionReason: String? {
        guard let promptID else { return "请先选择提示词" }
        return store.removeVersionEligibility(promptID: promptID, revisionID: selectedRevision?.id ?? selectedPrompt?.baseID)
    }

    private var favoriteColors: [String] {
        (try? JSONDecoder().decode([String].self, from: Data(favoriteColorsJSON.utf8))) ??
            ["#E8A23A", "#5DADE2", "#66BB88", "#BF85D5", "#E87686"]
    }

    private var placeholderComposer: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("插入占位符").font(.headline)
            TextField("名称，例如：网页网址", text: $placeholderLabel)
            HStack(spacing: 9) {
                ForEach(favoriteColors, id: \.self) { hex in
                    Button { placeholderColor = color(hex) } label: {
                        Circle().fill(color(hex)).frame(width: 22, height: 22)
                            .overlay(Circle().stroke(.primary, lineWidth: colorHex(placeholderColor) == hex ? 2 : 0))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("选择颜色 \(hex)")
                }
                ColorPicker("色盘", selection: $placeholderColor, supportsOpacity: false)
                    .labelsHidden()
                    .onChange(of: placeholderColor) { _, value in rememberColor(value) }
            }
            HStack {
                Text("预览：").foregroundStyle(.secondary)
                Text("【\(placeholderLabel.isEmpty ? "网页网址" : placeholderLabel)】")
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(placeholderColor.opacity(0.3), in: RoundedRectangle(cornerRadius: 6))
                Spacer()
            }.font(.caption)
            HStack {
                Spacer()
                Button("取消") { showPlaceholderPopover = false }
                Button("插入") {
                    let label = placeholderLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                    placeholderInsertion = PlaceholderInsertion(label: label, color: colorHex(placeholderColor))
                    showPlaceholderPopover = false
                }
                .disabled(placeholderLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16).frame(width: 310)
    }

    private func color(_ hex: String) -> Color {
        let value = Int(hex.dropFirst(), radix: 16) ?? 0xE8A23A
        return Color(red: Double((value >> 16) & 255) / 255,
                     green: Double((value >> 8) & 255) / 255,
                     blue: Double(value & 255) / 255)
    }

    private func colorHex(_ color: Color) -> String {
        let value = NSColor(color).usingColorSpace(.deviceRGB) ?? .orange
        return String(format: "#%02X%02X%02X", Int(value.redComponent * 255),
                      Int(value.greenComponent * 255), Int(value.blueComponent * 255))
    }

    private func rememberColor(_ color: Color) {
        let hex = colorHex(color)
        let colors = ([hex] + favoriteColors.filter { $0 != hex }).prefix(5)
        if let data = try? JSONEncoder().encode(Array(colors)) {
            favoriteColorsJSON = String(decoding: data, as: UTF8.self)
        }
    }

    private var historyPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Button {
                    if let main = store.branches.first(where: { $0.originID == nil }) {
                        requestRoute(.branch(main.id))
                    }
                } label: { Image(systemName: "arrow.down.to.line") }
                .disabled(selectedPrompt == nil || store.branches.first(where: { $0.originID == nil })?.tipID == nil)
                .help("回到主线最新版本")
                .accessibilityLabel("回到主线最新版本")
                Button { foldSelectedNodes() } label: { Image(systemName: "square.stack.3d.up") }
                    .disabled(foldReason != nil)
                    .help(foldReason ?? "折叠所选节点")
                    .accessibilityLabel("折叠所选节点")
                Button {} label: { Image(systemName: "arrow.up.right.square") }
                    .disabled(true)
                    .help("分离为新提示词 · 即将支持")
                    .accessibilityLabel("分离为新提示词，即将支持")
                Spacer()
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14).frame(height: 54)
            Divider()
            if selectedPrompt == nil || selectedPrompt?.deletedAt != nil {
                Spacer()
            } else if store.revisions.isEmpty {
                Text("首次提交后显示版本树")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(12)
            } else {
                VersionGraphView(
                    revisions: store.revisions, branches: store.branches, foldGroups: store.foldGroups,
                    baseID: selectedPrompt?.baseID, selectedID: revisionID,
                    expandedGroups: $expandedGroups, selectedFoldIDs: $selectedFoldIDs,
                    onSelect: { chooseRevision($0) },
                    onCheckout: { requestRoute(.revision($0.id)) },
                    onNewBranch: { branchTargetID = $0.id; branchName = ""; sheet = .newBranch },
                    onSwitchBranch: { requestRoute(.branch($0.id)) },
                    onRenameBranch: { renamedBranchID = $0.id; branchName = $0.name; sheet = .renameBranch },
                    onArchive: { node in perform { try store.archive(node.id, promptID: node.promptID) } },
                    onUnarchive: { node in perform { try store.unarchive(node.id, promptID: node.promptID) } },
                    onUnfold: { group in perform { try store.unfold(group.id, promptID: group.promptID); expandedGroups.remove(group.id); selectedFoldIDs.removeAll() } }
                )
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var foldReason: String? {
        guard let promptID else { return "请先选择提示词" }
        return store.foldEligibility(promptID: promptID, ids: Array(selectedFoldIDs))
    }

    private func foldSelectedNodes() {
        guard let promptID, foldReason == nil else { return }
        perform { try store.fold(promptID: promptID, ids: Array(selectedFoldIDs)); selectedFoldIDs.removeAll() }
    }

    private func revisionPreview(_ revision: Revision) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(revision.title).font(.title2)
            Text("#\(revision.number)\(revision.versionName.isEmpty ? "" : " · \(revision.versionName)") · \(revision.createdAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption).foregroundStyle(.secondary)
            if !revision.summary.isEmpty { Text("简要备注：\(revision.summary)").font(.subheadline) }
            if !revision.details.isEmpty { Text(revision.details).font(.subheadline).textSelection(.enabled) }
            if !revision.tags.isEmpty { Text(revision.tags).font(.caption).foregroundStyle(.secondary) }
            Divider()
            ScrollView {
                Text(revision.body).font(.body.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func paneHeader<Accessory: View>(_ title: String, systemImage: String,
                                              @ViewBuilder accessory: () -> Accessory) -> some View {
        HStack {
            Label(title, systemImage: systemImage).font(.headline)
            Spacer()
            accessory()
        }
        .padding(.horizontal, 12).frame(height: 54)
    }

    private func formSheet(_ kind: Sheet) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(kind == .commit ? "提交版本" : kind == .newFolder ? "新建文件夹" : kind == .renameFolder ? "重命名文件夹" : kind == .newBranch ? "新建分支" : "重命名分支")
                .font(.headline)
            if kind == .commit {
                TextField("简要备注（显示在版本树中）", text: $commitSummary)
                Text("详细备注：按 1、2、3 等条目记录具体修改").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $commitDetails).font(.body).frame(height: 150)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.gray.opacity(0.3)))
                TextField("版本名（可选，不显示在树上）", text: $versionName)
            } else if kind == .newFolder || kind == .renameFolder {
                TextField("文件夹名称", text: $folderName)
            } else {
                TextField("分支名称", text: $branchName)
            }
            if kind == .newFolder && folderID != nil {
                Text("将建在所选文件夹内").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("取消") { sheet = nil; if kind == .commit { pendingRoute = nil; commitThenRoute = false } }
                Button(kind == .commit ? "确认提交" : "保存") {
                    switch kind {
                    case .commit:
                        let routeAfterCommit = commitThenRoute
                        if saveDraft() && commitVersion() {
                            sheet = nil
                            if routeAfterCommit { completeRoute() }
                        }
                    case .newFolder:
                        perform { folderID = try store.addFolder(name: folderName, parentID: folderID); sheet = nil }
                    case .renameFolder:
                        if let folderID { perform { try store.renameFolder(folderID, name: folderName); sheet = nil } }
                    case .newBranch:
                        if let id = branchTargetID {
                            sheet = nil
                            requestRoute(.newBranch(id, branchName))
                        }
                    case .renameBranch:
                        if let id = renamedBranchID, let promptID {
                            perform { try store.renameBranch(id, name: branchName, promptID: promptID); sheet = nil }
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled((kind == .commit ? commitSummary : kind == .newFolder || kind == .renameFolder ? folderName : branchName)
                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20).frame(width: 440)
    }

    private func selectPrompt(_ id: Int?) {
        revisionID = nil
        selectedFoldIDs.removeAll()
        commitThenRoute = false
        perform { try store.loadRevisions(for: id) }
        if let prompt = store.prompts.first(where: { $0.id == id }) {
            title = prompt.title; draftBody = prompt.body; tags = prompt.tags; placeholderStyles = prompt.placeholderStyles
        } else { title = ""; draftBody = ""; tags = ""; placeholderStyles = [] }
    }

    private func choosePrompt(_ id: Int) {
        if hasChanges && !saveDraft() { return }
        promptID = id
    }

    private func chooseRevision(_ revision: Revision) {
        if hasChanges && !saveDraft() { return }
        selectedFoldIDs.removeAll()
        revisionID = revision.id
    }

    private func createPrompt() {
        if hasChanges && !saveDraft() { return }
        perform {
            let id = try store.createDraftPrompt(folderID: folderID)
            search = ""
            promptID = id
        }
    }

    @discardableResult private func saveDraft() -> Bool {
        guard let promptID else { return false }
        do {
            try store.saveDraft(promptID: promptID, title: title, body: draftBody, tags: tags,
                                styles: placeholderStyles)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult private func commitVersion() -> Bool {
        guard let promptID else { return false }
        do {
            _ = try store.commit(promptID: promptID, versionName: versionName,
                                 summary: commitSummary, details: commitDetails)
            versionName = ""; commitSummary = ""; commitDetails = ""
            selectPrompt(promptID)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    private func requestRoute(_ route: PendingRoute) {
        if hasChanges && !saveDraft() { return }
        pendingRoute = route
        if draftDiffersFromBase { showRouteChoice = true }
        else { completeRoute() }
    }

    private func completeRoute() {
        guard let route = pendingRoute, let promptID else { return }
        perform {
            switch route {
            case .revision(let id): try store.checkout(promptID: promptID, revisionID: id)
            case .branch(let id): try store.switchBranch(promptID: promptID, branchID: id)
            case .newBranch(let id, let name): _ = try store.newBranch(promptID: promptID, from: id, name: name)
            case .removeVersion(let id): try store.removeVersion(promptID: promptID, revisionID: id)
            }
            pendingRoute = nil
            selectPrompt(promptID)
        }
    }

    private func trashPrompt(_ id: Int) {
        if promptID == id && hasChanges && !saveDraft() { return }
        perform {
            try store.trashPrompt(id)
            if promptID == id { promptID = nil }
        }
    }

    private func restorePrompt(_ id: Int) {
        perform {
            try store.restorePrompt(id)
            if promptID == id { promptID = nil }
        }
    }

    private func purgePrompt(_ id: Int) {
        perform {
            try store.deletePrompt(id)
            if promptID == id { promptID = nil }
            confirmPurgePromptID = nil
        }
    }

    private func deleteSelectedFolder() {
        guard let folderID else { return }
        perform { try store.deleteFolder(folderID); self.folderID = nil }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func normalizedTags(_ value: String) -> String {
        value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { errorMessage = error.localizedDescription }
    }
}

private struct FolderRow: View {
    let folder: Folder
    let folders: [Folder]
    @Binding var selectedID: Int?

    private var children: [Folder] { folders.filter { $0.parentID == folder.id } }

    var body: some View {
        if children.isEmpty {
            row
        } else {
            DisclosureGroup {
                ForEach(children) { child in
                    FolderRow(folder: child, folders: folders, selectedID: $selectedID)
                }
            } label: { row }
        }
    }

    private var row: some View {
        Button { selectedID = folder.id } label: {
            Label(folder.name, systemImage: "folder.fill")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(FolderButtonStyle(selected: selectedID == folder.id))
    }
}

private struct FolderButtonStyle: ButtonStyle {
    let selected: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(selected ? Color.white : Color.primary)
            .padding(.horizontal, 9).padding(.vertical, 7)
            .background(selected ? Color.accentColor : configuration.isPressed ? Color.gray.opacity(0.15) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
    }
}
