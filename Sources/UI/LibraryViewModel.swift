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
    @Published var folderID: Int? {
        didSet { if folderID != oldValue, folderID != nil { showingTrash = false } }
    }
    @Published var promptID: Int? {
        didSet { if promptID != oldValue { selectPrompt(promptID) } }
    }
    @Published var revisionID: Int?
    @Published var search = ""
    @Published var showingTrash = false {
        didSet { if showingTrash != oldValue { promptID = nil } }
    }

    // 草稿编辑
    @Published var title = ""
    @Published var draftBody = ""
    @Published var tags = ""
    @Published var placeholderStyles: [PlaceholderStyle] = []
    @Published var placeholderInsertion: PlaceholderInsertion?
    @Published var placeholderLabel = ""
    @Published var placeholderColor = Color(red: 0.91, green: 0.64, blue: 0.23)
    @Published var showPlaceholderPopover = false
    @Published var favoriteColors: [String]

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
    @Published var confirmDeleteFolder = false

    // 布局
    @Published var libraryVisible = true
    @Published var historyVisible = true
    @Published var historyWidth: CGFloat = 260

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

    private static let favoriteColorsKey = "placeholderFavoriteColors"
    private static let defaultColors = ["#E8A23A", "#5DADE2", "#66BB88", "#BF85D5", "#E87686"]

    init(store: LibraryStore) {
        self.store = store
        self.favoriteColors = Self.loadFavoriteColors()
        self.workbench = (try? store.loadWorkbench()) ?? WorkbenchState()
        // 视图只观察本对象；持久数据变化时转发，避免只改 store 的操作不刷新界面。
        storeCancellable = store.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    // MARK: - 派生状态

    var selectedPrompt: Prompt? { store.prompts.first { $0.id == promptID } }
    var selectedRevision: Revision? { store.revisions.first { $0.id == revisionID } }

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

    var visiblePrompts: [Prompt] {
        store.prompts.filter { prompt in
            (showingTrash ? prompt.deletedAt != nil : prompt.deletedAt == nil)
                && (showingTrash || folderID == nil || prompt.folderID == folderID)
                && (search.isEmpty || [prompt.title, prompt.body, prompt.tags].contains {
                    $0.localizedCaseInsensitiveContains(search)
                })
        }
    }

    var removeVersionReason: String? {
        guard let promptID else { return "请先选择提示词" }
        return store.removeVersionEligibility(promptID: promptID, revisionID: selectedRevision?.id ?? selectedPrompt?.baseID)
    }

    var foldReason: String? {
        guard let promptID else { return "请先选择提示词" }
        return store.foldEligibility(promptID: promptID, ids: Array(selectedFoldIDs))
    }

    var commitButtonDisabled: Bool {
        commitSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - 选择与草稿

    func selectPrompt(_ id: Int?) {
        revisionID = nil
        expandedGroups.removeAll()
        selectedFoldIDs.removeAll()
        commitThenRoute = false
        perform { try store.loadRevisions(for: id) }
        if let prompt = store.prompts.first(where: { $0.id == id }) {
            title = prompt.title
            draftBody = prompt.body
            tags = prompt.tags
            placeholderStyles = prompt.placeholderStyles
        } else {
            title = ""
            draftBody = ""
            tags = ""
            placeholderStyles = []
        }
    }

    func choosePrompt(_ id: Int) {
        if hasChanges && !saveDraft() { return }
        promptID = id
    }

    func chooseRevision(_ revision: Revision) {
        if hasChanges && !saveDraft() { return }
        selectedFoldIDs.removeAll()
        revisionID = revision.id
    }

    func createPrompt() {
        if hasChanges && !saveDraft() { return }
        perform {
            let id = try store.createDraftPrompt(folderID: folderID)
            search = ""
            promptID = id
        }
    }

    @discardableResult
    func saveDraft() -> Bool {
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

    @discardableResult
    func commitVersion() -> Bool {
        guard let promptID else { return false }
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

    func toggleGroup(_ id: Int) {
        if expandedGroups.contains(id) { expandedGroups.remove(id) }
        else { expandedGroups.insert(id) }
    }

    // MARK: - 垃圾桶与文件夹

    func trashPrompt(_ id: Int) {
        if promptID == id && hasChanges && !saveDraft() { return }
        perform {
            try store.trashPrompt(id)
            if promptID == id { promptID = nil }
        }
    }

    func restorePrompt(_ id: Int) {
        perform {
            try store.restorePrompt(id)
            if promptID == id { promptID = nil }
        }
    }

    func purgePrompt(_ id: Int) {
        perform {
            try store.deletePrompt(id)
            if promptID == id { promptID = nil }
            confirmPurgePromptID = nil
        }
    }

    func movePrompt(_ id: Int, to folderID: Int?) {
        perform { try store.movePrompt(id, to: folderID) }
    }

    func deleteSelectedFolder() {
        guard let folderID else { return }
        perform {
            try store.deleteFolder(folderID)
            self.folderID = nil
        }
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
            perform {
                folderID = try store.addFolder(name: folderName, parentID: folderID)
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

    // MARK: - 工作台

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

    // MARK: - 占位符

    func insertPlaceholder() {
        let label = placeholderLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        placeholderInsertion = PlaceholderInsertion(label: label, color: colorHex(placeholderColor))
        showPlaceholderPopover = false
    }

    func rememberColor(_ color: Color) {
        let hex = colorHex(color)
        favoriteColors = Array(([hex] + favoriteColors.filter { $0 != hex }).prefix(5))
        if let data = try? JSONEncoder().encode(favoriteColors) {
            UserDefaults.standard.set(String(decoding: data, as: UTF8.self), forKey: Self.favoriteColorsKey)
        }
    }

    private static func loadFavoriteColors() -> [String] {
        guard let json = UserDefaults.standard.string(forKey: favoriteColorsKey),
              let decoded = try? JSONDecoder().decode([String].self, from: Data(json.utf8)),
              !decoded.isEmpty else { return defaultColors }
        return decoded
    }

    // MARK: - 工具

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func perform(_ action: () throws -> Void) {
        do { try action() } catch { errorMessage = error.localizedDescription }
    }
}