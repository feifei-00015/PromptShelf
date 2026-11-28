import AppKit
import Combine
import SwiftUI

enum LibrarySheet: Identifiable {
    case newFolder, renameFolder, newBranch, renameBranch, commit

    var id: Int {
        switch self {
        case .newFolder: 0
        case .renameFolder: 1
        case .newBranch: 2
        case .renameBranch: 3
        case .commit: 4
        }
    }

    var title: String {
        switch self {
        case .newFolder: "新建文件夹"
        case .renameFolder: "重命名文件夹"
        case .newBranch: "新建分支"
        case .renameBranch: "重命名分支"
        case .commit: "提交版本"
        }
    }
}

enum PendingRoute {
    case revision(Int)
    case branch(Int)
    case newBranch(Int, String)
    case removeVersion(Int)
}

/// 界面状态与用户操作。持久数据由 `LibraryStore` 持有，这里只保存选择、草稿输入与弹窗状态。
final class LibraryViewModel: ObservableObject {
    let store: LibraryStore

    // 导航
    @Published var folderID: Int?
    @Published var promptID: Int? {
        didSet { if promptID != oldValue { selectPrompt(promptID) } }
    }
    @Published var revisionID: Int?
    @Published var isComparingRevision = false
    @Published var search = ""
    @Published var expandedFolders: Set<Int> = []
    @Published var tagsVisible = false
    @Published var trashExpanded = false
    @Published var tagPanelHeight: CGFloat = 150 {
        didSet { UserDefaults.standard.set(Double(tagPanelHeight), forKey: Self.tagPanelHeightKey) }
    }
    @Published var selectedTags: Set<String> = []

    // 草稿编辑
    @Published var title = ""
    @Published var draftBody = ""
    @Published var tags = ""
    @Published var summary = "" {
        didSet {
            guard !isLoadingPrompt, summary != oldValue else { return }
            scheduleMetadataSave()
        }
    }
    @Published var author = "" {
        didSet {
            guard !isLoadingPrompt, author != oldValue else { return }
            scheduleMetadataSave()
        }
    }
    @Published var tagsEditorVisible = false
    @Published var summaryEditorVisible = false
    @Published var authorEditorVisible = false
    @Published var showTagInput = false
    @Published var newTag = ""
    @Published var placeholderStyles: [PlaceholderStyle] = []
    @Published var showPlaceholderPopover = false
    @Published var placeholderPalette: [String] = PlaceholderPalette.defaults {
        didSet { savePlaceholderPalette() }
    }
    @Published var placeholderActiveIndex = 1
    @Published var placeholderEditingIndex: Int?

    // 版本树界面状态
    @Published var selectedFoldIDs: Set<Int> = []
    @Published var expandedGroups: Set<Int> = []

    // 弹窗
    @Published var sheet: LibrarySheet?
    @Published var folderName = ""
    @Published var branchName = ""
    @Published var branchTargetID: Int?
    @Published var renamedBranchID: Int?
    @Published var pendingRoute: PendingRoute?
    @Published var showRouteChoice = false
    @Published var commitThenRoute = false
    @Published var versionName = ""
    @Published var commitSummary = ""
    @Published var commitDetails = ""
    @Published var errorMessage: String?
    @Published var confirmPurgePromptID: Int?
    @Published var confirmPurgeRevisionID: Int?
    @Published var confirmDeleteFolder = false
    @Published var confirmPurgeAllTrash = false
    @Published var confirmPurgeFolderID: Int?

    // 布局
    @Published var sidebarWidth: CGFloat = 200 {
        didSet { UserDefaults.standard.set(Double(sidebarWidth), forKey: Self.sidebarWidthKey) }
    }
    @Published var historyWidth: CGFloat = 260 {
        didSet { UserDefaults.standard.set(Double(historyWidth), forKey: Self.historyWidthKey) }
    }
    @Published var workbenchSourceWidth: CGFloat = 420 {
        didSet { UserDefaults.standard.set(Double(workbenchSourceWidth), forKey: Self.workbenchWidthKey) }
    }

