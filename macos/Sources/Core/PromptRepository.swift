import Foundation

/// 持久化层：只负责 SQL、行映射与事务单元，不含业务判断。
final class PromptRepository {
    let database: Database

    init(database: Database) {
        self.database = database
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try database.transaction(body)
    }

    // MARK: - 读取

    func folders() throws -> [Folder] {
        try database.query("""
            SELECT id, parent_id, name, deleted_at, trash_root_id FROM folders
            WHERE deleted_at IS NULL ORDER BY name COLLATE NOCASE
            """) { self.folder(from: $0) }
    }

    func deletedFolders() throws -> [Folder] {
        try database.query("""
            SELECT id, parent_id, name, deleted_at, trash_root_id FROM folders
            WHERE deleted_at IS NOT NULL ORDER BY name COLLATE NOCASE
            """) { self.folder(from: $0) }
    }

    func allFolders() throws -> [Folder] {
        try database.query("SELECT id, parent_id, name, deleted_at, trash_root_id FROM folders ORDER BY name COLLATE NOCASE") {
            self.folder(from: $0)
        }
    }

    private func folder(from row: Row) -> Folder {
        Folder(id: row.int(0), parentID: row.optionalInt(1), name: row.text(2),
               deletedAt: row.optionalDouble(3).map(Date.init(timeIntervalSince1970:)),
               trashRootID: row.optionalInt(4))
    }

    func prompts() throws -> [Prompt] {
        try database.query("""
            SELECT p.id, p.folder_id, COALESCE(p.draft_title, '未命名提示词'),
                   COALESCE(p.draft_body, ''), COALESCE(p.draft_tags, ''),
                   COALESCE(b.number, 0), COALESCE(p.draft_saved_at, 0), p.branch_id, p.base_revision_id,
                   p.deleted_at, COALESCE(p.draft_placeholder_styles, '[]'), p.trash_folder_id,
                   COALESCE(p.summary, ''), COALESCE(p.author, '')
            FROM prompts p LEFT JOIN revisions b ON b.id = p.base_revision_id
            ORDER BY p.draft_saved_at DESC, p.id DESC
            """) { row in
            Prompt(id: row.int(0), folderID: row.optionalInt(1), title: row.text(2), body: row.text(3),
                   tags: row.text(4), version: row.int(5), updatedAt: Date(timeIntervalSince1970: row.double(6)),
                   branchID: row.optionalInt(7), baseID: row.optionalInt(8),
                   deletedAt: row.optionalDouble(9).map(Date.init(timeIntervalSince1970:)),
                   placeholderStyles: decodePlaceholderStyles(row.text(10)),
                   trashFolderID: row.optionalInt(11),
                   summary: row.text(12), author: row.text(13))
        }
    }

    func revisions(promptID: Int) throws -> [Revision] {
        try database.query("""
            SELECT id, prompt_id, number, title, body, tags, created_at,
                   parent_id, branch_id, COALESCE(version_name, ''), COALESCE(note, ''), COALESCE(archived, 0),
                   COALESCE(summary, ''), COALESCE(details, ''), COALESCE(placeholder_styles, '[]'),
                   COALESCE(locked, 0), merged_from_id, COALESCE(pending, 0)
            FROM revisions WHERE prompt_id = ? ORDER BY number DESC
            """, [String(promptID)]) { row in
            Revision(id: row.int(0), promptID: row.int(1), number: row.int(2), title: row.text(3),
                     body: row.text(4), tags: row.text(5), createdAt: Date(timeIntervalSince1970: row.double(6)),
                     parentID: row.optionalInt(7), branchID: row.optionalInt(8), versionName: row.text(9),
                     note: row.text(10), summary: row.text(12), details: row.text(13), archived: row.int(11) != 0,
                     placeholderStyles: decodePlaceholderStyles(row.text(14)),
                     locked: row.int(15) != 0, mergedFromID: row.optionalInt(16),
                     pending: row.int(17) != 0)
        }
    }

    func branches(promptID: Int) throws -> [PromptBranch] {
        try database.query("SELECT id, prompt_id, name, tip_id, origin_id FROM branches WHERE prompt_id = ? ORDER BY id",
                           [String(promptID)]) { row in
            PromptBranch(id: row.int(0), promptID: row.int(1), name: row.text(2), tipID: row.optionalInt(3), originID: row.optionalInt(4))
        }
    }

