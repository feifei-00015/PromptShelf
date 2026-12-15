import AppKit
import Combine
import SwiftUI

enum LibrarySheet: Identifiable {
    case newFolder, renameFolder, renamePrompt, newBranch, commit, renameRevision, mergeRevision

    var id: Int {
        switch self {
        case .newFolder: 0
        case .renameFolder: 1
        case .newBranch: 2
        case .commit: 4
        case .renameRevision: 5
        case .mergeRevision: 6
        case .renamePrompt: 7
        }
    }

    var title: String {
        switch self {
        case .newFolder: "新建文件夹"
        case .renameFolder: "重命名文件夹"
        case .newBranch: "新建分支"
        case .commit: "提交版本"
        case .renameRevision: "重命名节点版本"
        case .renamePrompt: "重命名提示词"
        case .mergeRevision: "合并分支"
        }
    }
}

enum PendingRoute {
    case revision(Int)
    case newBranch(Int, String)
}

private enum SyncWorkerGate {
    static let lock = NSLock()
    static var running = false

    static func begin() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !running else { return false }
        running = true
        return true
    }

    static func end() {
        lock.lock()
        running = false
        lock.unlock()
    }
}

private struct SyncWorkResult {
    let status: SyncFolderStatus?
    let incoming: [SyncIncoming]
    let applied: Bool
    let pending: FullSnapshotInfo?
}

private struct SyncWorkFailure: Error {
    let underlying: Error
    let status: SyncFolderStatus
}

/// 界面状态与用户操作。持久数据由 `LibraryStore` 持有，这里只保存选择、草稿输入与弹窗状态。
final class LibraryViewModel: ObservableObject {
    let store: LibraryStore

    // 导航
    @Published var folderID: Int?
    @Published var search = ""
    @Published var expandedFolders: Set<Int> = []
    @Published var tagsVisible = false
    @Published var trashExpanded = false
    @Published var tagPanelHeight: CGFloat = 150 {
        didSet { UserDefaults.standard.set(Double(tagPanelHeight), forKey: Self.tagPanelHeightKey) }
    }
    @Published var selectedTags: Set<String> = []

    // 多窗格编辑：每个会话拥有独立的草稿、版本选择和弹窗状态。
    @Published var sessions: [EditorSession] = []
    @Published var activeSessionID: UUID?

    // 全局占位符调色板（所有窗格共享）
    @Published var placeholderPalette: [String] = PlaceholderPalette.defaults {
        didSet { savePlaceholderPalette() }
    }
    @Published var placeholderActiveIndex = 1
    @Published var placeholderEditingIndex: Int?

    // 文件夹弹窗（提示词弹窗由各自的 EditorSession 持有）
    @Published var folderSheet: LibrarySheet?
    @Published var folderName = ""
    @Published var promptName = ""
    @Published var renamingPromptID: Int?
    @Published var errorMessage: String?
    @Published var syncMessage: String?
    @Published var syncEnabled = false
    @Published var syncStatus: SyncFolderStatus?
    @Published var syncHasAttention = false
    @Published var syncIncoming: [SyncIncoming] = []
    @Published var syncPendingSnapshot: FullSnapshotInfo?
    private var syncRunning = false
    private var syncRetryPending = false
    private var syncStartedAt = Date.distantPast
    private var syncFailures = 0
    private var nextSyncAttempt = Date.distantPast
    @Published var confirmPurgePromptID: Int?
    @Published var confirmDeleteFolder = false
    @Published var confirmPurgeAllTrash = false
    @Published var confirmPurgeFolderID: Int?

    // 布局
    @Published var sidebarWidth: CGFloat = 200 {
        didSet { UserDefaults.standard.set(Double(sidebarWidth), forKey: Self.sidebarWidthKey) }
    }
    @Published var historyWidth: CGFloat = FunctionPanelMetrics.defaultPanelWidth {
        didSet { UserDefaults.standard.set(Double(historyWidth), forKey: Self.historyWidthKey) }
    }
    /// 工作台完全在右侧功能区里工作，宽度和版本树分开记。
    @Published var workbenchPanelWidth: CGFloat = FunctionPanelMetrics.defaultPanelWidth {
        didSet { UserDefaults.standard.set(Double(workbenchPanelWidth), forKey: Self.workbenchPanelWidthKey) }
    }

    // 快捷球：全局快捷键唤出、点击栏位复制提示词。
    @Published var quickBall = QuickBallSettings() {
        didSet {
            guard quickBall != oldValue else { return }
            saveQuickBall()
            quickBallController.syncHotKey()
        }
    }
    /// 快捷键注册失败（被占用等）时的提示，为空表示正常。
    @Published var quickBallHotkeyError: String?

    // 右侧功能区：nil 表示显示“选择工作区”页面；折叠后缩成只有图标的竖栏。
    @Published var functionPage: FunctionPanelPage?
    @Published private var widePanelCollapsed = false
    @Published private var compactPanelCollapsed: Bool?
    var compactLayout: Bool { compactPanelCollapsed != nil }

    var functionPanelCollapsed: Bool {
        get { compactPanelCollapsed ?? widePanelCollapsed }
        set {
            if compactLayout {
                compactPanelCollapsed = newValue
            } else {
                widePanelCollapsed = newValue
                UserDefaults.standard.set(newValue, forKey: Self.functionPanelCollapsedKey)
            }
        }
    }

    func updateWindowLayout(width: CGFloat, screenWidth: CGFloat) {
        let compact = width <= max(980, screenWidth / 2 + 12)
        guard compact != compactLayout else { return }
        compactPanelCollapsed = compact ? true : nil
    }
    @Published var detachedFunctionPages: Set<FunctionPanelPage> = []
    /// 曾经以独立窗口打开过的页面。下次单击时继续用窗口打开，并记住上次的位置；
    /// 重新嵌入右侧后清除。
    @Published var preferredWindowPages: Set<FunctionPanelPage> = [] {
        didSet { savePreferredWindowPages() }
    }
    @Published var functionDropHighlight = false
    lazy var functionWindows = DetachedFunctionWindowManager(model: self)
    lazy var workbenchPreviewWindow = WorkbenchPreviewWindowManager()
    lazy var quickBallController = QuickBallController(model: self)

