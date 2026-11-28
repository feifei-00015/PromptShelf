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

    init(databaseURL: URL? = nil) throws {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PromptShelf", isDirectory: true)
        let url = databaseURL ?? support.appendingPathComponent("prompts.sqlite")
        let database = try Database(url: url)
        try database.migrate()
        repository = PromptRepository(database: database)
        try reload()
    }

    /// 仅测试与调试使用：直接执行 SQL 或检查底层连接。
    var database: Database { repository.database }

    func reload() throws {
        folders = try repository.folders()
        trashedFolders = try repository.deletedFolders()
        prompts = try repository.prompts()
    }

    func loadRevisions(for promptID: Int?) throws {
        guard let promptID else {
            revisions = []; branches = []; foldGroups = []
            return
        }
        revisions = try repository.revisions(promptID: promptID)
        branches = try repository.branches(promptID: promptID)
        foldGroups = try repository.foldGroups(promptID: promptID)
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
    func createDraftPrompt(folderID: Int?) throws -> Int {
        let id = try repository.createPrompt(folderID: folderID)
        try reload()
        return id
    }

    func saveDraft(promptID: Int, title: String, body: String, tags: String,
                   styles: [PlaceholderStyle] = []) throws {
        guard prompts.contains(where: { $0.id == promptID }) else { throw StoreError.invalidInput("提示词不存在") }
        try repository.updateDraft(promptID: promptID, title: title, body: body,
                                   tags: TagText.normalized(tags), styles: styles, savedAt: Date())
        try reload()
    }

    func saveMetadata(promptID: Int, summary: String, author: String) throws {
        guard prompts.contains(where: { $0.id == promptID }) else {
            throw StoreError.invalidInput("提示词不存在")
        }
        try repository.updateMetadata(promptID: promptID, summary: summary, author: author)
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
        let title = prompt.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw StoreError.invalidInput("提交前请填写标题") }
        let name = versionName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty, try repository.revisionID(promptID: promptID, versionName: name) != nil {
            throw StoreError.invalidInput("版本名已存在")
        }
        if let base = revisions.first(where: { $0.id == prompt.baseID }),
           base.title == title && base.body == prompt.body && base.tags == prompt.tags &&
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
        guard revisions.contains(where: { $0.id == revisionID && !$0.archived }) else {
            throw StoreError.invalidInput("只能从正常版本创建分支")
        }
        let branchID = try repository.transaction {
            let branchID = try repository.insertBranch(promptID: promptID, name: clean, tipID: revisionID, originID: revisionID)
            try repository.checkoutDraft(promptID: promptID, revisionID: revisionID, branchID: branchID, at: Date())
            return branchID
        }
        try reload()
        try loadRevisions(for: promptID)
        return branchID
    }

    func renameBranch(_ id: Int, name: String, promptID: Int) throws {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw StoreError.invalidInput("分支名称不能为空") }
        try repository.renameBranch(id: id, name: clean)
        try loadRevisions(for: promptID)
    }

    func checkout(promptID: Int, revisionID: Int, branchID: Int? = nil) throws {
        guard let revision = revisions.first(where: { $0.id == revisionID && !$0.archived }) else {
            throw StoreError.invalidInput("版本不可用")
        }
        try repository.transaction {
            try repository.checkoutDraft(promptID: promptID, revisionID: revisionID,
                                         branchID: branchID ?? revision.branchID, at: Date())
        }
        try reload()
        try loadRevisions(for: promptID)
    }

    func switchBranch(promptID: Int, branchID: Int) throws {
        guard let branch = branches.first(where: { $0.id == branchID }), let tip = branch.tipID else {
            throw StoreError.invalidInput("分支没有可用版本")
        }
        try checkout(promptID: promptID, revisionID: tip, branchID: branchID)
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
        let ancestor = nearestActiveAncestor(of: node)
        let isTip = branches.first(where: { $0.id == node.branchID })?.tipID == revisionID
        let isBase = prompts.first(where: { $0.id == promptID })?.baseID == revisionID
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
                try repository.setBaseRevision(promptID: promptID, revisionID: ancestor)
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
        try repository.transaction {
            try repository.setArchived(revisionID: revisionID, archived: false)
            if restoreTip, let branchID = node.branchID {
                try repository.updateBranchTip(branchID: branchID, tipID: revisionID)
            }
            if restoreBase {
                try repository.setBaseRevision(promptID: promptID, revisionID: revisionID)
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
        guard !branches.contains(where: { $0.originID == revisionID }) &&
              !revisions.contains(where: { $0.parentID == revisionID && $0.branchID != node.branchID }) else {
            throw StoreError.invalidInput("分叉点不能彻底删除")
        }
        let ancestor = nearestActiveAncestor(of: node)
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

    @discardableResult
    func saveWorkbenchAsPrompt(_ value: WorkbenchState, title: String, tags: String, folderID: Int?) throws -> Int {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw StoreError.invalidInput("请填写标题") }
        let combined = value.combined()
        guard !combined.body.isEmpty else { throw StoreError.invalidInput("工作台没有可保存的内容") }
        let id = try repository.createDraftPrompt(title: clean, body: combined.body, tags: tags,
                                                  folderID: folderID, styles: combined.styles, savedAt: Date())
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