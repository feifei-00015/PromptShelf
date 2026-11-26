import Foundation
import SQLite3

/// 数据库结构与版本迁移。保持 schema v5 不变。
extension Database {
    func migrate() throws {
        try createBaseTables()
        try migrateVersioning()
    }

    private func createBaseTables() throws {
        try execute("""
            CREATE TABLE IF NOT EXISTS folders (
                id INTEGER PRIMARY KEY,
                parent_id INTEGER REFERENCES folders(id) ON DELETE SET NULL,
                name TEXT NOT NULL
            )
            """)
        try execute("""
            CREATE TABLE IF NOT EXISTS prompts (
                id INTEGER PRIMARY KEY,
                folder_id INTEGER REFERENCES folders(id) ON DELETE SET NULL
            )
            """)
        try execute("""
            CREATE TABLE IF NOT EXISTS revisions (
                id INTEGER PRIMARY KEY,
                prompt_id INTEGER NOT NULL REFERENCES prompts(id) ON DELETE CASCADE,
                number INTEGER NOT NULL,
                title TEXT NOT NULL,
                body TEXT NOT NULL,
                tags TEXT NOT NULL DEFAULT '',
                created_at REAL NOT NULL,
                UNIQUE(prompt_id, number)
            )
            """)
    }

    private func migrateVersioning() throws {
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
                    let branchID = Int(sqlite3_last_insert_rowid(handle))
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
        if version < 6 {
            if version == 5 { try backupBeforeMigration(label: "v6") }
            try transaction {
                try execute("ALTER TABLE folders ADD COLUMN deleted_at REAL")
                try execute("ALTER TABLE folders ADD COLUMN trash_root_id INTEGER")
                try execute("ALTER TABLE prompts ADD COLUMN trash_folder_id INTEGER")
                try execute("PRAGMA user_version = 6")
            }
        }
        if version < 7 {
            if version == 6 { try backupBeforeMigration(label: "v7") }
            try transaction {
                try execute("ALTER TABLE prompts ADD COLUMN summary TEXT NOT NULL DEFAULT ''")
                try execute("ALTER TABLE prompts ADD COLUMN author TEXT NOT NULL DEFAULT ''")
                try execute("PRAGMA user_version = 7")
            }
        }
    }

    private func backupBeforeMigration(label: String) throws {
        let backupURL = url.deletingLastPathComponent()
            .appendingPathComponent("prompts.pre-\(label)-\(Int(Date().timeIntervalSince1970)).sqlite")
        var destination: OpaquePointer?
        guard sqlite3_open(backupURL.path, &destination) == SQLITE_OK else {
            sqlite3_close(destination)
            throw StoreError.sqlite("无法创建升级前备份")
        }
        defer { sqlite3_close(destination) }
        guard let backup = sqlite3_backup_init(destination, "main", handle, "main") else {
            throw StoreError.sqlite("无法创建 SQLite 一致性备份")
        }
        let result = sqlite3_backup_step(backup, -1)
        let finish = sqlite3_backup_finish(backup)
        guard result == SQLITE_DONE && finish == SQLITE_OK else { throw StoreError.sqlite("数据库备份失败") }
    }
}