    // 工作台
    @Published var workbench = WorkbenchState() {
        didSet { if workbench != oldValue { scheduleWorkbenchSave() } }
    }
    /// 工作台是否正嵌在右侧功能区。等价于 `functionPage == .workbench`，
    /// 不再单独存一份状态，避免两处不同步。
    var workbenchMode: Bool { functionPage == .workbench }
    @Published var workbenchPreviewOpen = false
    @Published var workbenchUndo: [WorkbenchState] = []
    @Published var selectedWorkbenchIDs: Set<UUID> = []
    @Published var editingWorkbenchIDs: Set<UUID> = []
    @Published var showSaveWorkbench = false
    @Published var workbenchTitle = ""
    @Published var workbenchTags = ""
    @Published var workbenchFolderID: Int?
    @Published var workbenchSavedID: Int?
    private var workbenchSaveTask: Task<Void, Never>?

    private var storeCancellable: AnyCancellable?
    private var activeSessionCancellable: AnyCancellable?

    static let placeholderPaletteKey = "PromptShelf.placeholderPalette"
    private static let sidebarWidthKey = "PromptShelf.sidebarWidth"
    private static let historyWidthKey = "PromptShelf.historyWidth"
    private static let workbenchPanelWidthKey = "PromptShelf.workbenchPanelWidth"
    private static let tagPanelHeightKey = "PromptShelf.tagPanelHeight"
    private static let functionPanelCollapsedKey = "PromptShelf.functionPanelCollapsed"
    private static let preferredWindowPagesKey = "PromptShelf.functionPreferredWindows"
    private static let syncEnabledKey = "PromptShelf.syncEnabled"
    private static let windowFrameKeyPrefix = "PromptShelf.functionWindowFrame."

    init(store: LibraryStore) {
        self.store = store
        self.placeholderPalette = Self.loadPlaceholderPalette()
        self.workbench = (try? store.loadWorkbench()) ?? WorkbenchState()
        self.quickBall = (try? store.loadQuickBall()) ?? QuickBallSettings()
        self.syncEnabled = UserDefaults.standard.bool(forKey: Self.syncEnabledKey)
        self.expandedFolders = Set(store.folders.map(\.id))
        self.sidebarWidth = Self.savedWidth(Self.sidebarWidthKey, fallback: 200)
        self.historyWidth = Self.savedWidth(Self.historyWidthKey, fallback: FunctionPanelMetrics.defaultPanelWidth)
        self.workbenchPanelWidth = Self.savedWidth(Self.workbenchPanelWidthKey, fallback: FunctionPanelMetrics.defaultPanelWidth)
        self.tagPanelHeight = Self.savedWidth(Self.tagPanelHeightKey, fallback: 150)
        self.widePanelCollapsed = UserDefaults.standard.bool(forKey: Self.functionPanelCollapsedKey)
        self.preferredWindowPages = Self.loadPreferredWindowPages()
        // 视图只观察本对象；持久数据变化时转发，避免只改 store 的操作不刷新界面。
        storeCancellable = store.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        // 启动时就注册全局快捷键，不必先打开设置页。
        quickBallController.start()
        // 旧版本把已进垃圾桶的提示词留在快捷栏位里；启动时清理成未设置。
        pruneQuickBallSlots()
    }

    // MARK: - 窗格协调

    var activeSession: EditorSession? {
        guard let activeSessionID else { return nil }
        return sessions.first { $0.id == activeSessionID }
    }

    var promptID: Int? {
        get { activeSession?.promptID }
        set { openPrompt(newValue) }
    }

    private func makeSession(promptID: Int) -> EditorSession {
        EditorSession(store: store, promptID: promptID) { [weak self] message in
            self?.errorMessage = message
        }
    }

    /// 程序化打开（测试与内部恢复用）：没有就新增一个窗格，已有就激活。
    func openPrompt(_ id: Int?) {
        guard let id else {
            activeSessionID = nil
            activeSessionCancellable = nil
            return
        }
        if let existing = sessions.first(where: { $0.promptID == id }) {
            activateSession(existing)
            return
        }
        let session = makeSession(promptID: id)
        sessions.append(session)
        activateSession(session)
    }

    /// 正常点击：单开。已有窗格就激活；否则替换当前活跃窗格的内容，不新增窗格。
    /// 只有拖到窗格之间的分隔条才会多开。
    func choosePrompt(_ id: Int) {
        // 垃圾桶里的提示词不可打开：否则它会成为「新建提示词」的目标文件夹，
        // 新建出来的条目既不在树里也不在垃圾桶里。
        guard let prompt = store.prompts.first(where: { $0.id == id }), prompt.deletedAt == nil else { return }
        if let existing = sessions.first(where: { $0.promptID == id }) {
            activateSession(existing)
            return
        }
        guard let active = activeSession,
              let index = sessions.firstIndex(where: { $0.id == active.id }) else {
            openPrompt(id)
            return
        }
        active.saveMetadataNow()
        active.autoSaveTick()
        let session = makeSession(promptID: id)
        sessions[index] = session
        activateSession(session)
    }

    /// 把提示词拖到某个分隔条：在该位置拆出一个新窗格；已打开则移动并激活。
    func splitPrompt(_ promptID: Int, at gutterIndex: Int) {
        if let existing = sessions.first(where: { $0.promptID == promptID }) {
            moveSession(existing.id, to: gutterIndex)
            activateSession(existing)
            return
        }
        let session = makeSession(promptID: promptID)
        let target = min(max(0, gutterIndex), sessions.count)
        sessions.insert(session, at: target)
        activateSession(session)
    }

    /// 拖动窗格顶部手柄后，按分隔条位置调整左右顺序。
    func moveSession(_ id: UUID, to gutterIndex: Int) {
        guard let current = sessions.firstIndex(where: { $0.id == id }) else { return }
        var target = min(max(0, gutterIndex), sessions.count)
        let session = sessions.remove(at: current)
        if current < target { target -= 1 }
        target = min(max(0, target), sessions.count)
        sessions.insert(session, at: target)
    }

