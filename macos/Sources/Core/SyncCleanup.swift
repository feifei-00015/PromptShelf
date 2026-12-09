import CryptoKit
import Foundation

/// Keeps one complete event per object after every registered device has caught up.
final class SyncCleanup {
    private struct Receipt: Codable {
        let channel: String
        let drafts: [String: String]
        let graphs: [String: String]
        let pending: Bool
        let checkpoint: String
    }

    private struct Checkpoint: Codable {
        let channel: String
        let heads: [String: String]
    }

    private struct EventFile {
        let url: URL
        let id: String
        let state: String
    }

    private let store: LibraryStore
    private var db: Database { store.database }
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(store: LibraryStore) {
        self.store = store
        encoder.outputFormatting = [.sortedKeys]
    }

    private func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func root(_ channel: SyncChannel) -> URL {
        URL(fileURLWithPath: channel.path, isDirectory: true)
            .appendingPathComponent("PromptShelfSync/maintenance", isDirectory: true)
    }

    func checkpointID(channel: SyncChannel, kind: String, object: String) -> String? {
        let url = root(channel).appendingPathComponent("checkpoint.json")
        guard let data = try? Data(contentsOf: url),
              let checkpoint = try? decoder.decode(Checkpoint.self, from: data),
              checkpoint.channel == channel.id else { return nil }
        let key = kind == "graph" ? "v2:\(object)" : "v1:\(kind):\(object)"
        return checkpoint.heads[key]
    }

    func run(channel: SyncChannel, device: String) throws {
        defer { try? compactInbox(channel: channel) }
        let base = root(channel)
        let devices = base.appendingPathComponent("devices", isDirectory: true)
        let receipts = base.appendingPathComponent("receipts", isDirectory: true)
        try FileManager.default.createDirectory(at: devices, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: receipts, withIntermediateDirectories: true)
        let deviceURL = devices.appendingPathComponent("\(device).txt")
        if !FileManager.default.fileExists(atPath: deviceURL.path) {
            try Data(device.utf8).write(to: deviceURL, options: .atomic)
        }

        let drafts = Dictionary(uniqueKeysWithValues: try db.query("SELECT kind, object_id, payload FROM sync_baselines WHERE channel_id = ?", [channel.id]) {
            ("\($0.text(0)):\($0.text(1))", hash(Data($0.text(2).utf8)))
        })
        let graphs = Dictionary(uniqueKeysWithValues: try db.query("SELECT prompt_id, head FROM sync_graph_heads WHERE channel_id = ?", [channel.id]) {
            ($0.text(0), $0.text(1))
        })
        let pendingV1 = try db.query("SELECT 1 FROM sync_inbox WHERE channel_id = ? AND status IN ('ready','conflict','waiting','error') LIMIT 1", [channel.id]) { $0.int(0) }.first != nil
        let pendingV2 = try db.query("SELECT 1 FROM sync_graph_inbox WHERE channel_id = ? AND status IN ('ready','conflict','waiting','error') LIMIT 1", [channel.id]) { $0.int(0) }.first != nil
        let checkpointURL = base.appendingPathComponent("checkpoint.json")
        let checkpointData = try? Data(contentsOf: checkpointURL)
        let checkpointHash = checkpointData.map(hash) ?? ""
        let receipt = Receipt(channel: channel.id, drafts: drafts, graphs: graphs,
                              pending: pendingV1 || pendingV2, checkpoint: checkpointHash)
        let receiptURL = receipts.appendingPathComponent("\(device).json")
        let receiptData = try encoder.encode(receipt)
        if (try? Data(contentsOf: receiptURL)) != receiptData {
            try receiptData.write(to: receiptURL, options: .atomic)
        }

        let registered = try FileManager.default.contentsOfDirectory(at: devices, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "txt" }.map { $0.deletingPathExtension().lastPathComponent }
        guard registered.count >= 2 else { return }
        let all = try registered.map { id -> Receipt in
            let data = try Data(contentsOf: receipts.appendingPathComponent("\(id).json"))
            return try decoder.decode(Receipt.self, from: data)
        }
        guard all.allSatisfy({ $0.channel == channel.id && !$0.pending && $0.drafts == drafts && $0.graphs == graphs }) else { return }

        var groups = [String: [EventFile]]()
        let transport = URL(fileURLWithPath: channel.path, isDirectory: true).appendingPathComponent("PromptShelfSync")
        for version in ["v1", "v2"] {
            let events = transport.appendingPathComponent("\(version)/events", isDirectory: true)
            guard FileManager.default.fileExists(atPath: events.path) else { continue }
            for directory in try FileManager.default.contentsOfDirectory(at: events, includingPropertiesForKeys: [.isDirectoryKey])
                where (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where file.pathExtension == "json" {
                    let data = try Data(contentsOf: file)
                    if version == "v1" {
                        let event = try decoder.decode(SyncEvent.self, from: data)
                        guard event.channel == channel.id, file.lastPathComponent == "\(event.id)-\(hash(data)).json" else { return }
                        let state = hash(Data(SyncEngine(store: store).json(event.data).utf8))
                        groups["v1:\(event.kind):\(event.object)", default: []].append(EventFile(url: file, id: event.id, state: state))
                    } else {
                        let event = try decoder.decode(GraphEvent.self, from: data)
                        guard event.channel == channel.id, file.lastPathComponent == "\(event.id)-\(hash(data)).json" else { return }
                        groups["v2:\(event.prompt)", default: []].append(EventFile(url: file, id: event.id, state: event.head))
                    }
                }
            }
        }
        var heads = [String: String]()
        for (key, files) in groups {
            let target = key.hasPrefix("v1:") ? drafts[String(key.dropFirst(3))] : graphs[String(key.dropFirst(3))]
            guard let target, let selected = files.filter({ $0.state == target }).max(by: { $0.id < $1.id }) else { continue }
            heads[key] = selected.id
        }
        let desired = Checkpoint(channel: channel.id, heads: heads)
        let desiredData = try encoder.encode(desired)
        if checkpointData != desiredData {
            try desiredData.write(to: checkpointURL, options: .atomic)
            return
        }
        guard all.allSatisfy({ $0.checkpoint == hash(desiredData) }) else { return }
        for (key, files) in groups where files.count > 1 {
            guard let selected = heads[key] else { continue }
            for file in files where file.id != selected {
                try FileManager.default.removeItem(at: file.url)
            }
        }
    }

