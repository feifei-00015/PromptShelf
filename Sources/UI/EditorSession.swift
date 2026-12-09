import AppKit
import Combine
import Foundation

/// 一个并排编辑窗格里的提示词编辑会话。每个会话拥有自己的草稿、版本选择和弹窗状态，
/// 互不影响；共享的只有底层 `LibraryStore` 和全局占位符调色板。
final class EditorSession: ObservableObject, Identifiable {
    let id = UUID()
    let promptID: Int
    let store: LibraryStore
    private let reportError: (String) -> Void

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
    @Published var placeholderStyles: [PlaceholderStyle] = []

    @Published var revisionID: Int?
    @Published var isComparingRevision = false
    @Published var selectedFoldIDs: Set<Int> = []
    @Published var expandedGroups: Set<Int> = []
    @Published var mergeHighlightID: Int?

    @Published var revisions: [Revision] = []
    @Published var branches: [PromptBranch] = []
    @Published var foldGroups: [FoldGroup] = []

    @Published var tagsEditorVisible = false
    @Published var summaryEditorVisible = false
    @Published var authorEditorVisible = false
    @Published var showTagInput = false
    @Published var newTag = ""
    @Published var showPlaceholderPopover = false

    @Published var sheet: LibrarySheet?
    @Published var branchName = ""
    @Published var branchTargetID: Int?
    @Published var revisionName = ""
    @Published var renameRevisionID: Int?
    @Published var mergeSourceID: Int?
    @Published var mergeTargetBranchID: Int?
    @Published var pendingRoute: PendingRoute?
    @Published var showRouteChoice = false
    @Published var commitThenRoute = false
    @Published var versionName = ""
    @Published var commitSummary = ""
    @Published var commitDetails = ""
    @Published var confirmPurgeRevisionID: Int?
    @Published var confirmDiscardPendingID: Int?

    private var isLoadingPrompt = false
    private var metadataSaveTask: Task<Void, Never>?
    private var storeCancellable: AnyCancellable?

    init(store: LibraryStore, promptID: Int, reportError: @escaping (String) -> Void) {
        self.store = store
        self.promptID = promptID
        self.reportError = reportError
        storeCancellable = store.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        refreshDraftFields()
        do { try loadGraph() } catch { reportError(error.localizedDescription) }
    }

    deinit {
        metadataSaveTask?.cancel()
    }

    // MARK: - 载入

    var selectedPrompt: Prompt? { store.prompts.first { $0.id == promptID } }

    func refreshDraftFields() {
        isLoadingPrompt = true
        defer { isLoadingPrompt = false }
        if let prompt = selectedPrompt {
            if title != prompt.title { title = prompt.title }
            if draftBody != prompt.body { draftBody = prompt.body }
            if tags != prompt.tags { tags = prompt.tags }
            if summary != prompt.summary { summary = prompt.summary }
            if author != prompt.author { author = prompt.author }
            if placeholderStyles != prompt.placeholderStyles { placeholderStyles = prompt.placeholderStyles }
        } else {
            title = ""
            draftBody = ""
            tags = ""
            summary = ""
            author = ""
            placeholderStyles = []
        }
    }

    func refreshAfterSync(wasEditingDraft: Bool) throws {
        refreshDraftFields()
        try loadGraph()
        if wasEditingDraft || (revisionID != nil && selectedRevision == nil) {
            revisionID = selectedPrompt?.baseID
        }
    }

    /// 从资源管理器重命名时同步标题，避免编辑器把旧标题当成未保存改动。
    func applyRenamedTitle(_ newTitle: String) {
        guard title != newTitle else { return }
        title = newTitle
    }

    /// 只刷新版本树数据，不动用户正在编辑的草稿。
    func loadGraph() throws {
        try store.loadRevisions(for: promptID)
        if revisions != store.revisions { revisions = store.revisions }
        if branches != store.branches { branches = store.branches }
        if foldGroups != store.foldGroups { foldGroups = store.foldGroups }
    }

    /// 激活窗格时调用。若没有未保存改动，也同步一次草稿，避免外部数据变化后显示旧内容。
    func activate() {
        do {
            try loadGraph()
            // 简介 / 作者不在 hasChanges 里，单独判断，否则防抖窗口内点一下正文
            // 就会用数据库里的旧值把它们冲掉。
            if !hasChanges, !metadataChanged { refreshDraftFields() }
        } catch {
            reportError(error.localizedDescription)
        }
    }

