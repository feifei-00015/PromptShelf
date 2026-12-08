import Foundation

/// 应用操作层：把草稿保存、提交、分支切换、回退、折叠、垃圾桶等完整操作组织起来，
/// 对外暴露界面需要的可观察数据。所有业务判断委托给 `VersionRules`，所有 SQL 委托给 `PromptRepository`。
final class LibraryStore: ObservableObject {
    @Published private(set) var folders: [Folder] = []
    @Published private(set) var trashedFolders: [Folder] = []
    @Published private(set) var prompts: [Prompt] = []
    @Published private(set) var revisions: [Revision] = []
    @Published private(set) var branches: [PromptBranch] = []
    @Published private(set) var foldGroups: [FoldGroup] = []

    let repository: PromptRepository
    private var observedDataVersion = 0

    /// `seedExampleData` 只在应用自身首次启动时为 true：写入示例提示词。
    /// 测试和 `PROMPTSHELF_DATABASE` 冒烟启动都传 false，保持库为空。
    init(databaseURL: URL? = nil, seedExampleData: Bool = false) throws {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PromptShelf", isDirectory: true)
        let url = databaseURL ?? support.appendingPathComponent("prompts.sqlite")
        let database = try Database(url: url)
        try database.migrate()
        repository = PromptRepository(database: database)
        if seedExampleData {
            // 示例数据写失败不应该拦住启动：库保持原样，下次启动再试。
            try? SeedData.installIfNeeded(in: repository)
        }
        try reload()
        observedDataVersion = try database.query("PRAGMA data_version") { $0.int(0) }.first ?? 0
    }

    /// 仅测试与调试使用：直接执行 SQL 或检查底层连接。
    var database: Database { repository.database }

    /// 另一进程直接写入同一个数据库时，当前连接不会收到同步事件。
    func refreshExternalChanges() throws -> Bool {
        let version = try database.query("PRAGMA data_version") { $0.int(0) }.first ?? observedDataVersion
        guard version != observedDataVersion else { return false }
        try reload()
        observedDataVersion = version
        return true
    }

    /// 导出当前数据库的一致性副本，用于更换存储文件夹。
    func snapshotDatabase(to destination: URL) throws {
        try database.backup(to: destination)
    }

    func reload() throws {
        let nextFolders = try repository.folders()
        let nextTrashedFolders = try repository.deletedFolders()
        let nextPrompts = try repository.prompts()
        if folders != nextFolders { folders = nextFolders }
        if trashedFolders != nextTrashedFolders { trashedFolders = nextTrashedFolders }
        if prompts != nextPrompts { prompts = nextPrompts }
    }

    func loadRevisions(for promptID: Int?) throws {
        guard let promptID else {
            revisions = []; branches = []; foldGroups = []
            return
        }
        let nextRevisions = try repository.revisions(promptID: promptID)
        let nextBranches = try repository.branches(promptID: promptID)
        let nextFoldGroups = try repository.foldGroups(promptID: promptID)
        if revisions != nextRevisions { revisions = nextRevisions }
        if branches != nextBranches { branches = nextBranches }
        if foldGroups != nextFoldGroups { foldGroups = nextFoldGroups }
    }

    // MARK: - 文件夹