    func foldGroups(promptID: Int) throws -> [FoldGroup] {
        try database.query("SELECT id, prompt_id, branch_id, first_id, last_id, count FROM fold_groups WHERE prompt_id = ? ORDER BY id",
                           [String(promptID)]) { row in
            FoldGroup(id: row.int(0), promptID: row.int(1), branchID: row.int(2), firstID: row.int(3), lastID: row.int(4), count: row.int(5))
        }
    }

    // MARK: - 文件夹

    func insertFolder(name: String, parentID: Int?) throws -> Int {
        let id = try database.nextSyncSafeID("folder")
        try database.execute("INSERT INTO folders(id, parent_id, name) VALUES (?, ?, ?)", [String(id), parentID.map(String.init), name])
        return id
    }

    func renameFolder(id: Int, name: String) throws {
        try database.execute("UPDATE folders SET name = ? WHERE id = ?", [name, String(id)])
    }

    func moveFolder(id: Int, parentID: Int?) throws {
        try database.execute("UPDATE folders SET parent_id = ? WHERE id = ?", [parentID.map(String.init), String(id)])
    }

    /// 已经在垃圾桶里的条目不再改批次归属：否则先删子文件夹、再删父文件夹时，
    /// 子文件夹会被并进父批次，单独恢复就会失败。
    func markFolderTrashed(id: Int, at date: Date, rootID: Int) throws {
        try database.execute("""
            UPDATE folders SET deleted_at = COALESCE(deleted_at, ?), trash_root_id = COALESCE(trash_root_id, ?)
            WHERE id = ? AND deleted_at IS NULL
            """, [String(date.timeIntervalSince1970), String(rootID), String(id)])
    }

    func markPromptTrashedInFolder(id: Int, at date: Date, rootID: Int) throws {
        try database.execute("""
            UPDATE prompts SET deleted_at = COALESCE(deleted_at, ?), trash_folder_id = COALESCE(trash_folder_id, ?)
            WHERE id = ? AND deleted_at IS NULL
            """, [String(date.timeIntervalSince1970), String(rootID), String(id)])
    }

    func restoreFolderBatch(rootID: Int) throws {
        try database.execute("UPDATE folders SET deleted_at = NULL, trash_root_id = NULL WHERE trash_root_id = ?",
                             [String(rootID)])
        try database.execute("UPDATE prompts SET deleted_at = NULL, trash_folder_id = NULL WHERE trash_folder_id = ?",
                             [String(rootID)])
    }

    /// 永久删除一个文件夹批次：先删提示词，再删文件夹，避免外键把提示词移到根目录。
    func purgeFolderBatch(rootID: Int) throws {
        let folderIDs = try database.query("SELECT id FROM folders WHERE trash_root_id = ?", [String(rootID)]) { $0.int(0) }
        guard !folderIDs.isEmpty else { return }
        try deletePrompts(inFolders: folderIDs)
        try deleteFolders(folderIDs)
    }

    func purgeAllTrash() throws {
        // 正常数据里垃圾桶文件夹中的提示词都已标记删除；这里再带上文件夹条件兜底。
        try database.execute("""
            DELETE FROM prompts
            WHERE deleted_at IS NOT NULL
               OR folder_id IN (SELECT id FROM folders WHERE deleted_at IS NOT NULL)
            """)
        try database.execute("DELETE FROM folders WHERE deleted_at IS NOT NULL")
    }

