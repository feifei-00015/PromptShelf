import CryptoKit
import Foundation

/// An event keeps its ID and bytes until both the shared file and local checkpoint are durable.
final class SyncOutbox {
    private let store: LibraryStore
    private var db: Database { store.database }

    init(store: LibraryStore) { self.store = store }

    func enqueue(channel: String, kind: String, object: String, id: String,
                 bytes: Data, committedValue: String) throws {
        try db.execute("INSERT INTO sync_outbox(channel_id, kind, object_id, event_id, payload, committed_value) VALUES (?, ?, ?, ?, ?, ?)",
                       [channel, kind, object, id, String(decoding: bytes, as: UTF8.self), committedValue])
    }

    func flush(channel: SyncChannel, kind: String) throws -> Int {
        let rows = try db.query("SELECT object_id, event_id, payload, committed_value FROM sync_outbox WHERE channel_id = ? AND kind = ? ORDER BY rowid",
                                [channel.id, kind]) { ($0.text(0), $0.text(1), $0.text(2), $0.text(3)) }
        let device = try SyncEngine(store: store).deviceID()
        for row in rows {
            let bytes = Data(row.2.utf8)
            let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            let protocolVersion = kind == "graph" ? "v2" : "v1"
            let dir = URL(fileURLWithPath: channel.path, isDirectory: true)
                .appendingPathComponent("PromptShelfSync/\(protocolVersion)/events/\(device)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent("\(row.1)-\(digest).json")
            if FileManager.default.fileExists(atPath: file.path) {
                guard try Data(contentsOf: file) == bytes else { throw StoreError.invalidInput("待发布事件与已有文件不一致") }
            } else {
                try bytes.write(to: file, options: .atomic)
            }
            try db.transaction {
                if kind == "graph" {
                    try GraphSync(store: store).setHead(channel.id, row.0, row.3)
                } else {
                    try db.execute("INSERT OR REPLACE INTO sync_baselines(channel_id, kind, object_id, payload) VALUES (?, ?, ?, ?)",
                                   [channel.id, kind, row.0, row.3])
                }
                try db.execute("DELETE FROM sync_outbox WHERE channel_id = ? AND kind = ? AND object_id = ?",
                               [channel.id, kind, row.0])
            }
        }
        return rows.count
    }
}
