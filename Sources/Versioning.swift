import Foundation
import SQLite3

extension PromptStore {
    func migrateVersioning() throws {
        let version = try query("PRAGMA user_version") { $0.int(0) }.first ?? 0
        if version == 0 {
        try backupBeforeMigration(label: "v2")
        try transaction {
            try execute("ALTER TABLE prompts ADD COLUMN draft_title TEXT NOT NULL DEFAULT '未命名提示词'")
            try execute("ALTER TABLE prompts ADD COLUMN draft_body TEXT NOT NULL DEFAULT ''")
            try execute("ALTER TABLE prompts ADD COLUMN draft_tags TEXT NOT NULL DEFAULT ''")
            try execute("ALTER TABLE prompts ADD COLUMN draft_saved_at REAL NOT NULL DEFAULT 0")
            try execute("ALTER TABLE prompts ADD COLUMN branch_id INTEGER")
            try execute("ALTER TABLE prompts ADD COLUMN base_revision_id INTEGER")
            try execute("ALTER TABLE prompts ADD COLUMN next_number INTEGER NOT NULL DEFAULT 1")
            try execute("ALTER TABLE revisions ADD COLUMN parent_id INTEGER")
            try execute("ALTER TABLE revisions ADD COLUMN branch_id INTEGER")
            try execute("ALTER TABLE revisions ADD COLUMN version_name TEXT NOT NULL DEFAULT ''")
            try execute("ALTER TABLE revisions ADD COLUMN note TEXT NOT NULL DEFAULT ''")
            try execute("ALTER TABLE revisions ADD COLUMN archived INTEGER NOT NULL DEFAULT 0")
            try execute("CREATE TABLE branches (id INTEGER PRIMARY KEY, prompt_id INTEGER NOT NULL REFERENCES prompts(id) ON DELETE CASCADE, name TEXT NOT NULL, tip_id INTEGER, origin_id INTEGER, UNIQUE(prompt_id, name))")
            try execute("CREATE TABLE fold_groups (id INTEGER PRIMARY KEY, prompt_id INTEGER NOT NULL REFERENCES prompts(id) ON DELETE CASCADE, branch_id INTEGER NOT NULL, first_id INTEGER NOT NULL, last_id INTEGER NOT NULL, count INTEGER NOT NULL)")
            let ids = try query("SELECT id FROM prompts") { $0.int(0) }
            for promptID in ids {
                try execute("INSERT INTO branches(prompt_id, name) VALUES (?, 'main')", [String(promptID)])
                let branchID = Int(sqlite3_last_insert_rowid(db))
                let old = try query("SELECT id FROM revisions WHERE prompt_id = ? ORDER BY number", [String(promptID)]) { $0.int(0) }
                var parent: Int?
                for id in old {
                    try execute("UPDATE revisions SET parent_id = ?, branch_id = ? WHERE id = ?", [parent.map(String.init), String(branchID), String(id)])
                    parent = id
                }
                try execute("UPDATE branches SET tip_id = ? WHERE id = ?", [parent.map(String.init), String(branchID)])
                try execute("""
                    UPDATE prompts SET branch_id = ?, base_revision_id = ?, next_number = ?,
                    draft_title = COALESCE((SELECT title FROM revisions WHERE id = ?), '未命名提示词'),
                    draft_body = COALESCE((SELECT body FROM revisions WHERE id = ?), ''),
                    draft_tags = COALESCE((SELECT tags FROM revisions WHERE id = ?), ''),
                    draft_saved_at = COALESCE((SELECT created_at FROM revisions WHERE id = ?), 0)
                    WHERE id = ?
                    """, [String(branchID), parent.map(String.init), String(old.count + 1),
                           parent.map(String.init), parent.map(String.init), parent.map(String.init),
                           parent.map(String.init), String(promptID)])
            }
            try execute("PRAGMA user_version = 2")
        }
        }
        if version < 3 {
            if version == 2 { try backupBeforeMigration(label: "v3") }
            try transaction {
                try execute("ALTER TABLE revisions ADD COLUMN summary TEXT NOT NULL DEFAULT ''")
                try execute("ALTER TABLE revisions ADD COLUMN details TEXT NOT NULL DEFAULT ''")
                try execute("UPDATE revisions SET summary = note WHERE note <> ''")
                try execute("PRAGMA user_version = 3")
            }
        }
        if version < 4 {
            if version == 3 { try backupBeforeMigration(label: "v4") }
            try transaction {
                try execute("ALTER TABLE prompts ADD COLUMN deleted_at REAL")
                try execute("ALTER TABLE prompts ADD COLUMN draft_placeholder_styles TEXT NOT NULL DEFAULT '[]'")
                try execute("ALTER TABLE revisions ADD COLUMN placeholder_styles TEXT NOT NULL DEFAULT '[]'")
                try execute("PRAGMA user_version = 4")
            }
        }
        if version < 5 {
            if version == 4 { try backupBeforeMigration(label: "v5") }
            try transaction {
                try execute("CREATE TABLE workbench (id INTEGER PRIMARY KEY CHECK (id = 1), data TEXT NOT NULL)")
                try execute("PRAGMA user_version = 5")
            }
        }
    }

