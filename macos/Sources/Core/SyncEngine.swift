import Foundation

/// Both clients keep SQLite locally and exchange complete states through one shared channel.
struct SyncChannel: Identifiable, Codable {
    let id: String
    let kind: String
    let path: String
    var epoch = ""


}

enum SyncFolderStatus {
    case green, yellow, red
}

struct SyncIncoming: Identifiable {
    let id: String
    let kind: String
    let object: String
    let base: [String: String]?
    let remote: [String: String]?
    let local: [String: String]?
    let conflicts: [String]
    let status: String
    let reason: String
    var device = ""
    var deviceName = ""
    var savedAt: Int64 = 0
    var localVersions = 0
    var remoteVersions = 0
    var localRevisionPreview = ""
    var remoteRevisionPreview = ""
    var title: String { status == "error" ? "文件异常" : remote?["title"] ?? remote?["name"] ?? local?["title"] ?? local?["name"] ?? "已删除项目" }
}

final class SyncEngine {
    private let store: LibraryStore
    private var db: Database { store.database }
    private let decoder = JSONDecoder()

    init(store: LibraryStore) {
        self.store = store
    }

    func channels() throws -> [SyncChannel] {
        try db.query("SELECT id, kind, path FROM sync_channels ORDER BY rowid") {
            SyncChannel(id: $0.text(0), kind: $0.text(1), path: $0.text(2))
        }
    }

    func activeChannel() throws -> SyncChannel? {
        let channels = try db.query("SELECT id, kind, path FROM sync_channels WHERE active = 1 LIMIT 1") {
            SyncChannel(id: $0.text(0), kind: $0.text(1), path: $0.text(2))
        }
        guard var channel = channels.first else { return nil }
        channel.epoch = try db.query("SELECT value FROM meta WHERE key = ?", ["sync_epoch:\(channel.id)"]) { $0.text(0) }.first ?? ""
        return channel
    }

