import CryptoKit
import Foundation

struct FullSnapshotInfo: Codable, Identifiable {
    let version: Int
    let channel: String
    let id: String
    let device: String
    let name: String
    let createdAt: Int64
    let size: Int64
    let sha256: String
    let prompts: Int
    let revisions: Int
}

final class FullSnapshotSync {
    private let store: LibraryStore
    private var db: Database { store.database }
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(store: LibraryStore) { self.store = store }

    private func root(_ channel: SyncChannel) -> URL {
        URL(fileURLWithPath: channel.path, isDirectory: true).appendingPathComponent("PromptShelfSync/full")
    }

    private func directory(_ channel: SyncChannel, device: String, id: String) throws -> URL {
        guard UUID(uuidString: device) != nil, UUID(uuidString: id) != nil else {
            throw StoreError.invalidInput("完整快照标识无效")
        }
        return root(channel).appendingPathComponent(device).appendingPathComponent(id)
    }

    private func fingerprint(_ file: URL) throws -> (String, Int64) {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        var size: Int64 = 0
        while true {
            let chunk = try handle.read(upToCount: 1_048_576) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
            size += Int64(chunk.count)
        }
        return (hasher.finalize().map { String(format: "%02x", $0) }.joined(), size)
    }

    func publish() throws -> FullSnapshotInfo {
        let engine = SyncEngine(store: store)
        guard let channel = try engine.activeChannel() else { throw StoreError.invalidInput("请先选择同步目录") }
        let device = try engine.deviceID()
        try engine.prepareFullSnapshotIDs(channel: channel)
        let id = UUID().uuidString.lowercased()
        let folder = try directory(channel, device: device, id: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("prompts.sqlite")
        try store.snapshotDatabase(to: file)
        let (hash, size) = try fingerprint(file)
        let prompts = try db.query("SELECT COUNT(*) FROM prompts") { $0.int(0) }.first ?? 0
        let revisions = try db.query("SELECT COUNT(*) FROM revisions") { $0.int(0) }.first ?? 0
        let item = FullSnapshotInfo(version: 1, channel: channel.id, id: id, device: device,
                                    name: Host.current().localizedName ?? ProcessInfo.processInfo.hostName,
                                    createdAt: Int64(Date().timeIntervalSince1970 * 1000), size: size,
                                    sha256: hash, prompts: prompts, revisions: revisions)
        try encoder.encode(item).write(to: folder.appendingPathComponent("manifest.json"), options: .atomic)
        try db.transaction { try activateEpoch(channel: channel.id, id: id) }
        return item
    }

    func available() throws -> [FullSnapshotInfo] {
        guard let channel = try SyncEngine(store: store).activeChannel() else { return [] }
        let devices = (try? FileManager.default.contentsOfDirectory(at: root(channel), includingPropertiesForKeys: nil)) ?? []
        var result: [FullSnapshotInfo] = []
        for device in devices {
            let folders = (try? FileManager.default.contentsOfDirectory(at: device, includingPropertiesForKeys: nil)) ?? []
            for folder in folders {
                guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
                      let item = try? decoder.decode(FullSnapshotInfo.self, from: data),
                      item.version == 1, item.channel == channel.id,
                      item.id == folder.lastPathComponent, item.device == device.lastPathComponent,
                      (try? directory(channel, device: item.device, id: item.id)) != nil else { continue }
                let attributes = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("prompts.sqlite").path)
                guard let size = attributes?[.size] as? NSNumber,
                      size.int64Value == item.size else { continue }
                result.append(item)
            }
        }
        return result.sorted { $0.createdAt > $1.createdAt }
    }

    func pending() throws -> FullSnapshotInfo? {
        guard let channel = try SyncEngine(store: store).activeChannel(),
              let latest = try available().first, latest.id != channel.epoch else { return nil }
        return latest
    }

    @discardableResult
    func apply(_ id: String) throws -> FullSnapshotInfo {
        guard let channel = try SyncEngine(store: store).activeChannel(),
              let item = try available().first(where: { $0.id == id }) else {
            throw StoreError.invalidInput("完整快照尚未到达")
        }
        let source = try directory(channel, device: item.device, id: item.id).appendingPathComponent("prompts.sqlite")
        let localCopy = db.url.deletingLastPathComponent().appendingPathComponent(".incoming-\(UUID().uuidString).sqlite")
        try FileManager.default.copyItem(at: source, to: localCopy)
        defer {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: localCopy.path + suffix)
            }
        }
        let (hash, size) = try fingerprint(localCopy)
        guard hash == item.sha256, size == item.size else {
            throw StoreError.invalidInput("完整快照尚未传输完整或校验失败")
        }
        do {
            let sourceDB = try Database(url: localCopy)
            let version = try sourceDB.query("PRAGMA user_version") { $0.int(0) }.first
            guard version == 15 || version == 16 else { throw StoreError.invalidInput("完整快照数据库版本不兼容") }
            let integrity = try sourceDB.query("PRAGMA integrity_check") { $0.text(0) }
            guard integrity == ["ok"] else { throw StoreError.invalidInput("完整快照数据库校验失败") }
        }
        let backup = db.url.deletingLastPathComponent()
            .appendingPathComponent("prompts.before-full-sync-\(UUID().uuidString).sqlite")
        try store.snapshotDatabase(to: backup)
        try replaceContent(from: localCopy, channel: channel.id, epoch: item.id)
        try store.reload()
        return item
    }

    private func activateEpoch(channel: String, id: String) throws {
        for table in ["sync_inbox", "sync_graph_inbox", "sync_baselines", "sync_graph_heads", "sync_history", "sync_outbox", "sync_mailbox_state", "sync_mailbox_outbox", "sync_mailbox_seen", "sync_mailbox_counter", "sync_mailbox_conflict"] {
            try db.execute("DELETE FROM \(table) WHERE channel_id = ?", [channel])
        }
        try db.execute("INSERT OR REPLACE INTO meta(key, value) VALUES (?, ?)", ["sync_epoch:\(channel)", id])
    }

    private func replaceContent(from file: URL, channel: String, epoch: String) throws {
        try db.execute("PRAGMA foreign_keys = OFF")
        defer { try? db.execute("PRAGMA foreign_keys = ON") }
        try db.execute("ATTACH DATABASE ? AS incoming", [file.path])
        defer { try? db.execute("DETACH DATABASE incoming") }
        try db.transaction {
            for table in ["fold_groups", "revisions", "branches", "prompts", "folders", "workbench", "quick_ball", "sync_objects"] {
                try db.execute("DELETE FROM main.\(table)")
            }
            for table in ["folders", "prompts", "branches", "revisions", "fold_groups", "workbench", "quick_ball", "sync_objects"] {
                try db.execute("INSERT INTO main.\(table) SELECT * FROM incoming.\(table)")
            }
            for table in ["sync_inbox", "sync_graph_inbox", "sync_baselines", "sync_graph_heads", "sync_history", "sync_outbox", "sync_mailbox_state", "sync_mailbox_outbox", "sync_mailbox_seen", "sync_mailbox_counter", "sync_mailbox_conflict"] {
                try db.execute("DELETE FROM \(table)")
            }
            try db.execute("DELETE FROM meta WHERE key LIKE 'sync_epoch:%'")
            try db.execute("INSERT INTO meta(key, value) VALUES (?, ?)", ["sync_epoch:\(channel)", epoch])
            let broken = try db.query("PRAGMA foreign_key_check") { $0.text(0) }
            guard broken.isEmpty else { throw StoreError.invalidInput("完整快照的对象引用无效") }
        }
    }
}