    private func backupBeforeMigration(label: String) throws {
        let backupURL = databaseURL.deletingLastPathComponent()
            .appendingPathComponent("prompts.pre-\(label)-\(Int(Date().timeIntervalSince1970)).sqlite")
        var destination: OpaquePointer?
        guard sqlite3_open(backupURL.path, &destination) == SQLITE_OK else {
            sqlite3_close(destination)
            throw StoreError.sqlite("无法创建升级前备份")
        }
        defer { sqlite3_close(destination) }
        guard let backup = sqlite3_backup_init(destination, "main", db, "main") else {
            throw StoreError.sqlite("无法创建 SQLite 一致性备份")
        }
        let result = sqlite3_backup_step(backup, -1)
        let finish = sqlite3_backup_finish(backup)
        guard result == SQLITE_DONE && finish == SQLITE_OK else { throw StoreError.sqlite("数据库备份失败") }
    }

    func saveDraft(promptID: Int, title: String, body: String, tags: String,
                   styles: [PlaceholderStyle] = []) throws {
        guard prompts.contains(where: { $0.id == promptID }) else { throw StoreError.invalidInput("提示词不存在") }
        let clean = normalizedTags(tags)
        try execute("UPDATE prompts SET draft_title = ?, draft_body = ?, draft_tags = ?, draft_placeholder_styles = ?, draft_saved_at = ? WHERE id = ?",
                    [title, body, clean, encodeStyles(styles), String(Date().timeIntervalSince1970), String(promptID)])
        try reload()
    }

    @discardableResult func commit(promptID: Int, versionName: String, note: String) throws -> Int {
        try commit(promptID: promptID, versionName: versionName, summary: note, details: "")
    }