    @discardableResult
    func configure(kind: String, path: String) throws -> SyncChannel {
        guard kind == "tailscale" || kind == "cloud" else { throw StoreError.invalidInput("同步方式无效") }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw StoreError.invalidInput("请选择已有的本地文件夹或已挂载的共享目录")
        }
        let manifest = root.appendingPathComponent("PromptShelfSync/v3/manifest.json")
        let id: String
        if FileManager.default.fileExists(atPath: manifest.path) {
            let value = try decoder.decode([String: String].self, from: Data(contentsOf: manifest))
            guard value["version"] == "3", let existing = value["channel"], UUID(uuidString: existing) != nil else {
                throw StoreError.invalidInput("同步目录的协议或标识无效")
            }
            id = existing
        } else {
            let legacy = root.appendingPathComponent("PromptShelfSync/v1/manifest.json")
            let legacyManifest = try? decoder.decode([String: String].self, from: Data(contentsOf: legacy))
            let legacyID = legacyManifest?["version"] == "1" ? legacyManifest?["channel"] : nil
            let storedID = try db.query("SELECT id FROM sync_channels WHERE path = ? ORDER BY active DESC LIMIT 1", [root.path]) { $0.text(0) }.first
            id = (legacyID.flatMap { UUID(uuidString: $0) != nil ? $0 : nil })
                ?? (storedID.flatMap { UUID(uuidString: $0) != nil ? $0 : nil })
                ?? UUID().uuidString.lowercased()
        }
        let channel = SyncChannel(id: id, kind: kind, path: root.path)
        try MailboxSync(store: store).ensureManifest(channel)
        try db.transaction {
            try db.execute("UPDATE sync_channels SET active = 0")
            try db.execute("INSERT OR REPLACE INTO sync_channels(id, kind, path, active) VALUES (?, ?, ?, 1)",
                           [id, kind, root.path])
        }
        return channel
    }

    func deactivate() throws { try db.execute("UPDATE sync_channels SET active = 0") }

    func folderStatus(_ channel: SyncChannel) -> SyncFolderStatus {
        let root = URL(fileURLWithPath: channel.path, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .red
        }
        return MailboxSync(store: store).folderStatus(channel)
    }

    func scanV2() throws -> (sent: Int, received: Int) {
        try MailboxSync(store: store).scan()
    }

    func incomingV2() throws -> [SyncIncoming] {
        try MailboxSync(store: store).incoming()
    }

    func apply(_ eventID: String, remoteFields: Set<String> = []) throws {
        guard eventID.hasPrefix("mailbox:") else { throw StoreError.invalidInput("待处理变更不存在") }
        try MailboxSync(store: store).resolve(eventID, chooseRemote: remoteFields.contains("snapshot"))
    }

    func reject(_ eventID: String) throws {
        guard eventID.hasPrefix("mailbox:") else { throw StoreError.invalidInput("待处理变更不存在") }
        try MailboxSync(store: store).resolve(eventID, chooseRemote: false)
    }

    func deviceID() throws -> String {
        let existing = try db.query("SELECT value FROM meta WHERE key = 'sync_device_id'", map: { $0.text(0) }).first
        if let existing { return existing }
        let value = UUID().uuidString.lowercased()
        try db.execute("INSERT INTO meta(key, value) VALUES ('sync_device_id', ?)", [value])
        return value
    }

    func objectID(kind: String, localID: Int) throws -> String {
        let existing = try db.query("SELECT object_id FROM sync_objects WHERE kind = ? AND local_id = ?",
                                    [kind, String(localID)], map: { $0.text(0) }).first
        if let existing { return existing }
        let value = UUID().uuidString.lowercased()
        try db.execute("INSERT INTO sync_objects(kind, local_id, object_id) VALUES (?, ?, ?)", [kind, String(localID), value])
        return value
    }

    func localID(kind: String, object: String) throws -> Int? {
        try db.query("SELECT local_id FROM sync_objects WHERE kind = ? AND object_id = ?", [kind, object]) { $0.int(0) }.first
    }

    private func reference(kind: String, localID: Int?) throws -> String {
        guard let localID else { return "" }
        return try objectID(kind: kind, localID: localID)
    }

    func allObjects(kind: String) throws -> [String] {
        let table = kind == "folder" ? "folders" : "prompts"
        let ids = try db.query("SELECT id FROM \(table)") { $0.int(0) }
        for id in ids { _ = try objectID(kind: kind, localID: id) }
        return try db.query("SELECT object_id FROM sync_objects WHERE kind = ?", [kind]) { $0.text(0) }
    }

    func prepareFullSnapshotIDs(channel _: SyncChannel) throws {
        _ = try allObjects(kind: "folder")
        _ = try allObjects(kind: "prompt")
        for (kind, table) in [("revision", "revisions"), ("branch", "branches"), ("fold", "fold_groups")] {
            for id in try db.query("SELECT id FROM \(table)", map: { $0.int(0) }) {
                _ = try objectID(kind: kind, localID: id)
            }
        }
    }

    func current(kind: String, object: String) throws -> [String: String]? {
        guard let id = try localID(kind: kind, object: object) else { return nil }
        if kind == "folder" {
            let rows = try db.query("SELECT parent_id, name, deleted_at, trash_root_id FROM folders WHERE id = ?", [String(id)]) {
                ($0.optionalInt(0), $0.text(1), $0.optionalDouble(2), $0.optionalInt(3))
            }
            guard let row = rows.first else { return nil }
            return ["parent": try reference(kind: "folder", localID: row.0), "name": row.1,
                    "deleted": row.2.map { String($0) } ?? "", "trashRoot": try reference(kind: "folder", localID: row.3)]
        }
        let rows = try db.query("SELECT folder_id, draft_title, draft_body, draft_tags, draft_placeholder_styles, summary, author, deleted_at, trash_folder_id FROM prompts WHERE id = ?", [String(id)]) {
            ($0.optionalInt(0), $0.text(1), $0.text(2), $0.text(3), $0.text(4), $0.text(5), $0.text(6), $0.optionalDouble(7), $0.optionalInt(8))
        }
        guard let row = rows.first else { return nil }
        return ["folder": try reference(kind: "folder", localID: row.0), "title": row.1, "body": row.2,
                "tags": row.3, "styles": row.4, "summary": row.5, "author": row.6,
                "deleted": row.7.map { String($0) } ?? "", "trashFolder": try reference(kind: "folder", localID: row.8)]
    }

    private func resolvedID(kind: String, object: String) throws -> Int? {
        guard !object.isEmpty else { return nil }
        guard let id = try localID(kind: kind, object: object) else {
            throw StoreError.invalidInput("所需的文件夹尚未同步，请先应用文件夹变更")
        }
        return id
    }

    func write(kind: String, object: String, value: [String: String]?) throws {
        let id = try localID(kind: kind, object: object)
        guard let value else {
            if let id {
                try db.execute("DELETE FROM \(kind == "folder" ? "folders" : "prompts") WHERE id = ?", [String(id)])
            }
            return
        }
        if kind == "folder" {
            let parent = try resolvedID(kind: "folder", object: value["parent"] ?? "")
            let root = try resolvedID(kind: "folder", object: value["trashRoot"] ?? "")
            if let id {
                var cursor = parent
                while let current = cursor {
                    guard current != id else { throw StoreError.invalidInput("合并后文件夹会形成循环，请在冲突中调整移动操作") }
                    cursor = try db.query("SELECT parent_id FROM folders WHERE id = ?", [String(current)]) { $0.optionalInt(0) }.first ?? nil
                }
            }
            if let id {
                try db.execute("UPDATE folders SET parent_id = ?, name = ?, deleted_at = ?, trash_root_id = ? WHERE id = ?",
                               [parent.map(String.init), value["name"], value["deleted"] == "" ? nil : value["deleted"], root.map(String.init), String(id)])
            } else {
                let newID = try db.nextSyncSafeID("folder")
                try db.execute("INSERT INTO folders(id, parent_id, name, deleted_at, trash_root_id) VALUES (?, ?, ?, ?, ?)",
                               [String(newID), parent.map(String.init), value["name"], value["deleted"] == "" ? nil : value["deleted"], root.map(String.init)])
                try db.execute("INSERT INTO sync_objects(kind, local_id, object_id) VALUES ('folder', ?, ?)", [String(newID), object])
            }
            return
        }
        let folder = try resolvedID(kind: "folder", object: value["folder"] ?? "")
        let trash = try resolvedID(kind: "folder", object: value["trashFolder"] ?? "")
        if let id {
            try db.execute("UPDATE prompts SET folder_id = ?, draft_title = ?, draft_body = ?, draft_tags = ?, draft_placeholder_styles = ?, summary = ?, author = ?, deleted_at = ?, trash_folder_id = ?, draft_saved_at = ? WHERE id = ?",
                           [folder.map(String.init), value["title"], value["body"], value["tags"], value["styles"],
                            value["summary"], value["author"], value["deleted"] == "" ? nil : value["deleted"],
                            trash.map(String.init), String(Date().timeIntervalSince1970), String(id)])
            try db.execute("UPDATE revisions SET title = ?, body = ?, tags = ?, placeholder_styles = ? WHERE id = (SELECT base_revision_id FROM prompts WHERE id = ?) AND pending = 1",
                           [value["title"], value["body"], value["tags"], value["styles"], String(id)])
        } else {
            let promptID = try db.nextSyncSafeID("prompt")
            try db.execute("INSERT INTO prompts(id, folder_id, draft_title, draft_body, draft_tags, draft_placeholder_styles, summary, author, deleted_at, trash_folder_id, draft_saved_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                           [String(promptID), folder.map(String.init), value["title"], value["body"], value["tags"], value["styles"],
                            value["summary"], value["author"], value["deleted"] == "" ? nil : value["deleted"],
                            trash.map(String.init), String(Date().timeIntervalSince1970)])
            let branchID = try db.nextSyncSafeID("branch")
            try db.execute("INSERT INTO branches(id, prompt_id, name) VALUES (?, ?, 'main')", [String(branchID), String(promptID)])
            try db.execute("UPDATE prompts SET branch_id = ? WHERE id = ?", [String(branchID), String(promptID)])
            try db.execute("INSERT INTO sync_objects(kind, local_id, object_id) VALUES ('prompt', ?, ?)", [String(promptID), object])
        }
    }
}