    func activateSession(_ session: EditorSession) {
        if let old = activeSession, old.id != session.id {
            old.saveMetadataNow()
            old.autoSaveTick()
        }
        activeSessionID = session.id
        activeSessionCancellable = session.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        session.activate()
        folderID = session.selectedPrompt?.folderID
        revealFolder(folderID)
        // 第一次打开提示词时沿用原来的习惯直接显示版本树；如果用户把右侧
        // 折叠了，或者版本树已经在独立窗口里，就不要强行展开或重复打开。
        if functionPage == nil,
           !functionPanelCollapsed,
           !workbenchMode,
           !detachedFunctionPages.contains(.versionTree),
           !preferredWindowPages.contains(.versionTree) {
            functionPage = .versionTree
        }
        objectWillChange.send()
    }

    func closeSession(_ session: EditorSession) {
        session.flush()
        let wasActive = activeSessionID == session.id
        sessions.removeAll { $0.id == session.id }
        if wasActive {
            activeSessionID = nil
            activeSessionCancellable = nil
            if let next = sessions.last {
                activateSession(next)
            } else {
                showWorkspaceChooserIfNeeded()
            }
        }
    }

    func closeSessions(forPromptID id: Int) {
        let closing = sessions.filter { $0.promptID == id }
        guard !closing.isEmpty else { return }
        for session in closing { session.flush() }
        let wasActive = closing.contains { $0.id == activeSessionID }
        sessions.removeAll { $0.promptID == id }
        if wasActive {
            activeSessionID = nil
            activeSessionCancellable = nil
            if let next = sessions.last {
                activateSession(next)
            } else {
                showWorkspaceChooserIfNeeded()
            }
        }
    }

    /// 最后一个提示词窗格关闭后回到“选择工作区”；折叠状态保持不动。
    private func showWorkspaceChooserIfNeeded() {
        guard !workbenchMode, functionPage == .versionTree else { return }
        functionPage = nil
    }

    /// 永久删除提示词或清空垃圾桶后，关掉已经不存在的窗格。
    func reconcileSessions() {
        let existing = Set(store.prompts.map(\.id))
        let missingPromptIDs = Set(sessions.map(\.promptID).filter { !existing.contains($0) })
        for id in missingPromptIDs { closeSessions(forPromptID: id) }
        pruneQuickBallSlots()
    }

    // MARK: - 全局派生状态

    var selectedPrompt: Prompt? { activeSession?.selectedPrompt }
    var selectedRevision: Revision? { activeSession?.selectedRevision }

    var baseRevision: Revision? { activeSession?.baseRevision }
    var baseRevisionLocked: Bool { activeSession?.baseRevisionLocked ?? false }

    func isBranchTip(_ revision: Revision) -> Bool {
        activeSession?.isBranchTip(revision) ?? false
    }

    func canEditRevision(_ revision: Revision) -> Bool {
        activeSession?.canEditRevision(revision) ?? false
    }

    var isEditingDraft: Bool { activeSession?.isEditingDraft ?? true }
    var baseRevisionEditable: Bool { activeSession?.baseRevisionEditable ?? true }
    var revisionParent: Revision? { activeSession?.revisionParent }
    var draftDiffersFromBase: Bool { activeSession?.draftDiffersFromBase ?? false }
    var hasChanges: Bool { activeSession?.hasChanges ?? false }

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

    var foldReason: String? { activeSession?.foldReason }
    var foldableSelection: [Int] { activeSession?.foldableSelection ?? [] }
    var commitButtonDisabled: Bool { activeSession?.commitButtonDisabled ?? true }
    var mergeSourceRevision: Revision? { activeSession?.mergeSourceRevision }
    var mergeTargetBranches: [PromptBranch] { activeSession?.mergeTargetBranches ?? [] }

    func branchDisplayName(_ branch: PromptBranch) -> String {
        activeSession?.branchDisplayName(branch) ?? branch.name
    }

    func branchName(for branchID: Int?) -> String {
        activeSession?.branchName(for: branchID) ?? AppLocalization.string("分支")
    }

    func versionLabel(_ revision: Revision) -> String {
        activeSession?.versionLabel(revision) ?? "v\(revision.number)"
    }

    func branchTipLabel(_ branch: PromptBranch) -> String {
        activeSession?.branchTipLabel(branch) ?? AppLocalization.string("无版本")
    }

    func canMerge(_ revision: Revision) -> Bool {
        activeSession?.canMerge(revision) ?? false
    }

    // MARK: - 活跃窗格的代理属性