    @discardableResult
    func addFolder(name: String, parentID: Int?) throws -> Int {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw StoreError.invalidInput("文件夹名称不能为空") }
        let id = try repository.insertFolder(name: name, parentID: parentID)
        try reload()
        return id
    }

    func renameFolder(_ id: Int, name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw StoreError.invalidInput("文件夹名称不能为空") }
        try repository.renameFolder(id: id, name: name)
        try reload()
    }

    /// 把文件夹连同子文件夹和提示词一起移入垃圾桶，恢复时可以整体还原。
    func trashFolder(_ id: Int, at date: Date = Date()) throws {
        guard folders.contains(where: { $0.id == id }) else {
            throw StoreError.invalidInput("文件夹不存在")
        }
        let all = try repository.allFolders()
        let folderIDs = subtreeFolderIDs(rootedAt: id, in: all)
        let promptIDs = prompts.filter { prompt in
            guard let folderID = prompt.folderID else { return false }
            return folderIDs.contains(folderID)
        }.map(\.id)
        try repository.transaction {
            for promptID in promptIDs {
                try repository.markPromptTrashedInFolder(id: promptID, at: date, rootID: id)
            }
            for folderID in folderIDs {
                try repository.markFolderTrashed(id: folderID, at: date, rootID: id)
            }
        }
        try reload()
    }

    func restoreFolder(_ id: Int) throws {
        guard trashedFolders.contains(where: { $0.id == id && $0.trashRootID == id }) else {
            throw StoreError.invalidInput("只能恢复垃圾桶顶层的文件夹")
        }
        try repository.transaction { try repository.restoreFolderBatch(rootID: id) }
        try reload()
    }

    func purgeFolder(_ id: Int) throws {
        guard trashedFolders.contains(where: { $0.id == id && $0.trashRootID == id }) else {
            throw StoreError.invalidInput("只能永久删除垃圾桶中的文件夹")
        }
        let batchFolderIDs = trashedFolders.filter { $0.trashRootID == id }.map(\.id)
        let batchPromptIDs = Set(prompts.filter { prompt in
            prompt.folderID.map(batchFolderIDs.contains) ?? false
        }.map(\.id))
        let wasLoaded = revisions.first.map { batchPromptIDs.contains($0.promptID) } ?? false
        try repository.transaction { try repository.purgeFolderBatch(rootID: id) }
        if wasLoaded { try loadRevisions(for: nil) }
        try reload()
    }

    func purgeAllTrash() throws {
        let loadedPromptID = revisions.first?.promptID
        let loadedWasTrashed = prompts.first(where: { $0.id == loadedPromptID })?.deletedAt != nil
        try repository.transaction { try repository.purgeAllTrash() }
        if loadedWasTrashed { try loadRevisions(for: nil) }
        try reload()
    }

    private func subtreeFolderIDs(rootedAt id: Int, in all: [Folder]) -> [Int] {
        var result: [Int] = []
        var queue = [id]
        while let current = queue.popLast() {
            result.append(current)
            queue.append(contentsOf: all.filter { $0.parentID == current }.map(\.id))
        }
        return result
    }

    func moveFolder(_ id: Int, to parentID: Int?) throws {
        guard folders.contains(where: { $0.id == id }) else { throw StoreError.invalidInput("文件夹不存在") }
        if let parentID {
            guard parentID != id else { throw StoreError.invalidInput("不能把文件夹移动到自身") }
            var cursor: Int? = parentID
            while let current = cursor {
                if current == id { throw StoreError.invalidInput("不能把文件夹移动到自己的子文件夹") }
                guard let folder = folders.first(where: { $0.id == current }) else { break }
                cursor = folder.parentID
            }
        }
        try repository.moveFolder(id: id, parentID: parentID)
        try reload()
    }

    // MARK: - 提示词与草稿

    @discardableResult
    func createDraftPrompt(folderID: Int?, defaultTitle: String = "未命名提示词") throws -> Int {
        let id = try repository.createPrompt(folderID: folderID, defaultTitle: defaultTitle)
        try reload()
        return id
    }

    /// 暂存草稿。若当前工作起点是虚节点，也同步更新这个虚节点的内容；
    /// 返回虚节点 ID，界面据此把选中保持在虚节点上。
    @discardableResult
    func saveDraft(promptID: Int, title: String, body: String, tags: String,
                   styles: [PlaceholderStyle] = []) throws -> Int? {
        guard let prompt = prompts.first(where: { $0.id == promptID }) else {
            throw StoreError.invalidInput("提示词不存在")
        }
        let normalizedTags = TagText.normalized(tags)
        // 直接用数据库查虚节点：多窗格时内存里的 revisions 可能属于别的提示词。
        let pendingID = repository.pendingRevisionID(promptID: promptID, baseRevisionID: prompt.baseID)
        try repository.transaction {
            try repository.updateDraft(promptID: promptID, title: title, body: body,
                                       tags: normalizedTags, styles: styles, savedAt: Date())
            if let pendingID {
                try repository.updateRevisionContent(revisionID: pendingID, title: title, body: body,
                                                     tags: normalizedTags, styles: styles)
            }
        }
        try reload()
        if pendingID != nil, revisions.first?.promptID == promptID {
            try loadRevisions(for: promptID)
        }
        return pendingID
    }

    /// 只改提示词名称：正文、标签、占位符和简介/作者都保持原样。
    /// 走 `saveDraft` 是为了同时更新可能存在的虚节点标题，并让界面拿到新列表。
    func renamePrompt(_ promptID: Int, title: String) throws {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw StoreError.invalidInput("提示词名称不能为空") }
        guard let prompt = prompts.first(where: { $0.id == promptID }),
              prompt.deletedAt == nil else {
            throw StoreError.invalidInput("提示词不存在")
        }
        guard prompt.title != clean else { return }
        _ = try saveDraft(promptID: promptID, title: clean, body: prompt.body,
                          tags: prompt.tags, styles: prompt.placeholderStyles)
    }

    func saveMetadata(promptID: Int, summary: String, author: String) throws {
        guard prompts.contains(where: { $0.id == promptID }) else {
            throw StoreError.invalidInput("提示词不存在")
        }
        try repository.updateMetadata(promptID: promptID, summary: summary, author: author)
        try reload()
    }

    func saveTags(promptID: Int, tags: String) throws {
        guard prompts.contains(where: { $0.id == promptID }) else {
            throw StoreError.invalidInput("提示词不存在")
        }
        try repository.updateTags(promptID: promptID, tags: TagText.normalized(tags))
        try reload()
    }

    func movePrompt(_ promptID: Int, to folderID: Int?) throws {
        try repository.movePrompt(id: promptID, folderID: folderID)
        try reload()
    }

    func trashPrompt(_ id: Int) throws {
        try repository.trashPrompt(id: id, at: Date())
        try reload()
    }

    func restorePrompt(_ id: Int) throws {
        guard let prompt = prompts.first(where: { $0.id == id }), prompt.deletedAt != nil else {
            throw StoreError.invalidInput("提示词不在垃圾桶中")
        }
        guard prompt.trashFolderID == nil else {
            throw StoreError.invalidInput("请先恢复它所在的文件夹")
        }
        try repository.restorePrompt(id: id)
        try reload()
    }

    func deletePrompt(_ id: Int) throws {
        guard prompts.contains(where: { $0.id == id && $0.deletedAt != nil }) else {
            throw StoreError.invalidInput("只能永久删除垃圾桶中的提示词")
        }
        let wasLoaded = revisions.first?.promptID == id || branches.first?.promptID == id
        try repository.deletePrompt(id: id)
        if wasLoaded { try loadRevisions(for: nil) }
        try reload()
    }

    // MARK: - 提交与分支

    @discardableResult
    func commit(promptID: Int, versionName: String, note: String) throws -> Int {
        try commit(promptID: promptID, versionName: versionName, summary: note, details: "")
    }

    @discardableResult
    func commit(promptID: Int, versionName: String, summary: String, details: String) throws -> Int {
        guard let prompt = prompts.first(where: { $0.id == promptID }) else {
            throw StoreError.invalidInput("提示词不存在")
        }
        let base = revisions.first(where: { $0.id == prompt.baseID })
        if let base, base.locked {
            throw StoreError.invalidInput("当前工作起点已上锁，请先解锁或从节点新建分支")
        }
        let title = prompt.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw StoreError.invalidInput("提交前请填写标题") }
        let name = versionName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty, try repository.revisionID(promptID: promptID, versionName: name) != nil {
            throw StoreError.invalidInput("版本名已存在")
        }

        // 虚节点提交：直接固化这一行，版本号在创建虚节点时已经占用并推进。
        if let base, base.pending {
            // 虚节点是用户显式创建的分支节点，即使内容与来源相同也允许提交变实。
            let newID = try repository.transaction {
                try repository.solidifyPending(
                    revisionID: base.id, title: title, body: prompt.body, tags: prompt.tags,
                    versionName: name, summary: summary, details: details,
                    styles: prompt.placeholderStyles, createdAt: Date())
                if let branchID = base.branchID {
                    try repository.updateBranchTip(branchID: branchID, tipID: base.id)
                }
                return base.id
            }
            try reload()
            try loadRevisions(for: promptID)
            return newID
        }

        if let base,
           base.title == title && base.body == prompt.body &&
           base.placeholderStyles == prompt.placeholderStyles {
            throw StoreError.invalidInput("内容与工作起点相同，无需提交")
        }

        let newID = try repository.transaction {
            var branchID = prompt.branchID
            let tip = branches.first(where: { $0.id == branchID })?.tipID
            if prompt.baseID != tip, let baseID = prompt.baseID {
                let forkNumber = revisions.first { $0.id == baseID }?.number ?? 0
                branchID = try repository.insertBranch(
                    promptID: promptID,
                    name: VersionRules.nextForkName(forkingAt: forkNumber, existing: Set(branches.map(\.name))),
                    tipID: baseID, originID: baseID)
            }
            let revisionID = try repository.insertRevision(
                promptID: promptID, number: try repository.nextNumber(promptID: promptID),
                title: title, body: prompt.body, tags: prompt.tags, createdAt: Date(),
                parentID: prompt.baseID, branchID: branchID, versionName: name,
                summary: summary, details: details, styles: prompt.placeholderStyles)
            if let branchID { try repository.updateBranchTip(branchID: branchID, tipID: revisionID) }
            try repository.updateHeadAfterCommit(promptID: promptID, revisionID: revisionID, branchID: branchID)
            return revisionID
        }
        try reload()
        try loadRevisions(for: promptID)
        return newID
    }

    @discardableResult
    func newBranch(promptID: Int, from revisionID: Int, name: String) throws -> Int {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw StoreError.invalidInput("分支名称不能为空") }
        if let reason = VersionRules.newBranchEligibility(in: graph(promptID: promptID), revisionID: revisionID) {
            throw StoreError.invalidInput(reason)
        }
        guard let source = revisions.first(where: { $0.id == revisionID && $0.promptID == promptID }) else {
            throw StoreError.invalidInput("版本不存在")
        }
        let branchID = try repository.transaction {
            let branchID = try repository.insertBranch(promptID: promptID, name: clean,
                                                       tipID: revisionID, originID: revisionID)
            // 分支一建立就生成一个未提交的虚节点，内容先从来源节点复制。
            let pendingID = try repository.insertRevision(
                promptID: promptID, number: try repository.nextNumber(promptID: promptID),
                title: source.title, body: source.body, tags: source.tags, createdAt: Date(),
                parentID: source.id, branchID: branchID, versionName: "",
                summary: source.summary, details: source.details,
                styles: source.placeholderStyles, pending: true)
            try repository.advanceNextNumber(promptID: promptID)
            try repository.updateBranchTip(branchID: branchID, tipID: pendingID)
            try repository.checkoutDraft(promptID: promptID, revisionID: pendingID, branchID: branchID, at: Date())
            return branchID
        }
        try reload()
        try loadRevisions(for: promptID)
        return branchID
    }

    /// 放弃新建分支时生成的虚节点：删掉它和只属于它的空分支，回到来源节点。
    @discardableResult
    func discardPending(promptID: Int, revisionID: Int) throws -> Int {
        guard let node = revisions.first(where: { $0.id == revisionID && $0.promptID == promptID && $0.pending }) else {
            throw StoreError.invalidInput("暂存节点不存在")
        }
        guard branches.first(where: { $0.id == node.branchID })?.tipID == revisionID else {
            throw StoreError.invalidInput("只能放弃分支末端的暂存节点")
        }
        guard !revisions.contains(where: { $0.parentID == revisionID }) else {
            throw StoreError.invalidInput("暂存节点下面还有版本")
        }
        guard let parentID = node.parentID,
              let parent = revisions.first(where: { $0.id == parentID }) else {
            throw StoreError.invalidInput("找不到暂存节点的来源版本")
        }
        let branchID = node.branchID
        let branchOnlyHasPending = !revisions.contains { $0.branchID == branchID && $0.id != revisionID }
        // 放弃后回到来源分支当前的末节点，而不是把工作起点停在过去的来源节点上。
        let returnID = branches.first(where: { $0.id == parent.branchID })?.tipID ?? parentID
        let returnRevision = revisions.first(where: { $0.id == returnID }) ?? parent
        try repository.transaction {
            try repository.deleteRevision(id: revisionID)
            if branchOnlyHasPending, let branchID {
                try repository.deleteBranch(id: branchID)
            } else if let branchID {
                try repository.setBranchTip(branchID: branchID, tipID: parentID)
            }
            try repository.checkoutDraft(promptID: promptID, revisionID: returnRevision.id,
                                         branchID: returnRevision.branchID, at: Date())
        }
        try reload()
        try loadRevisions(for: promptID)
        return returnRevision.id
    }

    func renameRevision(promptID: Int, revisionID: Int, name: String) throws {
        guard let node = revisions.first(where: { $0.id == revisionID && $0.promptID == promptID }) else {
            throw StoreError.invalidInput("版本不存在")
        }
        guard !node.locked else { throw StoreError.invalidInput("已上锁的节点不能重命名") }
        guard !node.archived else { throw StoreError.invalidInput("灰色节点不能重命名") }
        guard !node.pending else { throw StoreError.invalidInput("暂存节点不能重命名，提交时再填写版本名") }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty, let existing = try repository.revisionID(promptID: promptID, versionName: clean),
           existing != revisionID {
            throw StoreError.invalidInput("版本名已存在")
        }
        try repository.renameRevision(revisionID: revisionID, versionName: clean)
        try loadRevisions(for: promptID)
    }

    func lock(_ revisionID: Int, promptID: Int) throws {
        if let reason = VersionRules.lockEligibility(in: graph(promptID: promptID), revisionID: revisionID) {
            throw StoreError.invalidInput(reason)
        }
        try repository.setLocked(revisionID: revisionID, locked: true)
        try loadRevisions(for: promptID)
    }

    func unlock(_ revisionID: Int, promptID: Int) throws {
        guard revisions.contains(where: { $0.id == revisionID && $0.promptID == promptID && $0.locked }) else {
            throw StoreError.invalidInput("节点未上锁")
        }
        try repository.setLocked(revisionID: revisionID, locked: false)
        try loadRevisions(for: promptID)
    }

    func mergeEligibility(promptID: Int, sourceID: Int, targetBranchID: Int) -> String? {
        VersionRules.mergeEligibility(in: graph(promptID: promptID),
                                      sourceID: sourceID, targetBranchID: targetBranchID)
    }

    /// 把 sourceID 的内容复制成目标分支末端的新节点，并用 mergedFromID 记录虚线来源。
    /// 合并后工作起点切到新节点，后续提交自然落在目标分支上。
    @discardableResult
    func merge(promptID: Int, sourceID: Int, into targetBranchID: Int) throws -> Int {
        if let reason = mergeEligibility(promptID: promptID, sourceID: sourceID, targetBranchID: targetBranchID) {
            throw StoreError.invalidInput(reason)
        }
        guard let source = revisions.first(where: { $0.id == sourceID && $0.promptID == promptID }),
              let target = branches.first(where: { $0.id == targetBranchID && $0.promptID == promptID }),
              let tipID = target.tipID else {
            throw StoreError.invalidInput("无法合并所选版本")
        }
        let newID = try repository.transaction {
            let revisionID = try repository.insertRevision(
                promptID: promptID, number: try repository.nextNumber(promptID: promptID),
                title: source.title, body: source.body, tags: source.tags, createdAt: Date(),
                parentID: tipID, branchID: targetBranchID, versionName: "",
                summary: source.summary, details: source.details, styles: source.placeholderStyles,
                mergedFromID: source.id)
            try repository.updateBranchTip(branchID: targetBranchID, tipID: revisionID)
            try repository.updateHeadAfterCommit(promptID: promptID, revisionID: revisionID,
                                                 branchID: targetBranchID)
            try repository.checkoutDraft(promptID: promptID, revisionID: revisionID,
                                         branchID: targetBranchID, at: Date())
            return revisionID
        }
        try reload()
        try loadRevisions(for: promptID)
        return newID
    }

    func checkout(promptID: Int, revisionID: Int, branchID: Int? = nil) throws {
        guard let revision = revisions.first(where: { $0.id == revisionID && !$0.archived }) else {
            throw StoreError.invalidInput("版本不可用")
        }
        guard !revision.locked else { throw StoreError.invalidInput("已上锁的节点不能作为工作起点") }
        try repository.transaction {
            try repository.checkoutDraft(promptID: promptID, revisionID: revisionID,
                                         branchID: branchID ?? revision.branchID, at: Date())
        }
        try reload()
        try loadRevisions(for: promptID)
    }

    // MARK: - 折叠与灰色节点

    func foldEligibility(promptID: Int, ids: [Int]) -> String? {
        VersionRules.foldEligibility(in: graph(promptID: promptID), ids: ids)
    }

    func fold(promptID: Int, ids: [Int]) throws {
        if let reason = foldEligibility(promptID: promptID, ids: ids) {
            throw StoreError.invalidInput(reason)
        }
        let ordered = ids.compactMap { id in revisions.first { $0.id == id } }.sorted { $0.number < $1.number }
        guard let branchID = ordered.first?.branchID else { throw StoreError.invalidInput("无法折叠所选版本") }
        try repository.insertFoldGroup(promptID: promptID, branchID: branchID,
                                       firstID: ordered.first!.id, lastID: ordered.last!.id, count: ids.count)
        try loadRevisions(for: promptID)
    }

    func unfold(_ groupID: Int, promptID: Int) throws {
        try repository.deleteFoldGroup(id: groupID)
        try loadRevisions(for: promptID)
    }

    func archive(_ revisionID: Int, promptID: Int) throws {
        if let reason = VersionRules.archiveEligibility(in: graph(promptID: promptID), revisionID: revisionID) {
            throw StoreError.invalidInput(reason)
        }
        guard let node = revisions.first(where: { $0.id == revisionID && $0.promptID == promptID }) else {
            throw StoreError.invalidInput("版本不存在")
        }
        // 首个版本没有父节点：变灰会把 base / tip 写成 NULL，之后再提交就会多出一个根。
        guard let ancestor = nearestActiveAncestor(of: node) else {
            throw StoreError.invalidInput("首个版本不能变为灰色节点")
        }
        let isTip = branches.first(where: { $0.id == node.branchID })?.tipID == revisionID
        let prompt = prompts.first(where: { $0.id == promptID })
        let isBase = prompt?.baseID == revisionID
        if isBase, let prompt,
           (prompt.title != node.title || prompt.body != node.body ||
            prompt.placeholderStyles != node.placeholderStyles) {
            throw StoreError.invalidInput("当前节点有未提交修改，请先处理后再变为灰色节点")
        }
        let removedGroups = groups(containing: node)
        try repository.transaction {
            for group in removedGroups {
                try repository.deleteFoldGroup(id: group.id)
            }
            try repository.setArchived(revisionID: revisionID, archived: true)
            if isTip, let branchID = node.branchID {
                try repository.setBranchTip(branchID: branchID, tipID: ancestor)
            }
            if isBase {
                try repository.checkoutDraft(promptID: promptID, revisionID: ancestor,
                                             branchID: node.branchID, at: Date())
            }
        }
        try reload()
        try loadRevisions(for: promptID)
    }

    func unarchive(_ revisionID: Int, promptID: Int) throws {
        guard let node = revisions.first(where: { $0.id == revisionID && $0.promptID == promptID && $0.archived }) else {
            throw StoreError.invalidInput("灰色节点不存在")
        }
        let ancestorID = nearestActiveAncestor(of: node)
        let restoreTip = branches.contains { $0.id == node.branchID && $0.tipID == ancestorID }
        let restoreBase = prompts.first(where: { $0.id == promptID })?.baseID == ancestorID
        if restoreBase, let ancestor = revisions.first(where: { $0.id == ancestorID }),
           let prompt = prompts.first(where: { $0.id == promptID }),
           (prompt.title != ancestor.title || prompt.body != ancestor.body ||
            prompt.placeholderStyles != ancestor.placeholderStyles) {
            throw StoreError.invalidInput("当前节点有未提交修改，请先处理后再恢复灰色节点")
        }
        try repository.transaction {
            try repository.setArchived(revisionID: revisionID, archived: false)
            if restoreTip, let branchID = node.branchID {
                try repository.updateBranchTip(branchID: branchID, tipID: revisionID)
            }
            if restoreBase {
                try repository.checkoutDraft(promptID: promptID, revisionID: revisionID,
                                             branchID: node.branchID, at: Date())
            }
        }
        try reload()
        try loadRevisions(for: promptID)
    }

    /// 彻底删除灰色节点：把它的子版本接到它的父版本上，再删掉这一行。
    func purgeArchivedRevision(promptID: Int, revisionID: Int) throws {
        guard let node = revisions.first(where: { $0.id == revisionID && $0.promptID == promptID && $0.archived }) else {
            throw StoreError.invalidInput("灰色节点不存在")
        }
        guard !node.locked else { throw StoreError.invalidInput("已上锁的节点不能彻底删除") }
        guard let ancestor = nearestActiveAncestor(of: node) else {
            throw StoreError.invalidInput("首个版本不能彻底删除")
        }
        let isTip = branches.first(where: { $0.id == node.branchID })?.tipID == revisionID
        let isBase = prompts.first(where: { $0.id == promptID })?.baseID == revisionID
        let removedGroups = groups(containing: node)
        try repository.transaction {
            for group in removedGroups {
                try repository.deleteFoldGroup(id: group.id)
            }
            if isTip, let branchID = node.branchID {
                try repository.setBranchTip(branchID: branchID, tipID: ancestor)
            }
            if isBase {
                try repository.setBaseRevision(promptID: promptID, revisionID: ancestor)
            }
            try repository.clearMergeReferences(to: revisionID)
            try repository.deleteRevisionAndReparent(promptID: promptID,
                                                     revisionID: revisionID,
                                                     parentID: node.parentID)
        }
        try reload()
        try loadRevisions(for: promptID)
    }

    private func nearestActiveAncestor(of node: Revision) -> Int? {
        var current = node.parentID
        while let id = current {
            guard let revision = revisions.first(where: { $0.id == id }) else { return nil }
            if !revision.archived { return id }
            current = revision.parentID
        }
        return nil
    }

    private func groups(containing node: Revision) -> [FoldGroup] {
        foldGroups.filter { group in
            guard group.branchID == node.branchID,
                  let first = revisions.first(where: { $0.id == group.firstID }),
                  let last = revisions.first(where: { $0.id == group.lastID }) else { return false }
            return first.number <= node.number && node.number <= last.number
        }
    }

    func removeVersionEligibility(promptID: Int, revisionID: Int?) -> String? {
        VersionRules.removeEligibility(in: graph(promptID: promptID), revisionID: revisionID)
    }

    func removeVersion(promptID: Int, revisionID: Int) throws {
        if let reason = removeVersionEligibility(promptID: promptID, revisionID: revisionID) {
            throw StoreError.invalidInput(reason)
        }
        guard let node = revisions.first(where: { $0.id == revisionID }) else {
            throw StoreError.invalidInput("当前没有正式版本")
        }
        var parentID = node.parentID
        while let id = parentID, let parent = revisions.first(where: { $0.id == id }), parent.archived {
            parentID = parent.parentID
        }
        guard let parentID else { throw StoreError.invalidInput("找不到可恢复的上一版本") }
        try repository.transaction {
            try repository.setArchived(revisionID: revisionID, archived: true)
            try repository.moveBranchTipIfNeeded(branchID: node.branchID, from: revisionID, to: parentID)
            try repository.checkoutDraft(promptID: promptID, revisionID: parentID, branchID: node.branchID, at: Date())
        }
        try reload()
        try loadRevisions(for: promptID)
    }

    // MARK: - 工作台

    func loadWorkbench() throws -> WorkbenchState {
        guard let json = try repository.workbenchJSON() else { return WorkbenchState() }
        return try JSONDecoder().decode(WorkbenchState.self, from: Data(json.utf8))
    }

    func saveWorkbench(_ value: WorkbenchState) throws {
        let data = try JSONEncoder().encode(value)
        try repository.saveWorkbenchJSON(String(decoding: data, as: UTF8.self))
    }

    // MARK: - 快捷球

    func loadQuickBall() throws -> QuickBallSettings {
        guard let json = try repository.quickBallJSON() else { return QuickBallSettings() }
        return try JSONDecoder().decode(QuickBallSettings.self, from: Data(json.utf8))
    }

    func saveQuickBall(_ value: QuickBallSettings) throws {
        let data = try JSONEncoder().encode(value)
        try repository.saveQuickBallJSON(String(decoding: data, as: UTF8.self))
    }

    @discardableResult
    func saveWorkbenchAsPrompt(_ value: WorkbenchState, title: String, tags: String, folderID: Int?) throws -> Int {
        let combined = value.combined()
        return try savePromptDraft(title: title, body: combined.body, tags: tags,
                                   folderID: folderID, styles: combined.styles)
    }

    /// 用一段现成正文（导出预览的成品）新建草稿提示词。
    @discardableResult
    func savePromptDraft(title: String, body: String, tags: String, folderID: Int?,
                         styles: [PlaceholderStyle]) throws -> Int {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw StoreError.invalidInput("请填写标题") }
        guard !body.isEmpty else { throw StoreError.invalidInput("没有可保存的内容") }
        let id = try repository.createDraftPrompt(title: clean, body: body, tags: tags,
                                                  folderID: folderID, styles: styles, savedAt: Date())
        try reload()
        return id
    }

    // MARK: - 内部

    private func graph(promptID: Int) -> VersionGraph {
        VersionGraph(promptID: promptID,
                     baseID: prompts.first(where: { $0.id == promptID })?.baseID,
                     revisions: revisions, branches: branches, foldGroups: foldGroups)
    }
}