    // 工作台
    @Published var workbench = WorkbenchState() {
        didSet { if workbench != oldValue { scheduleWorkbenchSave() } }
    }
    @Published var workbenchMode = false
    @Published var workbenchUndo: [WorkbenchState] = []
    @Published var selectedWorkbenchID: UUID?
    @Published var showSaveWorkbench = false
    @Published var workbenchTitle = ""
    @Published var workbenchTags = ""
    @Published var workbenchFolderID: Int?
    @Published var workbenchSavedID: Int?
    private var workbenchSaveTask: Task<Void, Never>?

    private var storeCancellable: AnyCancellable?
    private var metadataSaveTask: Task<Void, Never>?
    private var isLoadingPrompt = false

    static let placeholderPaletteKey = "PromptShelf.placeholderPalette"
    private static let sidebarWidthKey = "PromptShelf.sidebarWidth"
    private static let historyWidthKey = "PromptShelf.historyWidth"
    private static let workbenchWidthKey = "PromptShelf.workbenchSourceWidth"
    private static let tagPanelHeightKey = "PromptShelf.tagPanelHeight"

    init(store: LibraryStore) {
        self.store = store
        self.placeholderPalette = Self.loadPlaceholderPalette()
        self.workbench = (try? store.loadWorkbench()) ?? WorkbenchState()
        self.expandedFolders = Set(store.folders.map(\.id))
        self.sidebarWidth = Self.savedWidth(Self.sidebarWidthKey, fallback: 200)
        self.historyWidth = Self.savedWidth(Self.historyWidthKey, fallback: 260)
        self.workbenchSourceWidth = Self.savedWidth(Self.workbenchWidthKey, fallback: 420)
        self.tagPanelHeight = Self.savedWidth(Self.tagPanelHeightKey, fallback: 150)
        // 视图只观察本对象；持久数据变化时转发，避免只改 store 的操作不刷新界面。
        storeCancellable = store.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    // MARK: - 派生状态

    var selectedPrompt: Prompt? { store.prompts.first { $0.id == promptID } }
    var selectedRevision: Revision? { store.revisions.first { $0.id == revisionID } }

    var revisionParent: Revision? {
        guard let parentID = selectedRevision?.parentID else { return nil }
        return store.revisions.first { $0.id == parentID }
    }

    var draftDiffersFromBase: Bool {
        guard let prompt = selectedPrompt else { return false }
        guard let base = store.revisions.first(where: { $0.id == prompt.baseID }) else {
            return title != "未命名提示词" || !draftBody.isEmpty || !tags.isEmpty || !placeholderStyles.isEmpty
        }
        return title != base.title || draftBody != base.body || TagText.normalized(tags) != base.tags
            || placeholderStyles != base.placeholderStyles
    }

    var hasChanges: Bool {
        guard let prompt = selectedPrompt else { return false }
        return prompt.title != title
            || prompt.body != draftBody || prompt.tags != TagText.normalized(tags)
            || prompt.placeholderStyles != placeholderStyles
    }

    var isFiltering: Bool { !search.isEmpty || !selectedTags.isEmpty }

    func matchesFilter(_ prompt: Prompt) -> Bool {
        guard prompt.deletedAt == nil else { return false }
        if !selectedTags.isEmpty {
            let tags = Set(TagText.list(prompt.tags))
            if tags.isDisjoint(with: selectedTags) { return false }
        }
        if !search.isEmpty {
            return [prompt.title, prompt.body, prompt.tags].contains {
                $0.localizedCaseInsensitiveContains(search)
            }
        }
        return true
    }

    var visiblePrompts: [Prompt] { store.prompts.filter(matchesFilter) }

    var rootFolders: [Folder] {
        let roots = store.folders.filter { $0.parentID == nil }
        return isFiltering ? roots.filter(folderMatches) : roots
    }

    func childFolders(of folderID: Int) -> [Folder] {
        store.folders.filter { $0.parentID == folderID }
    }

    /// 文件夹下按当前搜索与标签筛选过的提示词。
    func prompts(in folderID: Int?) -> [Prompt] {
        store.prompts
            .filter { $0.folderID == folderID && matchesFilter($0) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func folderMatches(_ folder: Folder) -> Bool {
        if !prompts(in: folder.id).isEmpty { return true }
        return childFolders(of: folder.id).contains(where: folderMatches)
    }

    func hasChildren(_ folder: Folder) -> Bool {
        if isFiltering { return folderMatches(folder) }
        return !childFolders(of: folder.id).isEmpty || !prompts(in: folder.id).isEmpty
    }

    struct TagSummary: Identifiable, Hashable {
        let name: String
        let count: Int
        var id: String { name }
    }

    var tagSummaries: [TagSummary] {
        var counts: [String: Int] = [:]
        for prompt in store.prompts where prompt.deletedAt == nil {
            for tag in Set(TagText.list(prompt.tags)) {
                counts[tag, default: 0] += 1
            }
        }
        return counts.map { TagSummary(name: $0.key, count: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func toggleTag(_ tag: String) {
        if selectedTags.contains(tag) { selectedTags.remove(tag) }
        else { selectedTags.insert(tag) }
    }

    func clearTagFilter() {
        selectedTags.removeAll()
    }

    var removeVersionReason: String? {
        guard let promptID else { return "请先选择提示词" }
        return store.removeVersionEligibility(promptID: promptID, revisionID: selectedRevision?.id ?? selectedPrompt?.baseID)
    }

    var foldReason: String? {
        guard let promptID else { return "请先选择提示词" }
        return store.foldEligibility(promptID: promptID, ids: Array(selectedFoldIDs))
    }

    /// 框选里常常会带上起点、分叉点、末端或当前工作点。
    /// 这里在不改动这些锚点的前提下，找出最长的一段可以折叠的连续版本。
    var foldableSelection: [Int] {
        guard let promptID, selectedFoldIDs.count >= 2 else { return [] }
        let selected = selectedFoldIDs.compactMap { id in store.revisions.first { $0.id == id } }
        let branches = store.branches.sorted { a, b in
            if a.originID == nil { return true }
            if b.originID == nil { return false }
            return a.id < b.id
        }
        for branch in branches {
            let nodes = selected.filter { $0.branchID == branch.id }.sorted { $0.number < $1.number }
            guard nodes.count >= 2 else { continue }
            var runs: [[Revision]] = []
            var run: [Revision] = []
            for node in nodes {
                if let last = run.last, node.parentID != last.id {
                    if run.count >= 2 { runs.append(run) }
                    run = []
                }
                run.append(node)
            }
            if run.count >= 2 { runs.append(run) }
            for run in runs {
                for length in stride(from: run.count, through: 2, by: -1) {
                    for start in 0...(run.count - length) {
                        let ids = run[start..<(start + length)].map(\.id)
                        if store.foldEligibility(promptID: promptID, ids: ids) == nil {
                            return ids
                        }
                    }
                }
            }
        }
        return []
    }

    var commitButtonDisabled: Bool {
        commitSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - 选择与草稿

    func selectPrompt(_ id: Int?) {
        revisionID = nil
        isComparingRevision = false
        expandedGroups.removeAll()
        selectedFoldIDs.removeAll()
        commitThenRoute = false
        perform { try store.loadRevisions(for: id) }
        isLoadingPrompt = true
        defer { isLoadingPrompt = false }
        if let prompt = store.prompts.first(where: { $0.id == id }) {
            title = prompt.title
            draftBody = prompt.body
            tags = prompt.tags
            summary = prompt.summary
            author = prompt.author
            placeholderStyles = prompt.placeholderStyles
        } else {
            title = ""
            draftBody = ""
            tags = ""
            summary = ""
            author = ""
            placeholderStyles = []
        }
    }

    func choosePrompt(_ id: Int) {
        saveMetadataNow()
        if hasChanges && !saveDraft() { return }
        promptID = id
        let folder = store.prompts.first(where: { $0.id == id })?.folderID
        folderID = folder
        revealFolder(folder)
    }

    func revealFolder(_ id: Int?) {
        var current = id
        while let folderID = current, let folder = store.folders.first(where: { $0.id == folderID }) {
            expandedFolders.insert(folderID)
            current = folder.parentID
        }
    }

    func chooseRevision(_ revision: Revision) {
        if hasChanges && !saveDraft() { return }
        selectedFoldIDs.removeAll()
        revisionID = revision.id
        if revision.parentID == nil || revisionParent == nil {
            isComparingRevision = false
        }
    }

    func createPrompt() {
        saveMetadataNow()
        if hasChanges && !saveDraft() { return }
        let target = folderID
        perform {
            let id = try store.createDraftPrompt(folderID: target)
            search = ""
            if let target { expandedFolders.insert(target) }
            promptID = id
        }
    }

    func createPrompt(in folderID: Int?) {
        self.folderID = folderID
        createPrompt()
    }

    @discardableResult
    func saveDraft() -> Bool {
        guard let promptID else { return false }
        if let prompt = selectedPrompt, prompt.summary != summary || prompt.author != author {
            saveMetadataNow()
        }
        do {
            try store.saveDraft(promptID: promptID, title: title, body: draftBody, tags: tags,
                                styles: placeholderStyles)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func commitVersion() -> Bool {
        guard let promptID else { return false }
        saveMetadataNow()
        do {
            _ = try store.commit(promptID: promptID, versionName: versionName,
                                 summary: commitSummary, details: commitDetails)
            versionName = ""
            commitSummary = ""
            commitDetails = ""
            selectPrompt(promptID)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func autoSaveTick() {
        if hasChanges { _ = saveDraft() }
    }

    func flush() {
        saveMetadataNow()
        if hasChanges { _ = saveDraft() }
        saveWorkbenchNow()
    }

    // MARK: - 版本导航

    func requestRoute(_ route: PendingRoute) {
        if hasChanges && !saveDraft() { return }
        pendingRoute = route
        if draftDiffersFromBase { showRouteChoice = true }
        else { completeRoute() }
    }

    func completeRoute() {
        guard let route = pendingRoute, let promptID else { return }
        saveMetadataNow()
        perform {
            switch route {
            case .revision(let id): try store.checkout(promptID: promptID, revisionID: id)
            case .branch(let id): try store.switchBranch(promptID: promptID, branchID: id)
            case .newBranch(let id, let name): _ = try store.newBranch(promptID: promptID, from: id, name: name)
            case .removeVersion(let id): try store.removeVersion(promptID: promptID, revisionID: id)
            }
            pendingRoute = nil
            showRouteChoice = false
            selectPrompt(promptID)
        }
    }

    func discardRouteChanges() {
        completeRoute()
    }

    func cancelRoute() {
        pendingRoute = nil
        showRouteChoice = false
    }

    func checkoutMainLine() {
        guard let main = store.branches.first(where: { $0.originID == nil }) else { return }
        requestRoute(.branch(main.id))
    }

    func showNewBranch(from revisionID: Int) {
        branchTargetID = revisionID
        branchName = ""
        sheet = .newBranch
    }

    // MARK: - 版本树操作

    func foldSelectedNodes() {
        guard let promptID, foldReason == nil else { return }
        perform {
            try store.fold(promptID: promptID, ids: Array(selectedFoldIDs))
            selectedFoldIDs.removeAll()
        }
    }

    func foldSelection(_ ids: [Int]) {
        guard let promptID, ids.count >= 2 else { return }
        perform {
            try store.fold(promptID: promptID, ids: ids)
            selectedFoldIDs.removeAll()
        }
    }

    func unfold(_ group: FoldGroup) {
        perform {
            try store.unfold(group.id, promptID: group.promptID)
            expandedGroups.remove(group.id)
            selectedFoldIDs.removeAll()
        }
    }

    func archive(_ node: Revision) {
        perform { try store.archive(node.id, promptID: node.promptID) }
    }

    func unarchive(_ node: Revision) {
        perform { try store.unarchive(node.id, promptID: node.promptID) }
    }

    func requestPurgeArchived(_ node: Revision) {
        confirmPurgeRevisionID = node.id
    }

    func purgeArchivedRevision(_ id: Int) {
        guard let promptID else { return }
        perform {
            try store.purgeArchivedRevision(promptID: promptID, revisionID: id)
            selectedFoldIDs.remove(id)
            if revisionID == id { revisionID = nil }
        }
        confirmPurgeRevisionID = nil
    }

    func toggleGroup(_ id: Int) {
        if expandedGroups.contains(id) { expandedGroups.remove(id) }
        else { expandedGroups.insert(id) }
    }

    // MARK: - 弹窗

    func confirmSheet() {
        guard let kind = sheet else { return }
        switch kind {
        case .commit:
            let routeAfterCommit = commitThenRoute
            if saveDraft() && commitVersion() {
                sheet = nil
                if routeAfterCommit { completeRoute() }
            }
        case .newFolder:
            let parent = folderID
            perform {
                let newID = try store.addFolder(name: folderName, parentID: parent)
                if let parent { expandedFolders.insert(parent) }
                expandedFolders.insert(newID)
                folderID = newID
                sheet = nil
            }
        case .renameFolder:
            if let folderID {
                perform { try store.renameFolder(folderID, name: folderName); sheet = nil }
            }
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

    func cancelSheet() {
        sheet = nil
        if pendingRoute != nil || commitThenRoute {
            pendingRoute = nil
            commitThenRoute = false
        }
    }

    func sheetConfirmDisabled(_ kind: LibrarySheet) -> Bool {
        switch kind {
        case .commit: commitButtonDisabled
        case .newFolder, .renameFolder: folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .newBranch, .renameBranch: branchName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    // MARK: - 标签与元数据

    var tagList: [String] { TagText.list(tags) }

    func addTag(_ value: String) {
        let tag = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "，")
        guard !tag.isEmpty, !tagList.contains(tag) else { return }
        tags = (tagList + [tag]).joined(separator: ", ")
        _ = saveDraft()
    }

    func removeTag(_ tag: String) {
        tags = tagList.filter { $0 != tag }.joined(separator: ", ")
        _ = saveDraft()
    }

    func scheduleMetadataSave() {
        guard let id = promptID, !isLoadingPrompt else { return }
        let summary = self.summary
        let author = self.author
        metadataSaveTask?.cancel()
        metadataSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            do {
                try store.saveMetadata(promptID: id, summary: summary, author: author)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func saveMetadataNow() {
        metadataSaveTask?.cancel()
        metadataSaveTask = nil
        guard let id = promptID else { return }
        do { try store.saveMetadata(promptID: id, summary: summary, author: author) }
        catch { errorMessage = error.localizedDescription }
    }

    // MARK: - 工作台

    func fillFirstEmptyModule(with prompt: Prompt) {
        guard let empty = workbench.modules.first(where: { $0.body.isEmpty && $0.sourceID == nil }) else {
            errorMessage = "请先在工作台新增空模块"
            return
        }
        var next = workbench
        if next.fill(empty.id, from: prompt) {
            changeWorkbench(next)
            selectedWorkbenchID = empty.id
        }
    }


    func setWorkbenchMode(_ value: Bool) {
        if value, hasChanges, !saveDraft() { return }
        if !value { saveWorkbenchNow() }
        workbenchMode = value
    }

    func changeWorkbench(_ next: WorkbenchState) {
        guard next != workbench else { return }
        workbenchUndo.append(workbench)
        workbench = next
        saveWorkbenchNow()
    }

    func undoWorkbench() {
        guard let previous = workbenchUndo.popLast() else { return }
        workbench = previous
        saveWorkbenchNow()
    }

    func presentSaveWorkbench() {
        workbenchFolderID = folderID
        showSaveWorkbench = true
    }

    func saveWorkbenchNow() {
        workbenchSaveTask?.cancel()
        do { try store.saveWorkbench(workbench) }
        catch { errorMessage = error.localizedDescription }
    }

    func saveWorkbenchAsPrompt() {
        do {
            let id = try store.saveWorkbenchAsPrompt(workbench, title: workbenchTitle,
                                                     tags: workbenchTags, folderID: workbenchFolderID)
            workbenchSavedID = id
            showSaveWorkbench = false
            workbenchTitle = ""
            workbenchTags = ""
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func scheduleWorkbenchSave() {
        workbenchSaveTask?.cancel()
        workbenchSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { saveWorkbenchNow() }
        }
    }

    // MARK: - 工具

    private static func savedWidth(_ key: String, fallback: CGFloat) -> CGFloat {
        let value = UserDefaults.standard.double(forKey: key)
        return value > 0 ? CGFloat(value) : fallback
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func perform(_ action: () throws -> Void) {
        do { try action() } catch { errorMessage = error.localizedDescription }
    }
}