    var title: String {
        get { activeSession?.title ?? "" }
        set { activeSession?.title = newValue }
    }
    var draftBody: String {
        get { activeSession?.draftBody ?? "" }
        set { activeSession?.draftBody = newValue }
    }
    var tags: String {
        get { activeSession?.tags ?? "" }
        set { activeSession?.tags = newValue }
    }
    var summary: String {
        get { activeSession?.summary ?? "" }
        set { activeSession?.summary = newValue }
    }
    var author: String {
        get { activeSession?.author ?? "" }
        set { activeSession?.author = newValue }
    }
    var placeholderStyles: [PlaceholderStyle] {
        get { activeSession?.placeholderStyles ?? [] }
        set { activeSession?.placeholderStyles = newValue }
    }
    var revisionID: Int? {
        get { activeSession?.revisionID }
        set { activeSession?.revisionID = newValue }
    }
    var isComparingRevision: Bool {
        get { activeSession?.isComparingRevision ?? false }
        set { activeSession?.isComparingRevision = newValue }
    }
    var selectedFoldIDs: Set<Int> {
        get { activeSession?.selectedFoldIDs ?? [] }
        set { activeSession?.selectedFoldIDs = newValue }
    }
    var expandedGroups: Set<Int> {
        get { activeSession?.expandedGroups ?? [] }
        set { activeSession?.expandedGroups = newValue }
    }
    var mergeHighlightID: Int? {
        get { activeSession?.mergeHighlightID }
        set { activeSession?.mergeHighlightID = newValue }
    }
    var tagsEditorVisible: Bool {
        get { activeSession?.tagsEditorVisible ?? false }
        set { activeSession?.tagsEditorVisible = newValue }
    }
    var summaryEditorVisible: Bool {
        get { activeSession?.summaryEditorVisible ?? false }
        set { activeSession?.summaryEditorVisible = newValue }
    }
    var authorEditorVisible: Bool {
        get { activeSession?.authorEditorVisible ?? false }
        set { activeSession?.authorEditorVisible = newValue }
    }
    var showTagInput: Bool {
        get { activeSession?.showTagInput ?? false }
        set { activeSession?.showTagInput = newValue }
    }
    var newTag: String {
        get { activeSession?.newTag ?? "" }
        set { activeSession?.newTag = newValue }
    }
    var showPlaceholderPopover: Bool {
        get { activeSession?.showPlaceholderPopover ?? false }
        set { activeSession?.showPlaceholderPopover = newValue }
    }
    var sheet: LibrarySheet? {
        get { activeSession?.sheet }
        set { activeSession?.sheet = newValue }
    }
    var branchName: String {
        get { activeSession?.branchName ?? "" }
        set { activeSession?.branchName = newValue }
    }
    var branchTargetID: Int? {
        get { activeSession?.branchTargetID }
        set { activeSession?.branchTargetID = newValue }
    }
    var revisionName: String {
        get { activeSession?.revisionName ?? "" }
        set { activeSession?.revisionName = newValue }
    }
    var renameRevisionID: Int? {
        get { activeSession?.renameRevisionID }
        set { activeSession?.renameRevisionID = newValue }
    }
    var mergeSourceID: Int? {
        get { activeSession?.mergeSourceID }
        set { activeSession?.mergeSourceID = newValue }
    }
    var mergeTargetBranchID: Int? {
        get { activeSession?.mergeTargetBranchID }
        set { activeSession?.mergeTargetBranchID = newValue }
    }
    var pendingRoute: PendingRoute? {
        get { activeSession?.pendingRoute }
        set { activeSession?.pendingRoute = newValue }
    }
    var showRouteChoice: Bool {
        get { activeSession?.showRouteChoice ?? false }
        set { activeSession?.showRouteChoice = newValue }
    }
    var commitThenRoute: Bool {
        get { activeSession?.commitThenRoute ?? false }
        set { activeSession?.commitThenRoute = newValue }
    }
    var versionName: String {
        get { activeSession?.versionName ?? "" }
        set { activeSession?.versionName = newValue }
    }
    var commitSummary: String {
        get { activeSession?.commitSummary ?? "" }
        set { activeSession?.commitSummary = newValue }
    }
    var commitDetails: String {
        get { activeSession?.commitDetails ?? "" }
        set { activeSession?.commitDetails = newValue }
    }
    var confirmPurgeRevisionID: Int? {
        get { activeSession?.confirmPurgeRevisionID }
        set { activeSession?.confirmPurgeRevisionID = newValue }
    }
    var confirmDiscardPendingID: Int? {
        get { activeSession?.confirmDiscardPendingID }
        set { activeSession?.confirmDiscardPendingID = newValue }
    }
    var tagList: [String] { activeSession?.tagList ?? [] }

    // MARK: - 提示词导航与操作（作用于当前活跃窗格）

    func revealFolder(_ id: Int?) {
        var current = id
        while let folderID = current, let folder = store.folders.first(where: { $0.id == folderID }) {
            expandedFolders.insert(folderID)
            current = folder.parentID
        }
    }

    func createPrompt() {
        // 目标文件夹可能已被别的窗格删掉，落到不存在的文件夹会造出看不见的提示词。
        let target = folderID.flatMap { id in store.folders.contains { $0.id == id } ? id : nil }
        perform {
            let id = try store.createDraftPrompt(folderID: target,
                                                     defaultTitle: AppLocalization.string("未命名提示词"))
            search = ""
            if let target { expandedFolders.insert(target) }
            choosePrompt(id)
        }
    }

    func createPrompt(in folderID: Int?) {
        self.folderID = folderID
        createPrompt()
    }

    @discardableResult
    func saveDraft() -> Bool { activeSession?.saveDraft() ?? false }

    @discardableResult
    func commitVersion() -> Bool { activeSession?.commitVersion() ?? false }

    func autoSaveTick() {
        for session in sessions { session.autoSaveTick() }
    }