    private func prepare() throws {
        try loadGraph()
    }

    // MARK: - 派生状态

    var selectedRevision: Revision? { revisions.first { $0.id == revisionID } }

    var baseRevision: Revision? {
        guard let baseID = selectedPrompt?.baseID else { return nil }
        return revisions.first { $0.id == baseID }
    }

    var baseRevisionLocked: Bool { baseRevision?.locked == true }

    func isBranchTip(_ revision: Revision) -> Bool {
        branches.first(where: { $0.id == revision.branchID })?.tipID == revision.id
    }

    /// 分支末节点和未提交的虚节点可以直接编辑；过去节点只能只读预览。
    func canEditRevision(_ revision: Revision) -> Bool {
        guard !revision.archived, !revision.locked else { return false }
        return revision.pending || isBranchTip(revision)
    }

    var isEditingDraft: Bool {
        guard let revision = selectedRevision else { return true }
        return revision.id == selectedPrompt?.baseID && canEditRevision(revision)
    }

    var draftNodeID: Int? {
        let editedPending = baseRevision.map { base in
            guard base.pending,
                  let parent = revisions.first(where: { $0.id == base.parentID }) else { return false }
            return base.title != parent.title || base.body != parent.body ||
                base.placeholderStyles != parent.placeholderStyles
        } ?? false
        return (draftDiffersFromBase || editedPending) ? selectedPrompt?.baseID : nil
    }

    var baseRevisionEditable: Bool {
        guard let base = baseRevision else { return true }
        return canEditRevision(base)
    }

    var revisionParent: Revision? {
        guard let parentID = selectedRevision?.parentID else { return nil }
        return revisions.first { $0.id == parentID }
    }

    var hasChanges: Bool {
        guard let prompt = selectedPrompt else { return false }
        return prompt.title != title || prompt.body != draftBody
            || prompt.placeholderStyles != placeholderStyles
    }

    /// 简介、作者与库里的值是否不同（与 `hasChanges` 分开，后者只关心会进版本的正文）。
    var metadataChanged: Bool {
        guard let prompt = selectedPrompt else { return false }
        return prompt.summary != summary || prompt.author != author
    }

    var draftDiffersFromBase: Bool {
        guard let prompt = selectedPrompt else { return false }
        guard let base = revisions.first(where: { $0.id == prompt.baseID }) else {
            return title != AppLocalization.string("未命名提示词") || !draftBody.isEmpty || !placeholderStyles.isEmpty
        }
        return title != base.title || draftBody != base.body
            || placeholderStyles != base.placeholderStyles
    }

    var canDiscardCurrentChanges: Bool {
        isEditingDraft && (hasChanges || draftDiffersFromBase || baseRevision?.pending == true)
    }