    @discardableResult func commit(promptID: Int, versionName: String, summary: String, details: String) throws -> Int {
        guard let prompt = prompts.first(where: { $0.id == promptID }) else { throw StoreError.invalidInput("提示词不存在") }
        let title = prompt.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw StoreError.invalidInput("提交前请填写标题") }
        let name = versionName.trimmingCharacters(in: .whitespacesAndNewlines)
        let duplicate = name.isEmpty ? nil : try query("SELECT id FROM revisions WHERE prompt_id = ? AND version_name = ?", [String(promptID), name]) { $0.int(0) }.first
        if duplicate != nil {
            throw StoreError.invalidInput("版本名已存在")
        }
        if let base = revisions.first(where: { $0.id == prompt.baseID }),
           base.title == title && base.body == prompt.body && base.tags == prompt.tags &&
           base.placeholderStyles == prompt.placeholderStyles {
            throw StoreError.invalidInput("内容与工作起点相同，无需提交")
        }
        var newID = 0
        try transaction {
            var branchID = prompt.branchID
            let tip = branches.first(where: { $0.id == branchID })?.tipID
            if prompt.baseID != tip, let baseID = prompt.baseID {
                let prefix = "从 #\(revisions.first { $0.id == baseID }?.number ?? 0) 分出 "
                let existing = Set(branches.map(\.name))
                var suffix = 1
                while existing.contains(prefix + String(suffix)) { suffix += 1 }
                try execute("INSERT INTO branches(prompt_id, name, tip_id, origin_id) VALUES (?, ?, ?, ?)",
                            [String(promptID), prefix + String(suffix), String(baseID), String(baseID)])
                branchID = Int(sqlite3_last_insert_rowid(db))
            }
            try execute("""
                INSERT INTO revisions(prompt_id, number, title, body, tags, created_at, parent_id, branch_id, version_name, note, summary, details, placeholder_styles)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [String(promptID), String(try nextNumber(promptID)), title, prompt.body, prompt.tags,
                       String(Date().timeIntervalSince1970), prompt.baseID.map(String.init), branchID.map(String.init), name,
                       summary, summary, details, encodeStyles(prompt.placeholderStyles)])
            newID = Int(sqlite3_last_insert_rowid(db))
            try execute("UPDATE branches SET tip_id = ? WHERE id = ?", [String(newID), branchID.map(String.init)])
            try execute("UPDATE prompts SET base_revision_id = ?, branch_id = ?, next_number = next_number + 1 WHERE id = ?",
                        [String(newID), branchID.map(String.init), String(promptID)])
        }
        try reload(); try loadRevisions(for: promptID)
        return newID
    }

    private func nextNumber(_ promptID: Int) throws -> Int {
        try query("SELECT next_number FROM prompts WHERE id = ?", [String(promptID)]) { $0.int(0) }.first ?? 1
    }

    @discardableResult func newBranch(promptID: Int, from revisionID: Int, name: String) throws -> Int {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw StoreError.invalidInput("分支名称不能为空") }
        guard revisions.contains(where: { $0.id == revisionID && !$0.archived }) else { throw StoreError.invalidInput("只能从正常版本创建分支") }
        try transaction {
            try execute("INSERT INTO branches(prompt_id, name, tip_id, origin_id) VALUES (?, ?, ?, ?)",
                        [String(promptID), clean, String(revisionID), String(revisionID)])
            try checkoutSQL(promptID: promptID, revisionID: revisionID, branchID: Int(sqlite3_last_insert_rowid(db)))
        }
        let id = Int(sqlite3_last_insert_rowid(db))
        try reload(); try loadRevisions(for: promptID)
        return id
    }

    func renameBranch(_ id: Int, name: String, promptID: Int) throws {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw StoreError.invalidInput("分支名称不能为空") }
        try execute("UPDATE branches SET name = ? WHERE id = ?", [clean, String(id)])
        try loadRevisions(for: promptID)
    }

    func checkout(promptID: Int, revisionID: Int, branchID: Int? = nil) throws {
        guard let revision = revisions.first(where: { $0.id == revisionID && !$0.archived }) else { throw StoreError.invalidInput("版本不可用") }
        let target = branchID ?? revision.branchID
        try transaction { try checkoutSQL(promptID: promptID, revisionID: revisionID, branchID: target) }
        try reload(); try loadRevisions(for: promptID)
    }

    private func checkoutSQL(promptID: Int, revisionID: Int, branchID: Int?) throws {
        try execute("""
            UPDATE prompts SET base_revision_id = ?, branch_id = ?, draft_title = (SELECT title FROM revisions WHERE id = ?),
            draft_body = (SELECT body FROM revisions WHERE id = ?), draft_tags = (SELECT tags FROM revisions WHERE id = ?),
            draft_placeholder_styles = (SELECT placeholder_styles FROM revisions WHERE id = ?),
            draft_saved_at = ? WHERE id = ?
            """, [String(revisionID), branchID.map(String.init), String(revisionID), String(revisionID),
                   String(revisionID), String(revisionID), String(Date().timeIntervalSince1970), String(promptID)])
    }

    func switchBranch(promptID: Int, branchID: Int) throws {
        guard let branch = branches.first(where: { $0.id == branchID }), let tip = branch.tipID else {
            throw StoreError.invalidInput("分支没有可用版本")
        }
        try checkout(promptID: promptID, revisionID: tip, branchID: branchID)
    }

    func foldEligibility(promptID: Int, ids: [Int]) -> String? {
        guard ids.count >= 2 else { return "至少框选两个连续版本" }
        guard Set(ids).count == ids.count else { return "不能重复选择版本" }
        let selected = ids.compactMap { id in revisions.first { $0.id == id } }
        guard selected.count == ids.count, let branchID = selected.first?.branchID,
              selected.allSatisfy({ $0.promptID == promptID && $0.branchID == branchID && !$0.archived }) else {
            return "只能折叠同一分支上的正常节点"
        }
        guard !selected.contains(where: { node in
            node.parentID == nil || node.id == prompts.first(where: { $0.id == promptID })?.baseID ||
            branches.contains(where: { $0.tipID == node.id || $0.originID == node.id })
        }) else {
            return "起点、分叉点、分支末端和工作起点不能折叠"
        }
        let ordered = selected.sorted { $0.number < $1.number }
        for pair in zip(ordered, ordered.dropFirst()) where pair.1.parentID != pair.0.id {
            return "所选版本必须连续"
        }
        guard !ordered.contains(where: { node in revisions.contains { $0.parentID == node.id && $0.branchID != branchID } }),
              !foldGroups.contains(where: { group in
                  group.branchID == branchID && ordered.contains { node in
                      node.number >= (revisions.first(where: { $0.id == group.firstID })?.number ?? Int.max) &&
                      node.number <= (revisions.first(where: { $0.id == group.lastID })?.number ?? Int.min)
                  }
              }) else {
            return "分叉点或已折叠版本不能再次折叠"
        }
        return nil
    }

    func fold(promptID: Int, ids: [Int]) throws {
        if let reason = foldEligibility(promptID: promptID, ids: ids) {
            throw StoreError.invalidInput(reason)
        }
        let ordered = ids.compactMap { id in revisions.first { $0.id == id } }.sorted { $0.number < $1.number }
        let branchID = ordered[0].branchID!
        try execute("INSERT INTO fold_groups(prompt_id, branch_id, first_id, last_id, count) VALUES (?, ?, ?, ?, ?)",
                    [String(promptID), String(branchID), String(ordered.first!.id), String(ordered.last!.id), String(ids.count)])
        try loadRevisions(for: promptID)
    }

    func unfold(_ groupID: Int, promptID: Int) throws {
        try execute("DELETE FROM fold_groups WHERE id = ?", [String(groupID)])
        try loadRevisions(for: promptID)
    }

    func archive(_ revisionID: Int, promptID: Int) throws {
        guard let node = revisions.first(where: { $0.id == revisionID && !$0.archived }), node.parentID != nil,
              !branches.contains(where: { $0.tipID == revisionID || $0.originID == revisionID }),
              !revisions.contains(where: { $0.parentID == revisionID && $0.branchID != node.branchID }),
              prompts.first(where: { $0.id == promptID })?.baseID != revisionID,
              !foldGroups.contains(where: { group in
                  group.branchID == node.branchID && node.number >= (revisions.first(where: { $0.id == group.firstID })?.number ?? Int.max) &&
                  node.number <= (revisions.first(where: { $0.id == group.lastID })?.number ?? Int.min)
              }) else {
            throw StoreError.invalidInput("这个节点是起点、分叉点、末端或工作起点，不能移除")
        }
        try execute("UPDATE revisions SET archived = 1 WHERE id = ?", [String(revisionID)])
        try loadRevisions(for: promptID)
    }

    func unarchive(_ revisionID: Int, promptID: Int) throws {
        guard let node = revisions.first(where: { $0.id == revisionID && $0.promptID == promptID && $0.archived }) else {
            throw StoreError.invalidInput("灰色节点不存在")
        }
        var ancestorID = node.parentID
        while let id = ancestorID, let ancestor = revisions.first(where: { $0.id == id }), ancestor.archived {
            ancestorID = ancestor.parentID
        }
        let restoreTip = branches.contains { $0.id == node.branchID && $0.tipID == ancestorID }
        try transaction {
            try execute("UPDATE revisions SET archived = 0 WHERE id = ?", [String(revisionID)])
            if restoreTip {
                try execute("UPDATE branches SET tip_id = ? WHERE id = ?", [String(revisionID), node.branchID.map(String.init)])
            }
        }
        try loadRevisions(for: promptID)
    }

    func removeVersionEligibility(promptID: Int, revisionID: Int?) -> String? {
        guard let revisionID, let node = revisions.first(where: { $0.id == revisionID && $0.promptID == promptID }) else {
            return "当前没有正式版本"
        }
        guard !node.archived else { return "灰色节点已移除，可从版本树恢复" }
        guard node.parentID != nil else { return "首个版本不能移除" }
        guard !branches.contains(where: { $0.originID == revisionID }) &&
              !revisions.contains(where: { $0.parentID == revisionID && $0.branchID != node.branchID }) else {
            return "分叉点不能移除"
        }
        guard !foldGroups.contains(where: { group in
            guard group.branchID == node.branchID,
                  let first = revisions.first(where: { $0.id == group.firstID }),
                  let last = revisions.first(where: { $0.id == group.lastID }) else { return false }
            return first.number <= node.number && node.number <= last.number
        }) else { return "请先解除所在折叠组" }
        return nil
    }

    func removeVersion(promptID: Int, revisionID: Int) throws {
        if let reason = removeVersionEligibility(promptID: promptID, revisionID: revisionID) {
            throw StoreError.invalidInput(reason)
        }
        let node = revisions.first { $0.id == revisionID }!
        var parentID = node.parentID
        while let id = parentID, let parent = revisions.first(where: { $0.id == id }), parent.archived {
            parentID = parent.parentID
        }
        guard let parentID else { throw StoreError.invalidInput("找不到可恢复的上一版本") }
        try transaction {
            try execute("UPDATE revisions SET archived = 1 WHERE id = ?", [String(revisionID)])
            try execute("UPDATE branches SET tip_id = ? WHERE id = ? AND tip_id = ?",
                        [String(parentID), node.branchID.map(String.init), String(revisionID)])
            try checkoutSQL(promptID: promptID, revisionID: parentID, branchID: node.branchID)
        }
        try reload(); try loadRevisions(for: promptID)
    }

    private func normalizedTags(_ value: String) -> String {
        value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }
}
