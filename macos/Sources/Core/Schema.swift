import Foundation
import SQLite3

/// 数据库结构与版本迁移。当前 schema 为 v15。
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
            // 全新安装时库是空的，备份一个空文件没有意义，还会在用户目录留下垃圾。
            let existing = try query("SELECT COUNT(*) FROM prompts") { $0.int(0) }.first ?? 0
            if existing > 0 { try backupBeforeMigration(label: "v2") }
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
                    // 版本号可能有空洞（旧数据里删过节点），必须按最大号 +1，
                    // 用条数 +1 会在首个提交时撞 UNIQUE(prompt_id, number)。
                    let maxNumber = try query("SELECT COALESCE(MAX(number), 0) FROM revisions WHERE prompt_id = ?",
                                              [String(promptID)]) { $0.int(0) }.first ?? 0
                    try execute("""
                        UPDATE prompts SET branch_id = ?, base_revision_id = ?, next_number = ?,
                        draft_title = COALESCE((SELECT title FROM revisions WHERE id = ?), '未命名提示词'),
                        draft_body = COALESCE((SELECT body FROM revisions WHERE id = ?), ''),
                        draft_tags = COALESCE((SELECT tags FROM revisions WHERE id = ?), ''),
                        draft_saved_at = COALESCE((SELECT created_at FROM revisions WHERE id = ?), 0)
                        WHERE id = ?
                        """, [String(branchID), parent.map(String.init), String(maxNumber + 1),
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
        if version < 8 {
            if version == 7 { try backupBeforeMigration(label: "v8") }
            try transaction {
                try execute("ALTER TABLE revisions ADD COLUMN locked INTEGER NOT NULL DEFAULT 0")
                try execute("ALTER TABLE revisions ADD COLUMN merged_from_id INTEGER")
                try execute("PRAGMA user_version = 8")
            }
        }
        if version < 9 {
            if version == 8 { try backupBeforeMigration(label: "v9") }
            try transaction {
                try execute("ALTER TABLE revisions ADD COLUMN pending INTEGER NOT NULL DEFAULT 0")
                try execute("PRAGMA user_version = 9")
            }
        }
        if version < 10 {
            if version == 9 { try backupBeforeMigration(label: "v10") }
            try transaction {
                try execute("CREATE TABLE quick_ball (id INTEGER PRIMARY KEY CHECK (id = 1), data TEXT NOT NULL)")
                try execute("PRAGMA user_version = 10")
            }
        }
        if version < 11 {
            if version == 10 { try backupBeforeMigration(label: "v11") }
            try transaction {
                try execute("CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
                // 老库里已经有提示词，说明不是首次启动，标记一下，
                // 避免用户以后把提示词删光又被写回示例数据。
                let existing = try query("SELECT COUNT(*) FROM prompts") { $0.int(0) }.first ?? 0
                if existing > 0 {
                    try execute("INSERT OR REPLACE INTO meta(key, value) VALUES ('seed', 'installed')")
                }
                try execute("PRAGMA user_version = 11")
            }
        }
        if version < 12 {
            if version == 11 { try backupBeforeMigration(label: "v12") }
            try transaction {
                try execute("CREATE TABLE sync_objects (kind TEXT NOT NULL, local_id INTEGER NOT NULL, object_id TEXT NOT NULL, PRIMARY KEY(kind, local_id), UNIQUE(kind, object_id))")
                try execute("CREATE TABLE sync_channels (id TEXT PRIMARY KEY, kind TEXT NOT NULL, path TEXT NOT NULL, active INTEGER NOT NULL DEFAULT 0)")
                try execute("CREATE TABLE sync_baselines (channel_id TEXT NOT NULL, kind TEXT NOT NULL, object_id TEXT NOT NULL, payload TEXT NOT NULL, PRIMARY KEY(channel_id, kind, object_id))")
                try execute("CREATE TABLE sync_inbox (channel_id TEXT NOT NULL, event_id TEXT NOT NULL, kind TEXT NOT NULL, object_id TEXT NOT NULL, base_json TEXT NOT NULL, data_json TEXT NOT NULL, status TEXT NOT NULL, reason TEXT NOT NULL DEFAULT '', PRIMARY KEY(channel_id, event_id))")
                try execute("PRAGMA user_version = 12")
            }
        }
        if version < 13 {
            if version == 12 { try backupBeforeMigration(label: "v13") }
            try transaction {
                try execute("CREATE TABLE sync_graph_heads (channel_id TEXT NOT NULL, prompt_id TEXT NOT NULL, head TEXT NOT NULL, PRIMARY KEY(channel_id, prompt_id))")
                try execute("CREATE TABLE sync_graph_inbox (channel_id TEXT NOT NULL, event_id TEXT NOT NULL, prompt_id TEXT NOT NULL, base TEXT NOT NULL, head TEXT NOT NULL, status TEXT NOT NULL, reason TEXT NOT NULL DEFAULT '', PRIMARY KEY(channel_id, event_id))")
                try execute("PRAGMA user_version = 13")
            }
        }
        if version < 14 {
            if version == 13 { try backupBeforeMigration(label: "v14") }
            try transaction {
                try execute("ALTER TABLE sync_inbox ADD COLUMN graph_base TEXT")
                try execute("ALTER TABLE sync_graph_inbox ADD COLUMN prompt_base TEXT")
                try execute("ALTER TABLE sync_graph_heads ADD COLUMN local_hash TEXT NOT NULL DEFAULT ''")
                try execute("CREATE TABLE sync_history (channel_id TEXT NOT NULL, event_id TEXT NOT NULL, kind TEXT NOT NULL, object_id TEXT NOT NULL, base_hash TEXT NOT NULL, head_hash TEXT NOT NULL, PRIMARY KEY(channel_id, event_id))")
                try execute("PRAGMA user_version = 14")
            }
        }
        if version < 15 {
            if version == 14 { try backupBeforeMigration(label: "v15") }
            try transaction {
                try execute("CREATE TABLE sync_outbox (channel_id TEXT NOT NULL, kind TEXT NOT NULL, object_id TEXT NOT NULL, event_id TEXT NOT NULL, payload TEXT NOT NULL, committed_value TEXT NOT NULL, PRIMARY KEY(channel_id, kind, object_id))")
                try execute("PRAGMA user_version = 15")
            }
        }
        if version < 16 {
            if version == 15 { try backupBeforeMigration(label: "v16") }
            try transaction {
                try execute("CREATE TABLE sync_mailbox_state (channel_id TEXT NOT NULL, kind TEXT NOT NULL, object_id TEXT NOT NULL, head_id TEXT NOT NULL DEFAULT '', local_hash TEXT NOT NULL DEFAULT '', PRIMARY KEY(channel_id,kind,object_id))")
                try execute("CREATE TABLE sync_mailbox_outbox (channel_id TEXT NOT NULL, kind TEXT NOT NULL, object_id TEXT NOT NULL, snapshot_id TEXT NOT NULL, sequence INTEGER NOT NULL, payload TEXT NOT NULL, PRIMARY KEY(channel_id,kind,object_id))")
                try execute("CREATE TABLE sync_mailbox_seen (channel_id TEXT NOT NULL, device_id TEXT NOT NULL, kind TEXT NOT NULL, object_id TEXT NOT NULL, sequence INTEGER NOT NULL, snapshot_id TEXT NOT NULL, PRIMARY KEY(channel_id,device_id,kind,object_id))")
                try execute("CREATE TABLE sync_mailbox_counter (channel_id TEXT NOT NULL, kind TEXT NOT NULL, object_id TEXT NOT NULL, sequence INTEGER NOT NULL, PRIMARY KEY(channel_id,kind,object_id))")
                try execute("CREATE TABLE sync_mailbox_conflict (channel_id TEXT NOT NULL, kind TEXT NOT NULL, object_id TEXT NOT NULL, payload TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'conflict', reason TEXT NOT NULL DEFAULT '', PRIMARY KEY(channel_id,kind,object_id))")
                try execute("PRAGMA user_version = 16")
            }
        }
    }

    /// 升级前备份。写盘与原子替换统一交给 `Database.backup(to:)`，避免两份实现。
    private func backupBeforeMigration(label: String) throws {
        let backupURL = url.deletingLastPathComponent()
            .appendingPathComponent("prompts.pre-\(label)-\(Int(Date().timeIntervalSince1970)).sqlite")
        try backup(to: backupURL)
    }
}