    func autoSyncTick() {
        do {
            if !sessions.contains(where: { $0.hasChanges || $0.metadataChanged }) {
                let editingSessions = Set(sessions.filter { $0.isEditingDraft && !$0.isComparingRevision }.map(\.id))
                if try store.refreshExternalChanges() {
                    for session in sessions {
                        try session.refreshAfterSync(wasEditingDraft: editingSessions.contains(session.id))
                    }
                }
            }
            guard syncEnabled else { return }
            guard let channel = try SyncEngine(store: store).activeChannel() else {
                syncStatus = nil
                syncHasAttention = false
                syncMessage = nil
                syncIncoming = []
                syncPendingSnapshot = nil
                return
            }
            if syncRunning {
                if Date().timeIntervalSince(syncStartedAt) > 10 {
                    syncStatus = .yellow
                    syncMessage = AppLocalization.string("同步文件夹响应缓慢，正在等待本次检查结束")
                }
                return
            }
            guard Date() >= nextSyncAttempt, SyncWorkerGate.begin() else { return }
            syncRunning = true
            syncStartedAt = Date()
            let databaseURL = store.database.url
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let result = Result<SyncWorkResult, Error> {
                    let workerStore = try LibraryStore(databaseURL: databaseURL)
                    let worker = SyncEngine(store: workerStore)
                    do {
                        guard let workerChannel = try worker.activeChannel(), workerChannel.id == channel.id else {
                            return SyncWorkResult(status: nil, incoming: [], applied: false, pending: nil)
                        }
                        guard DispatchQueue.main.sync(execute: { [weak self] in self?.syncEnabled ?? false }) else {
                            return SyncWorkResult(status: nil, incoming: [], applied: false, pending: nil)
                        }
                        if let pending = try FullSnapshotSync(store: workerStore).pending() {
                            return SyncWorkResult(status: .yellow, incoming: [], applied: false, pending: pending)
                        }
                        let mayApply = DispatchQueue.main.sync { [weak self] in
                            self.map { $0.syncEnabled && !$0.sessions.contains(where: { $0.hasChanges || $0.metadataChanged }) } ?? false
                        }
                        if !mayApply {
                            return SyncWorkResult(status: worker.folderStatus(workerChannel),
                                                  incoming: try worker.incomingV2(), applied: false, pending: nil)
                        }
                        let scan = try worker.scanV2()
                        guard DispatchQueue.main.sync(execute: { [weak self] in self?.syncEnabled ?? false }) else {
                            return SyncWorkResult(status: nil, incoming: [], applied: false, pending: nil)
                        }
                        guard try worker.activeChannel()?.id == channel.id else {
                            return SyncWorkResult(status: nil, incoming: [], applied: false, pending: nil)
                        }
                        var applied = scan.received > 0
                        for _ in 0..<100 {
                            guard let item = try worker.incomingV2().first(where: { $0.status == "ready" }) else { break }
                            try worker.apply(item.id)
                            applied = true
                        }
                        return SyncWorkResult(status: worker.folderStatus(workerChannel),
                                              incoming: try worker.incomingV2(), applied: applied, pending: nil)
                    } catch {
                        let status = (try? worker.activeChannel()).map { worker.folderStatus($0) } ?? .red
                        throw SyncWorkFailure(underlying: error, status: status)
                    }
                }
                DispatchQueue.main.async { [weak self] in
                    SyncWorkerGate.end()
                    self?.finishSyncWork(result, channelID: channel.id)
                }
            }
        } catch {
            syncMessage = error.localizedDescription
            syncStatus = .yellow
        }
    }

    func retrySyncNow() {
        guard syncEnabled else { return }
        nextSyncAttempt = .distantPast
        if syncRunning {
            syncRetryPending = true
            return
        }
        autoSyncTick()
    }

    func publishFullSnapshot() throws -> FullSnapshotInfo {
        guard !sessions.contains(where: { $0.hasChanges || $0.metadataChanged }) else {
            throw StoreError.invalidInput("请先暂存正在编辑的提示词")
        }
        guard !syncRunning, SyncWorkerGate.begin() else {
            throw StoreError.invalidInput("同步检查正在进行，请稍后重试")
        }
        defer { SyncWorkerGate.end() }
        let item = try FullSnapshotSync(store: store).publish()
        syncPendingSnapshot = nil
        syncIncoming = []
        DispatchQueue.main.async { [weak self] in self?.retrySyncNow() }
        return item
    }

    func applyFullSnapshot(_ id: String) throws -> FullSnapshotInfo {
        guard sessions.isEmpty else {
            throw StoreError.invalidInput("请先关闭所有编辑窗格，再覆盖本机内容")
        }
        guard !syncRunning, SyncWorkerGate.begin() else {
            throw StoreError.invalidInput("同步检查正在进行，请稍后重试")
        }
        defer { SyncWorkerGate.end() }
        let item = try FullSnapshotSync(store: store).apply(id)
        folderID = nil
        workbench = (try? store.loadWorkbench()) ?? WorkbenchState()
        quickBall = (try? store.loadQuickBall()) ?? QuickBallSettings()
        syncPendingSnapshot = nil
        syncIncoming = []
        DispatchQueue.main.async { [weak self] in self?.retrySyncNow() }
        return item
    }

    private func finishSyncWork(_ result: Result<SyncWorkResult, Error>, channelID: String) {
        syncRunning = false
        guard syncEnabled else { return }
        if (try? SyncEngine(store: store).activeChannel())?.id != channelID {
            nextSyncAttempt = .distantPast
            syncRetryPending = false
            autoSyncTick()
            return
        }
        switch result {
        case .success(let work):
            syncFailures = 0
            nextSyncAttempt = .distantPast
            syncStatus = work.status
            syncPendingSnapshot = work.pending
            syncIncoming = work.incoming
            syncHasAttention = work.incoming.contains { $0.status == "conflict" || $0.status == "error" }
            syncMessage = nil
            if !sessions.contains(where: { $0.hasChanges || $0.metadataChanged }) {
                do {
                    let editingSessions = Set(sessions.filter { $0.isEditingDraft && !$0.isComparingRevision }.map(\.id))
                    if try store.refreshExternalChanges() || work.applied {
                        for session in sessions {
                            try session.refreshAfterSync(wasEditingDraft: editingSessions.contains(session.id))
                        }
                    }
                } catch { syncMessage = error.localizedDescription }
            }
        case .failure(let error):
            syncFailures += 1
            let delays: [TimeInterval] = [15, 30, 60, 120, 300]
            nextSyncAttempt = Date().addingTimeInterval(delays[min(syncFailures - 1, delays.count - 1)])
            syncStatus = (error as? SyncWorkFailure)?.status ?? .yellow
            syncMessage = (error as? SyncWorkFailure)?.underlying.localizedDescription ?? error.localizedDescription
        }
        if syncRetryPending {
            syncRetryPending = false
            retrySyncNow()
        }
    }

    func setSyncEnabled(_ enabled: Bool) {
        guard syncEnabled != enabled else { return }
        syncEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.syncEnabledKey)
        if enabled {
            retrySyncNow()
        } else {
            syncRetryPending = false
            syncStatus = nil
            syncHasAttention = false
            syncMessage = nil
            syncIncoming = []
            syncPendingSnapshot = nil
        }
    }

    func flush() {
        for session in sessions { session.flush() }
        saveWorkbenchNow()
    }

    func requestRoute(_ route: PendingRoute) { activeSession?.requestRoute(route) }
    func completeRoute() { activeSession?.completeRoute() }
    func discardRouteChanges() { activeSession?.discardRouteChanges() }
    func cancelRoute() { activeSession?.cancelRoute() }
    func chooseRevision(_ revision: Revision) { activeSession?.chooseRevision(revision) }
    func selectMainLineTip() { activeSession?.selectMainLineTip() }

    func showNewBranch(from revisionID: Int) { activeSession?.showNewBranch(from: revisionID) }
    func requestDiscardPending(_ node: Revision) { activeSession?.requestDiscardPending(node) }
    func discardPending(_ id: Int) { activeSession?.discardPending(id) }
    func showRenameRevision(_ revision: Revision) { activeSession?.showRenameRevision(revision) }
    func showMerge(from revision: Revision) { activeSession?.showMerge(from: revision) }
    func mergeIntoSelectedBranch() { activeSession?.mergeIntoSelectedBranch() }
    func lock(_ node: Revision) { activeSession?.lock(node) }
    func unlock(_ node: Revision) { activeSession?.unlock(node) }
    func foldSelectedNodes() { activeSession?.foldSelectedNodes() }
    func foldSelection(_ ids: [Int]) { activeSession?.foldSelection(ids) }
    func unfold(_ group: FoldGroup) { activeSession?.unfold(group) }
    func archive(_ node: Revision) { activeSession?.archive(node) }
    func unarchive(_ node: Revision) { activeSession?.unarchive(node) }
    func requestPurgeArchived(_ node: Revision) { activeSession?.requestPurgeArchived(node) }
    func purgeArchivedRevision(_ id: Int) { activeSession?.purgeArchivedRevision(id) }
    func toggleGroup(_ id: Int) { activeSession?.toggleGroup(id) }
    func addTag(_ value: String) { activeSession?.addTag(value) }
    func removeTag(_ tag: String) { activeSession?.removeTag(tag) }
    func saveMetadataNow() { activeSession?.saveMetadataNow() }

    func confirmSheet() { activeSession?.confirmSheet() }
    func cancelSheet() { activeSession?.cancelSheet() }
    func sheetConfirmDisabled(_ kind: LibrarySheet) -> Bool {
        activeSession?.sheetConfirmDisabled(kind) ?? true
    }

    // MARK: - 文件夹弹窗

    func confirmFolderSheet() {
        guard let kind = folderSheet else { return }
        switch kind {
        case .newFolder:
            let parent = folderID
            perform {
                let newID = try store.addFolder(name: folderName, parentID: parent)
                if let parent { expandedFolders.insert(parent) }
                expandedFolders.insert(newID)
                folderID = newID
                folderSheet = nil
            }
        case .renameFolder:
            if let folderID {
                perform { try store.renameFolder(folderID, name: folderName); folderSheet = nil }
            }
        case .renamePrompt:
            if let id = renamingPromptID, renamePrompt(id, to: promptName) {
                folderSheet = nil
            }
        default:
            break
        }
    }

    func cancelFolderSheet() {
        folderSheet = nil
        renamingPromptID = nil
    }

    func folderSheetConfirmDisabled(_ kind: LibrarySheet) -> Bool {
        switch kind {
        case .newFolder, .renameFolder:
            return folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .renamePrompt:
            return promptName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default:
            return true
        }
    }

    // MARK: - 右侧功能区

    var workbenchAvailable: Bool {
        workbenchMode
            || detachedFunctionPages.contains(.workbench)
            || preferredWindowPages.contains(.workbench)
    }

    /// 右侧功能区当前宽度。版本树和工作台各自记住自己的宽度。
    var functionPanelWidth: CGFloat {
        functionPage == .workbench ? workbenchPanelWidth : historyWidth
    }

    func workspaceWidths(for width: CGFloat) -> (sidebar: CGFloat, sidebarLimit: CGFloat, panel: CGFloat, panelLimit: CGFloat) {
        let rail = FunctionPanelMetrics.collapsedWidth
        let minimum = functionPage == .workbench ? FunctionPanelMetrics.minWorkbenchWidth
                                                 : FunctionPanelMetrics.minHistoryWidth
        // Reserve the editor and both drag handles before allocating the resizable columns.
        let reserved = compactLayout || functionPanelCollapsed ? rail + 6 : minimum + 12
        let sidebarLimit = min(460, max(170, width - 384 - reserved))
        let sidebar = min(sidebarWidth, sidebarLimit)
        let panelLimit = compactLayout ? min(420, max(minimum, width - sidebar - 6))
                                       : min(FunctionPanelMetrics.maxWidth, max(minimum, width - sidebar - 396))
        let panel = functionPanelCollapsed ? rail : min(max(minimum, functionPanelWidth), panelLimit)
        return (sidebar, sidebarLimit, panel, panelLimit)
    }

    /// 页面当前是否正显示在右侧功能区或独立窗口里。独立窗口打开时按钮也保持高亮。
    func isFunctionPageActive(_ page: FunctionPanelPage) -> Bool {
        functionPage == page || detachedFunctionPages.contains(page)
    }

    func isFunctionPageWindowed(_ page: FunctionPanelPage) -> Bool {
        preferredWindowPages.contains(page)
    }

    /// 独立窗口被用户关闭后，恢复“第一次打开”的嵌入方式。
    func forgetWindowPreference(_ page: FunctionPanelPage) {
        preferredWindowPages.remove(page)
    }

    /// 页面按钮的统一入口：已显示就关闭/隐藏，未显示就按记住的方式打开。
    /// 第一次打开默认嵌入右侧；拖出过一次之后，再点就在上次窗口位置打开。
    func toggleFunctionPage(_ page: FunctionPanelPage) {
        if detachedFunctionPages.contains(page) {
            functionWindows.hide(page)
            return
        }
        if functionPage == page && !functionPanelCollapsed {
            selectFunctionPage(nil)
            return
        }
        if preferredWindowPages.contains(page) {
            functionWindows.open(page)
            return
        }
        selectFunctionPage(page)
    }

    /// 明确把页面嵌入右侧。用于自动选择、拖动到功能区以及“重新嵌入”。
    /// 如果该页面有独立窗口，会顺带关闭它并清除窗口偏好。
    func selectFunctionPage(_ page: FunctionPanelPage?) {
        guard let page else {
            closeEmbeddedFunctionPage()
            return
        }
        embedFunctionPage(page)
    }

    func closeEmbeddedFunctionPage() {
        if workbenchMode { saveWorkbenchNow() }
        functionPage = nil
    }

    private func embedFunctionPage(_ page: FunctionPanelPage) {
        if page != functionPage, workbenchMode {
            saveWorkbenchNow()
        }
        preferredWindowPages.remove(page)
        if detachedFunctionPages.contains(page) || functionWindows.hasWindow(page) {
            functionWindows.close(page)
        }
        detachedFunctionPages.remove(page)
        functionPage = page
        functionPanelCollapsed = false
    }

    func collapseFunctionPanel() {
        guard !functionPanelCollapsed else { return }
        if workbenchAvailable { saveWorkbenchNow() }
        functionPanelCollapsed = true
    }

    func expandFunctionPanel() {
        functionPanelCollapsed = false
    }

    /// 把页面从右侧功能区移到独立窗口，并记住以后优先用窗口打开。
    func detachFunctionPage(_ page: FunctionPanelPage) {
        if detachedFunctionPages.contains(page) {
            functionWindows.focus(page)
            return
        }
        if page == .workbench { saveWorkbenchNow() }
        preferredWindowPages.insert(page)
        if functionPage == page {
            functionPage = nil
        }
        functionWindows.open(page)
    }

    /// 从独立窗口回到右侧功能区，并恢复“第一次打开”的嵌入模式。
    func reembedFunctionPage(_ page: FunctionPanelPage) {
        preferredWindowPages.remove(page)
        embedFunctionPage(page)
    }

    func setFunctionDropHighlight(_ active: Bool) {
        guard functionDropHighlight != active else { return }
        functionDropHighlight = active
    }

    /// 右侧功能区在屏幕上的范围，用来判断拖动松手的位置。
    func functionPanelScreenRect(for window: NSWindow) -> CGRect? {
        guard let content = window.contentView else { return nil }
        let contentRect = window.convertToScreen(content.convert(content.bounds, to: nil))
        let width = workspaceWidths(for: contentRect.width).panel
        return CGRect(x: contentRect.maxX - width,
                      y: contentRect.minY,
                      width: width,
                      height: contentRect.height)
    }

    // MARK: - 独立窗口位置

    func savedWindowFrame(for page: FunctionPanelPage) -> CGRect? {
        guard let value = UserDefaults.standard.string(forKey: Self.windowFrameKeyPrefix + page.rawValue) else {
            return nil
        }
        let rect = NSRectFromString(value)
        guard rect.width > 80, rect.height > 80 else { return nil }
        return rect
    }

    func saveWindowFrame(_ frame: CGRect, for page: FunctionPanelPage) {
        UserDefaults.standard.set(NSStringFromRect(frame),
                                  forKey: Self.windowFrameKeyPrefix + page.rawValue)
    }

    private func savePreferredWindowPages() {
        UserDefaults.standard.set(preferredWindowPages.map(\.rawValue).sorted(),
                                  forKey: Self.preferredWindowPagesKey)
    }

    private static func loadPreferredWindowPages() -> Set<FunctionPanelPage> {
        let rawValues = UserDefaults.standard.stringArray(forKey: preferredWindowPagesKey) ?? []
        return Set(rawValues.compactMap(FunctionPanelPage.init(rawValue:)))
    }

    // MARK: - 工作台

    /// 右键“加入第一个空模块”：没有空模块时直接新建一张卡片，不再要求用户先手动加模块。
    func fillFirstEmptyModule(with prompt: Prompt) {
        var next = workbench
        if let empty = next.cards.first(where: { $0.body.isEmpty && $0.sourceID == nil }),
           next.fill(empty.id, from: prompt) {
            changeWorkbench(next)
            selectedWorkbenchIDs = [empty.id]
            return
        }
        _ = addWorkbenchCard(from: prompt)
    }

    @discardableResult
    func addWorkbenchCard() -> UUID {
        var next = workbench
        let id = next.add(defaultName: AppLocalization.string("空模块"))
        changeWorkbench(next)
        selectedWorkbenchIDs = [id]
        return id
    }

    @discardableResult
    func addWorkbenchCard(from prompt: Prompt, at index: Int? = nil) -> UUID {
        var next = workbench
        let id = next.add(from: prompt, at: index)
        changeWorkbench(next)
        selectedWorkbenchIDs = [id]
        return id
    }

    func selectWorkbenchCard(_ id: UUID, extending: Bool) {
        selectWorkbenchCards([id], extending: extending)
    }

    /// 编组选中时把整组卡片一起选中；Command 再点一次会整组取消。
    func selectWorkbenchCards(_ ids: Set<UUID>, extending: Bool) {
        guard !ids.isEmpty else { return }
        if extending {
            if ids.isSubset(of: selectedWorkbenchIDs) {
                selectedWorkbenchIDs.subtract(ids)
            } else {
                selectedWorkbenchIDs.formUnion(ids)
            }
        } else {
            selectedWorkbenchIDs = ids
        }
    }

    func toggleWorkbenchEditing(_ id: UUID) {
        if editingWorkbenchIDs.contains(id) {
            editingWorkbenchIDs.remove(id)
            return
        }
        var next = workbench
        if let index = next.index(of: id), next.cards[index].collapsed {
            next.cards[index].collapsed = false
            workbench = next
        }
        editingWorkbenchIDs.insert(id)
        selectedWorkbenchIDs = [id]
    }

    func endWorkbenchEditing(_ id: UUID) {
        editingWorkbenchIDs.remove(id)
    }

    func toggleWorkbenchCollapse(_ id: UUID) {
        var next = workbench
        next.toggleCollapse(id)
        workbench = next
    }

    func collapseAllWorkbenchCards(_ collapsed: Bool) {
        var next = workbench
        next.setCollapsed(collapsed)
        workbench = next
        if collapsed { editingWorkbenchIDs.removeAll() }
    }

    func moveWorkbenchCard(_ id: UUID, relativeTo targetID: UUID, after: Bool,
                           leavingGroup: Bool = false) {
        var next = workbench
        guard next.move(id, relativeTo: targetID, after: after, leavingGroup: leavingGroup) else { return }
        changeWorkbench(next)
    }

    func moveWorkbenchGroup(_ groupID: UUID, relativeTo targetID: UUID, after: Bool) {
        var next = workbench
        guard next.moveGroup(groupID, relativeTo: targetID, after: after) else { return }
        changeWorkbench(next)
    }

    func groupWorkbenchCard(_ id: UUID, with targetID: UUID, after: Bool) {
        var next = workbench
        guard next.group(id, with: targetID, after: after) else { return }
        changeWorkbench(next)
    }

    func groupSelectedWorkbenchCards() {
        guard selectedWorkbenchIDs.count >= 2 else { return }
        var next = workbench
        guard next.groupCards(Array(selectedWorkbenchIDs)) != nil else { return }
        changeWorkbench(next)
    }

    func ungroupWorkbench(_ groupID: UUID) {
        var next = workbench
        next.ungroup(groupID)
        changeWorkbench(next)
    }

    func ungroupWorkbenchCard(_ id: UUID) {
        var next = workbench
        next.ungroupCard(id)
        changeWorkbench(next)
    }

    func deleteWorkbenchCard(_ id: UUID) {
        var next = workbench
        next.delete(id)
        guard next != workbench else { return }
        changeWorkbench(next)
        pruneWorkbenchSelection()
    }

    func deleteWorkbenchGroup(_ groupID: UUID) {
        var next = workbench
        next.deleteGroup(groupID)
        guard next != workbench else { return }
        changeWorkbench(next)
        pruneWorkbenchSelection()
    }

    @discardableResult
    func duplicateWorkbenchCard(_ id: UUID) -> UUID? {
        var next = workbench
        guard let newID = next.duplicate(id, suffix: AppLocalization.string(" 副本")) else { return nil }
        changeWorkbench(next)
        selectedWorkbenchIDs = [newID]
        return newID
    }

    func clearWorkbench() {
        changeWorkbench(WorkbenchState())
        selectedWorkbenchIDs.removeAll()
        editingWorkbenchIDs.removeAll()
    }
    func openWorkbenchPreview() {
        guard !workbench.combined().body.isEmpty else {
            errorMessage = "工作台没有可预览的内容"
            return
        }
        workbenchPreviewOpen = true
        workbenchPreviewWindow.open(model: self)
    }

    @discardableResult
    func saveWorkbenchPreviewAsPrompt(title: String, tags: String, folderID: Int?,
                                      body: String, styles: [PlaceholderStyle]) -> Int? {
        do {
            let id = try store.savePromptDraft(title: title, body: body, tags: tags,
                                               folderID: folderID, styles: styles)
            choosePrompt(id)
            return id
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func changeWorkbench(_ next: WorkbenchState) {
        guard next != workbench else { return }
        workbenchUndo.append(workbench)
        if workbenchUndo.count > 50 { workbenchUndo.removeFirst(workbenchUndo.count - 50) }
        workbench = next
        pruneWorkbenchSelection()
        saveWorkbenchNow()
    }

    func undoWorkbench() {
        guard let previous = workbenchUndo.popLast() else { return }
        workbench = previous
        pruneWorkbenchSelection()
        saveWorkbenchNow()
    }

    private func pruneWorkbenchSelection() {
        let ids = Set(workbench.cards.map(\.id))
        selectedWorkbenchIDs.formIntersection(ids)
        editingWorkbenchIDs.formIntersection(ids)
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

    // MARK: - 快捷球

    func quickBallPrompt(at index: Int) -> Prompt? {
        guard let id = quickBall.promptID(at: index) else { return nil }
        return store.prompts.first { $0.id == id && $0.deletedAt == nil }
    }

    /// 栏位上是否有一个还能用的提示词（用于界面显示“未设置/已设置”）。
    func quickBallSlotState(at index: Int) -> QuickBallSlotState {
        guard let id = quickBall.promptID(at: index) else { return .empty }
        guard let prompt = store.prompts.first(where: { $0.id == id && $0.deletedAt == nil }) else {
            // 启动/删除时会清理栏位；这里兜底按未设置显示，绝不再显示“提示词已删除”。
            return .empty
        }
        return .assigned(prompt)
    }

    func setQuickBallSlot(_ index: Int, promptID: Int?) {
        var next = quickBall
        next.setPromptID(promptID, at: index)
        guard next != quickBall else { return }
        quickBall = next
    }

    func clearQuickBallSlot(_ index: Int) {
        setQuickBallSlot(index, promptID: nil)
    }

    func setQuickBallEnabled(_ enabled: Bool) {
        var next = quickBall
        next.enabled = enabled
        guard next != quickBall else { return }
        quickBall = next
        if !enabled { quickBallController.hide() }
    }

    func setQuickBallHotkey(_ hotkey: QuickBallHotkey) {
        var next = quickBall
        next.hotkey = hotkey
        guard next != quickBall else { return }
        quickBall = next
    }

    func resetQuickBallHotkey() {
        setQuickBallHotkey(.default)
    }

    /// 点击快捷球栏位：复制提示词正文（正文为空时复制标题）。
    @discardableResult
    func copyQuickBallSlot(_ index: Int) -> Bool {
        guard let prompt = quickBallPrompt(at: index) else { return false }
        let text = prompt.body.isEmpty ? prompt.title : prompt.body
        guard !text.isEmpty else { return false }
        copy(text)
        return true
    }

    func saveQuickBall() {
        do { try store.saveQuickBall(quickBall) }
        catch { errorMessage = error.localizedDescription }
    }

    /// 提示词被移入垃圾桶或永久删除后，把引用它的快捷栏位清空。
    /// 只保留仍在资源管理器里可见的提示词，软删除的也算不可用。
    func pruneQuickBallSlots() {
        let existing = Set(store.prompts.filter { $0.deletedAt == nil }.map(\.id))
        var next = quickBall
        for (index, id) in next.slots.enumerated() {
            guard let id, !existing.contains(id) else { continue }
            next.setPromptID(nil, at: index)
        }
        if next != quickBall { quickBall = next }
    }

    // MARK: - 工具

    private static func savedWidth(_ key: String, fallback: CGFloat) -> CGFloat {
        let value = UserDefaults.standard.double(forKey: key)
        return value > 0 ? CGFloat(value) : fallback
    }

    func copy(_ text: String) {
        Clipboard.copy(text)
    }

    func perform(_ action: () throws -> Void) {
        do { try action() } catch { errorMessage = error.localizedDescription }
    }
}