    private func deletePrompts(inFolders ids: [Int]) throws {
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ", ")
        try database.execute("DELETE FROM prompts WHERE folder_id IN (\(placeholders))", ids.map { String($0) })
    }

    private func deleteFolders(_ ids: [Int]) throws {
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ", ")
        try database.execute("DELETE FROM folders WHERE id IN (\(placeholders))", ids.map { String($0) })
    }

    // MARK: - 提示词

    /// 新建提示词，同时建立主线分支。返回提示词 ID。
    func createPrompt(folderID: Int?, defaultTitle: String = "未命名提示词") throws -> Int {
        try database.transaction {
            let promptID = try database.nextSyncSafeID("prompt")
            try database.execute("INSERT INTO prompts(id, folder_id, draft_title) VALUES (?, ?, ?)",
                                 [String(promptID), folderID.map(String.init), defaultTitle])
            let branchID = try insertBranch(promptID: promptID, name: "main", tipID: nil, originID: nil)
            try database.execute("UPDATE prompts SET branch_id = ? WHERE id = ?", [String(branchID), String(promptID)])
            return promptID
        }
    }

    func updateMetadata(promptID: Int, summary: String, author: String) throws {
        try database.execute("UPDATE prompts SET summary = ?, author = ? WHERE id = ?",
                             [summary, author, String(promptID)])
    }

    func updateDraft(promptID: Int, title: String, body: String, tags: String,
                     styles: [PlaceholderStyle], savedAt: Date) throws {
        try database.execute("""
            UPDATE prompts SET draft_title = ?, draft_body = ?, draft_tags = ?, draft_placeholder_styles = ?, draft_saved_at = ?
            WHERE id = ?
            """, [title, body, tags, styles.jsonString, String(savedAt.timeIntervalSince1970), String(promptID)])
    }

    func movePrompt(id: Int, folderID: Int?) throws {
        try database.execute("UPDATE prompts SET folder_id = ? WHERE id = ?", [folderID.map(String.init), String(id)])
    }

    func trashPrompt(id: Int, at date: Date) throws {
        try database.execute("""
            UPDATE prompts SET deleted_at = ?, trash_folder_id = NULL WHERE id = ? AND deleted_at IS NULL
            """, [String(date.timeIntervalSince1970), String(id)])
    }

    func restorePrompt(id: Int) throws {
        try database.execute("UPDATE prompts SET deleted_at = NULL, trash_folder_id = NULL WHERE id = ? AND deleted_at IS NOT NULL",
                             [String(id)])
    }

    func deletePrompt(id: Int) throws {
        try database.execute("DELETE FROM prompts WHERE id = ?", [String(id)])
    }

    /// 把整段工作台拼装结果保存为一条新提示词草稿（不提交版本）。
    func createDraftPrompt(title: String, body: String, tags: String, folderID: Int?,
                           styles: [PlaceholderStyle], savedAt: Date) throws -> Int {
        try database.transaction {
            let promptID = try database.nextSyncSafeID("prompt")
            try database.execute("""
                INSERT INTO prompts(id, folder_id, draft_title, draft_body, draft_tags, draft_saved_at, draft_placeholder_styles)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """, [String(promptID), folderID.map(String.init), title, body, tags, String(savedAt.timeIntervalSince1970), styles.jsonString])
            let branchID = try insertBranch(promptID: promptID, name: "main", tipID: nil, originID: nil)
            try database.execute("UPDATE prompts SET branch_id = ? WHERE id = ?", [String(branchID), String(promptID)])
            return promptID
        }
    }

    // MARK: - 版本

    func revisionID(promptID: Int, versionName: String) throws -> Int? {
        try database.query("SELECT id FROM revisions WHERE prompt_id = ? AND version_name = ?",
                           [String(promptID), versionName]) { $0.int(0) }.first
    }

    func nextNumber(promptID: Int) throws -> Int {
        try database.query("SELECT next_number FROM prompts WHERE id = ?", [String(promptID)]) { $0.int(0) }.first ?? 1
    }

    func insertRevision(promptID: Int, number: Int, title: String, body: String, tags: String,
                        createdAt: Date, parentID: Int?, branchID: Int?, versionName: String,
                        summary: String, details: String, styles: [PlaceholderStyle],
                        locked: Bool = false, mergedFromID: Int? = nil,
                        pending: Bool = false) throws -> Int {
        let id = try database.nextSyncSafeID("revision")
        try database.execute("""
            INSERT INTO revisions(id, prompt_id, number, title, body, tags, created_at, parent_id, branch_id, version_name, note, summary, details, placeholder_styles, locked, merged_from_id, pending)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [String(id), String(promptID), String(number), title, body, tags, String(createdAt.timeIntervalSince1970),
                   parentID.map(String.init), branchID.map(String.init), versionName,
                   summary, summary, details, styles.jsonString, locked ? "1" : "0",
                   mergedFromID.map(String.init), pending ? "1" : "0"])
        return id
    }

    /// 查一条提示词当前的虚节点。不依赖调用方是否已经把这条提示词的版本图加载进内存。
    func pendingRevisionID(promptID: Int, baseRevisionID: Int?) -> Int? {
        guard let baseRevisionID else { return nil }
        return try? database.query("SELECT id FROM revisions WHERE prompt_id = ? AND id = ? AND pending = 1",
                                   [String(promptID), String(baseRevisionID)]) { $0.int(0) }.first
    }

    /// 虚节点会先占用一个版本号，提交或放弃后都不会复用，保证排序稳定。
    func advanceNextNumber(promptID: Int) throws {
        try database.execute("UPDATE prompts SET next_number = next_number + 1 WHERE id = ?", [String(promptID)])
    }

    func updateRevisionContent(revisionID: Int, title: String, body: String, tags: String,
                               styles: [PlaceholderStyle]) throws {
        try database.execute("""
            UPDATE revisions SET title = ?, body = ?, tags = ?, placeholder_styles = ? WHERE id = ?
            """, [title, body, tags, styles.jsonString, String(revisionID)])
    }

    /// 提交虚节点：写入最终内容与备注，清掉 pending，并把时间改为正式提交时间。
    func solidifyPending(revisionID: Int, title: String, body: String, tags: String,
                         versionName: String, summary: String, details: String,
                         styles: [PlaceholderStyle], createdAt: Date) throws {
        try database.execute("""
            UPDATE revisions SET title = ?, body = ?, tags = ?, version_name = ?, note = ?,
            summary = ?, details = ?, placeholder_styles = ?, created_at = ?, pending = 0
            WHERE id = ?
            """, [title, body, tags, versionName, summary, summary, details, styles.jsonString,
                   String(createdAt.timeIntervalSince1970), String(revisionID)])
    }

    func deleteRevision(id: Int) throws {
        try database.execute("DELETE FROM revisions WHERE id = ?", [String(id)])
    }

    func deleteBranch(id: Int) throws {
        try database.execute("DELETE FROM branches WHERE id = ?", [String(id)])
    }

    /// 提交后把工作起点、当前分支指向新版本，并推进版本号。
    func updateHeadAfterCommit(promptID: Int, revisionID: Int, branchID: Int?) throws {
        try database.execute("UPDATE prompts SET base_revision_id = ?, branch_id = ?, next_number = next_number + 1 WHERE id = ?",
                             [String(revisionID), branchID.map(String.init), String(promptID)])
    }

    func insertBranch(promptID: Int, name: String, tipID: Int?, originID: Int?) throws -> Int {
        let id = try database.nextSyncSafeID("branch")
        try database.execute("INSERT INTO branches(id, prompt_id, name, tip_id, origin_id) VALUES (?, ?, ?, ?, ?)",
                             [String(id), String(promptID), name, tipID.map(String.init), originID.map(String.init)])
        return id
    }

    func updateBranchTip(branchID: Int, tipID: Int) throws {
        try database.execute("UPDATE branches SET tip_id = ? WHERE id = ?", [String(tipID), String(branchID)])
    }

    func setBranchTip(branchID: Int, tipID: Int?) throws {
        try database.execute("UPDATE branches SET tip_id = ? WHERE id = ?",
                             [tipID.map(String.init), String(branchID)])
    }

    func setBaseRevision(promptID: Int, revisionID: Int?) throws {
        try database.execute("UPDATE prompts SET base_revision_id = ? WHERE id = ?",
                             [revisionID.map(String.init), String(promptID)])
    }

    /// 彻底删除灰色节点：所有子版本和以它为起点的分支都接到它的父版本上。
    func deleteRevisionAndReparent(promptID: Int, revisionID: Int, parentID: Int?) throws {
        try database.execute("UPDATE revisions SET parent_id = ? WHERE prompt_id = ? AND parent_id = ?",
                             [parentID.map(String.init), String(promptID), String(revisionID)])
        try database.execute("UPDATE branches SET origin_id = ? WHERE prompt_id = ? AND origin_id = ?",
                             [parentID.map(String.init), String(promptID), String(revisionID)])
        try database.execute("DELETE FROM revisions WHERE id = ? AND prompt_id = ?",
                             [String(revisionID), String(promptID)])
    }

    func moveBranchTipIfNeeded(branchID: Int?, from revisionID: Int, to newTipID: Int) throws {
        try database.execute("UPDATE branches SET tip_id = ? WHERE id = ? AND tip_id = ?",
                             [String(newTipID), branchID.map(String.init), String(revisionID)])
    }

    /// 把某个版本的内容写回草稿与工作起点。
    func checkoutDraft(promptID: Int, revisionID: Int, branchID: Int?, at date: Date) throws {
        try database.execute("""
            UPDATE prompts SET base_revision_id = ?, branch_id = ?, draft_title = (SELECT title FROM revisions WHERE id = ?),
            draft_body = (SELECT body FROM revisions WHERE id = ?),
            draft_placeholder_styles = (SELECT placeholder_styles FROM revisions WHERE id = ?),
            draft_saved_at = ? WHERE id = ?
            """, [String(revisionID), branchID.map(String.init), String(revisionID), String(revisionID),
                   String(revisionID), String(date.timeIntervalSince1970), String(promptID)])
    }

    func updateTags(promptID: Int, tags: String) throws {
        try database.execute("UPDATE prompts SET draft_tags = ? WHERE id = ?", [tags, String(promptID)])
    }

    func setArchived(revisionID: Int, archived: Bool) throws {
        try database.execute("UPDATE revisions SET archived = ? WHERE id = ?", [archived ? "1" : "0", String(revisionID)])
    }

    func setLocked(revisionID: Int, locked: Bool) throws {
        try database.execute("UPDATE revisions SET locked = ? WHERE id = ?", [locked ? "1" : "0", String(revisionID)])
    }

    func renameRevision(revisionID: Int, versionName: String) throws {
        try database.execute("UPDATE revisions SET version_name = ? WHERE id = ?",
                             [versionName, String(revisionID)])
    }

    /// 彻底删除合并来源前，把引用它的合并节点改成普通节点，避免留下悬空虚线。
    func clearMergeReferences(to revisionID: Int) throws {
        try database.execute("UPDATE revisions SET merged_from_id = NULL WHERE merged_from_id = ?",
                             [String(revisionID)])
    }

    func insertFoldGroup(promptID: Int, branchID: Int, firstID: Int, lastID: Int, count: Int) throws {
        let id = try database.nextSyncSafeID("fold")
        try database.execute("INSERT INTO fold_groups(id, prompt_id, branch_id, first_id, last_id, count) VALUES (?, ?, ?, ?, ?, ?)",
                             [String(id), String(promptID), String(branchID), String(firstID), String(lastID), String(count)])
    }

    func deleteFoldGroup(id: Int) throws {
        try database.execute("DELETE FROM fold_groups WHERE id = ?", [String(id)])
    }

    // MARK: - 元信息

    func metaValue(_ key: String) throws -> String? {
        try database.query("SELECT value FROM meta WHERE key = ?", [key]) { $0.text(0) }.first
    }

    func setMetaValue(_ key: String, _ value: String) throws {
        try database.execute("INSERT OR REPLACE INTO meta(key, value) VALUES (?, ?)", [key, value])
    }

    func promptCount() throws -> Int {
        try database.query("SELECT COUNT(*) FROM prompts") { $0.int(0) }.first ?? 0
    }

    /// 首次启动写入示例数据时使用：一次事务里插入提示词、分支与版本，不逐条重载。
    func insertSeedPrompt(folderID: Int?, title: String, body: String, tags: String,
                          summary: String, author: String, savedAt: Date) throws -> Int {
        let id = try database.nextSyncSafeID("prompt")
        try database.execute("""
            INSERT INTO prompts(id, folder_id, draft_title, draft_body, draft_tags, draft_saved_at,
                                draft_placeholder_styles, summary, author)
            VALUES (?, ?, ?, ?, ?, ?, '[]', ?, ?)
            """, [String(id), folderID.map(String.init), title, body, tags,
                   String(savedAt.timeIntervalSince1970), summary, author])
        return id
    }

    func setPromptHead(promptID: Int, branchID: Int, baseRevisionID: Int, nextNumber: Int) throws {
        try database.execute("UPDATE prompts SET branch_id = ?, base_revision_id = ?, next_number = ? WHERE id = ?",
                             [String(branchID), String(baseRevisionID), String(nextNumber), String(promptID)])
    }

    // MARK: - 工作台

    func workbenchJSON() throws -> String? {
        try database.query("SELECT data FROM workbench WHERE id = 1") { $0.text(0) }.first
    }

    func saveWorkbenchJSON(_ json: String) throws {
        try database.execute("INSERT OR REPLACE INTO workbench(id, data) VALUES (1, ?)", [json])
    }

    // MARK: - 快捷球

    func quickBallJSON() throws -> String? {
        try database.query("SELECT data FROM quick_ball WHERE id = 1") { $0.text(0) }.first
    }

    func saveQuickBallJSON(_ json: String) throws {
        try database.execute("INSERT OR REPLACE INTO quick_ball(id, data) VALUES (1, ?)", [json])
    }
}