    private func compactInbox(channel: SyncChannel) throws {
        let transport = URL(fileURLWithPath: channel.path, isDirectory: true).appendingPathComponent("PromptShelfSync")
        func existing(_ version: String) throws -> Set<String> {
            let root = transport.appendingPathComponent("\(version)/events", isDirectory: true)
            guard FileManager.default.fileExists(atPath: root.path) else { return [] }
            var ids = Set<String>()
            for directory in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])
                where (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                for file in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "json" {
                    ids.insert(String(file.lastPathComponent.prefix(36)))
                }
            }
            return ids
        }
        let v1Files = try existing("v1"), v2Files = try existing("v2")
        let v1Rows = try db.query("SELECT event_id, kind, object_id, base_json, data_json, status FROM sync_inbox WHERE channel_id = ? AND status IN ('applied','rejected')", [channel.id]) {
            ($0.text(0), $0.text(1), $0.text(2), $0.text(3), $0.text(4), $0.text(5))
        }
        let v2Rows = try db.query("SELECT event_id, prompt_id, base, head, status FROM sync_graph_inbox WHERE channel_id = ? AND status IN ('applied','rejected')", [channel.id]) {
            ($0.text(0), $0.text(1), $0.text(2), $0.text(3), $0.text(4))
        }
        if !v1Rows.contains(where: { !v1Files.contains($0.0) }) && !v2Rows.contains(where: { !v2Files.contains($0.0) }) { return }
        try db.transaction {
            for row in v1Rows where !v1Files.contains(row.0) {
                try db.execute("INSERT OR IGNORE INTO sync_history(channel_id,event_id,kind,object_id,base_hash,head_hash) VALUES (?,?,?,?,?,?)",
                               [channel.id, row.0, row.5 == "applied" ? row.1 : "seen", row.2,
                                hash(Data(row.3.utf8)), hash(Data(row.4.utf8))])
                try db.execute("DELETE FROM sync_inbox WHERE channel_id = ? AND event_id = ?", [channel.id, row.0])
            }
            for row in v2Rows where !v2Files.contains(row.0) {
                try db.execute("INSERT OR IGNORE INTO sync_history(channel_id,event_id,kind,object_id,base_hash,head_hash) VALUES (?,?,?,?,?,?)",
                               [channel.id, row.0, row.4 == "applied" ? "graph" : "seen", row.1, row.2, row.3])
                try db.execute("DELETE FROM sync_graph_inbox WHERE channel_id = ? AND event_id = ?", [channel.id, row.0])
            }
        }
    }
}