    var commitButtonDisabled: Bool {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var tagList: [String] { TagText.list(selectedPrompt?.tags ?? tags) }

    var graph: VersionGraph {
        VersionGraph(promptID: promptID, baseID: selectedPrompt?.baseID,
                     revisions: revisions, branches: branches, foldGroups: foldGroups)
    }

    var foldReason: String? {
        VersionRules.foldEligibility(in: graph, ids: Array(selectedFoldIDs))
    }

    var foldableSelection: [Int] {
        guard selectedFoldIDs.count >= 2 else { return [] }
        let selected = selectedFoldIDs.compactMap { id in revisions.first { $0.id == id } }
        let orderedBranches = branches.sorted { a, b in
            if a.originID == nil { return true }
            if b.originID == nil { return false }
            return a.id < b.id
        }
        for branch in orderedBranches {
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
                        if VersionRules.foldEligibility(in: graph, ids: ids) == nil {
                            return ids
                        }
                    }
                }
            }
        }
        return []
    }

    var mergeSourceRevision: Revision? {
        guard let mergeSourceID else { return nil }
        return revisions.first { $0.id == mergeSourceID }
    }

    var mergeTargetBranches: [PromptBranch] {
        guard let source = mergeSourceRevision else { return [] }
        return branches
            .filter { branch in
                branch.id != source.branchID && branch.tipID != nil
                    && VersionRules.mergeEligibility(in: graph, sourceID: source.id,
                                                     targetBranchID: branch.id) == nil
            }
            .sorted { a, b in
                if a.originID == nil { return true }
                if b.originID == nil { return false }
                return a.id < b.id
            }
    }

    func canMerge(_ revision: Revision) -> Bool {
        branches.contains { branch in
            branch.id != revision.branchID && branch.tipID != nil
                && VersionRules.mergeEligibility(in: graph, sourceID: revision.id,
                                                 targetBranchID: branch.id) == nil
        }
    }

    func branchDisplayName(_ branch: PromptBranch) -> String {
        if branch.originID == nil && (branch.name == "main" || branch.name.isEmpty) { return AppLocalization.string("主线") }
        return branch.name
    }

    func branchName(for branchID: Int?) -> String {
        guard let branch = branches.first(where: { $0.id == branchID }) else { return AppLocalization.string("分支") }
        return branchDisplayName(branch)
    }

    func versionLabel(_ revision: Revision) -> String {
        let name = revision.versionName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "v\(revision.number)" : "\(name) · v\(revision.number)"
    }

    func branchTipLabel(_ branch: PromptBranch) -> String {
        guard let tipID = branch.tipID,
              let tip = revisions.first(where: { $0.id == tipID }) else { return AppLocalization.string("无版本") }
        return versionLabel(tip)
    }

    // MARK: - 选择与草稿

    func chooseRevision(_ revision: Revision) {
        let hasUncommittedDraft = draftDiffersFromBase || baseRevision?.pending == true
        if metadataChanged { saveMetadataNow() }
        if hasChanges && !saveDraft() { return }
        selectedFoldIDs.removeAll()
        if revision.id == selectedPrompt?.baseID {
            revisionID = revision.id
            isComparingRevision = false
            return
        }
        // A node click can browse another branch without replacing the saved draft.
        guard canEditRevision(revision), !hasUncommittedDraft else {
            revisionID = revision.id
            isComparingRevision = false
            return
        }
        isComparingRevision = false
        requestRoute(.revision(revision.id))
    }

    @discardableResult
    func saveDraft() -> Bool {
        guard selectedPrompt != nil else { return false }
        if let prompt = selectedPrompt, prompt.summary != summary || prompt.author != author {
            saveMetadataNow()
        }
        do {
            try prepare()
            let pendingID = try store.saveDraft(promptID: promptID, title: title, body: draftBody,
                                                tags: selectedPrompt?.tags ?? tags, styles: placeholderStyles)
            if let pendingID, revisionID != pendingID {
                revisionID = pendingID
                isComparingRevision = false
            }
            refreshDraftFields()
            try loadGraph()
            return true
        } catch {
            reportError(error.localizedDescription)
            return false
        }
    }

    @discardableResult
    func commitVersion() -> Bool {
        guard selectedPrompt != nil else { return false }
        saveMetadataNow()
        do {
            try prepare()
            let committedID = try store.commit(promptID: promptID, versionName: versionName,
                                               summary: commitSummary, details: commitDetails)
            versionName = ""
            commitSummary = ""
            commitDetails = ""
            refreshDraftFields()
            try loadGraph()
            revisionID = committedID
            isComparingRevision = false
            return true
        } catch {
            reportError(error.localizedDescription)
            return false
        }
    }

    func autoSaveTick() {
        if hasChanges { _ = saveDraft() }
    }

    func flush() {
        saveMetadataNow()
        if hasChanges { _ = saveDraft() }
    }

    // MARK: - 版本导航

    func requestRoute(_ route: PendingRoute) {
        if hasChanges && !saveDraft() { return }
        pendingRoute = route
        if draftDiffersFromBase || baseRevision?.pending == true {
            showRouteChoice = true
        } else {
            completeRoute()
        }
    }

    func completeRoute() {
        guard let route = pendingRoute else { return }
        saveMetadataNow()
        do {
            try prepare()
            switch route {
            case .revision(let id):
                try store.checkout(promptID: promptID, revisionID: id)
            case .newBranch(let id, let name):
                _ = try store.newBranch(promptID: promptID, from: id, name: name)
            }
            let selectedID: Int?
            switch route {
            case .revision(let id):
                selectedID = id
            case .newBranch:
                selectedID = store.prompts.first(where: { $0.id == promptID })?.baseID
            }
            pendingRoute = nil
            showRouteChoice = false
            commitThenRoute = false
            refreshDraftFields()
            try loadGraph()
            if let selectedID {
                revisionID = selectedID
                isComparingRevision = false
            }
        } catch {
            reportError(error.localizedDescription)
        }
    }

    func discardRouteChanges() {
        guard pendingRoute != nil else { return }
        do {
            try prepare()
            if let base = baseRevision, base.pending {
                _ = try store.discardPending(promptID: promptID, revisionID: base.id)
            }
        } catch {
            reportError(error.localizedDescription)
            return
        }
        completeRoute()
    }

    func discardCurrentChanges() {
        guard canDiscardCurrentChanges else { return }
        do {
            try prepare()
            if let base = baseRevision {
                if base.pending {
                    _ = try store.discardPending(promptID: promptID, revisionID: base.id)
                } else {
                    try store.checkout(promptID: promptID, revisionID: base.id)
                }
            } else {
                _ = try store.saveDraft(promptID: promptID, title: AppLocalization.string("未命名提示词"), body: "",
                                        tags: selectedPrompt?.tags ?? tags, styles: [])
            }
            refreshDraftFields()
            try loadGraph()
            revisionID = selectedPrompt?.baseID
            isComparingRevision = false
        } catch {
            reportError(error.localizedDescription)
        }
    }

    func cancelRoute() {
        pendingRoute = nil
        showRouteChoice = false
        revisionID = selectedPrompt?.baseID
        isComparingRevision = false
    }

    /// 回到主线：选中主线最后一个节点；正常节点会同时把工作起点切回主线。
    func selectMainLineTip() {
        do { try prepare() } catch { reportError(error.localizedDescription); return }
        guard let main = branches.first(where: { $0.originID == nil }),
              let tipID = main.tipID,
              let tip = revisions.first(where: { $0.id == tipID }) else { return }
        chooseRevision(tip)
    }

    func showNewBranch(from revisionID: Int) {
        branchTargetID = revisionID
        branchName = ""
        sheet = .newBranch
    }

    func requestDiscardPending(_ node: Revision) {
        confirmDiscardPendingID = node.id
    }

    func discardPending(_ id: Int) {
        do {
            try prepare()
            _ = try store.discardPending(promptID: promptID, revisionID: id)
            confirmDiscardPendingID = nil
            refreshDraftFields()
            try loadGraph()
            if let baseID = selectedPrompt?.baseID {
                revisionID = baseID
                isComparingRevision = false
            }
        } catch {
            reportError(error.localizedDescription)
        }
    }

    func showRenameRevision(_ revision: Revision) {
        renameRevisionID = revision.id
        revisionName = revision.versionName
        sheet = .renameRevision
    }

    func showMerge(from revision: Revision) {
        mergeSourceID = revision.id
        let targets = mergeTargetBranches
        guard !targets.isEmpty else {
            reportError("没有可合并的目标分支。目标分支末端必须存在且未上锁。")
            mergeSourceID = nil
            return
        }
        mergeTargetBranchID = targets.first?.id
        sheet = .mergeRevision
    }

    func mergeIntoSelectedBranch() {
        guard let sourceID = mergeSourceID, let targetID = mergeTargetBranchID else {
            reportError("请选择要合并到的分支")
            return
        }
        saveMetadataNow()
        if hasChanges && !saveDraft() { return }
        do {
            try prepare()
            let newID = try store.merge(promptID: promptID, sourceID: sourceID, into: targetID)
            sheet = nil
            selectedFoldIDs.removeAll()
            refreshDraftFields()
            try loadGraph()
            revisionID = newID
            isComparingRevision = false
            mergeHighlightID = newID
            mergeSourceID = nil
            mergeTargetBranchID = nil
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1800))
                if mergeHighlightID == newID { mergeHighlightID = nil }
            }
        } catch {
            reportError(error.localizedDescription)
        }
    }

    func lock(_ node: Revision) {
        perform { try prepare(); try store.lock(node.id, promptID: promptID); try loadGraph() }
    }

    func unlock(_ node: Revision) {
        perform { try prepare(); try store.unlock(node.id, promptID: promptID); try loadGraph() }
    }

    // MARK: - 版本树操作

    func foldSelectedNodes() {
        guard foldReason == nil else { return }
        perform {
            try prepare()
            try store.fold(promptID: promptID, ids: Array(selectedFoldIDs))
            selectedFoldIDs.removeAll()
            try loadGraph()
        }
    }

    func foldSelection(_ ids: [Int]) {
        guard ids.count >= 2 else { return }
        perform {
            try prepare()
            try store.fold(promptID: promptID, ids: ids)
            selectedFoldIDs.removeAll()
            try loadGraph()
        }
    }

    func unfold(_ group: FoldGroup) {
        perform {
            try prepare()
            try store.unfold(group.id, promptID: promptID)
            expandedGroups.remove(group.id)
            selectedFoldIDs.removeAll()
            try loadGraph()
        }
    }

    func archive(_ node: Revision) {
        perform {
            if node.id == selectedPrompt?.baseID, hasChanges {
                throw StoreError.invalidInput("请先暂存当前编辑，再将节点变为灰色")
            }
            try prepare()
            let previousBaseID = selectedPrompt?.baseID
            try store.archive(node.id, promptID: promptID)
            if selectedPrompt?.baseID != previousBaseID { refreshDraftFields() }
            try loadGraph()
        }
    }

    func unarchive(_ node: Revision) {
        perform {
            if hasChanges {
                throw StoreError.invalidInput("请先暂存当前编辑，再恢复灰色节点")
            }
            try prepare()
            let previousBaseID = selectedPrompt?.baseID
            try store.unarchive(node.id, promptID: promptID)
            if selectedPrompt?.baseID != previousBaseID { refreshDraftFields() }
            try loadGraph()
        }
    }

    func requestPurgeArchived(_ node: Revision) {
        confirmPurgeRevisionID = node.id
    }

    func purgeArchivedRevision(_ id: Int) {
        perform {
            try prepare()
            try store.purgeArchivedRevision(promptID: promptID, revisionID: id)
            selectedFoldIDs.remove(id)
            if revisionID == id { revisionID = nil }
            confirmPurgeRevisionID = nil
            try loadGraph()
        }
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
        case .newBranch:
            if let id = branchTargetID {
                sheet = nil
                requestRoute(.newBranch(id, branchName))
            }
        case .renameRevision:
            if let id = renameRevisionID {
                perform {
                    try prepare()
                    try store.renameRevision(promptID: promptID, revisionID: id, name: revisionName)
                    renameRevisionID = nil
                    sheet = nil
                    try loadGraph()
                }
            }
        case .mergeRevision:
            mergeIntoSelectedBranch()
        default:
            break
        }
    }

    func cancelSheet() {
        sheet = nil
        mergeSourceID = nil
        mergeTargetBranchID = nil
        if pendingRoute != nil || commitThenRoute {
            pendingRoute = nil
            commitThenRoute = false
        }
    }

    func sheetConfirmDisabled(_ kind: LibrarySheet) -> Bool {
        switch kind {
        case .commit: commitButtonDisabled
        case .newBranch: branchName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .renameRevision: false
        case .mergeRevision: mergeTargetBranchID == nil
        default: false
        }
    }

    // MARK: - 标签与元数据

    func addTag(_ value: String) {
        let tag = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "，")
        guard !tag.isEmpty, !tagList.contains(tag) else { return }
        perform { try store.saveTags(promptID: promptID, tags: (tagList + [tag]).joined(separator: ", ")) }
    }

    func removeTag(_ tag: String) {
        perform { try store.saveTags(promptID: promptID, tags: tagList.filter { $0 != tag }.joined(separator: ", ")) }
    }

    func scheduleMetadataSave() {
        guard !isLoadingPrompt, selectedPrompt != nil else { return }
        let summary = self.summary
        let author = self.author
        metadataSaveTask?.cancel()
        metadataSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            do {
                try store.saveMetadata(promptID: promptID, summary: summary, author: author)
            } catch {
                reportError(error.localizedDescription)
            }
        }
    }

    func saveMetadataNow() {
        metadataSaveTask?.cancel()
        metadataSaveTask = nil
        guard selectedPrompt != nil else { return }
        do { try store.saveMetadata(promptID: promptID, summary: summary, author: author) }
        catch { reportError(error.localizedDescription) }
    }

    // MARK: - 工具

    func perform(_ action: () throws -> Void) {
        do { try action() } catch { reportError(error.localizedDescription) }
    }
}
