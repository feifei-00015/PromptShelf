import CryptoKit
import Foundation

/// V1 synchronizes folder structure and drafts; GraphSync adds V2 version objects.
/// Both clients use the same directory protocol and keep the active SQLite outside it.
struct SyncChannel: Identifiable, Codable {
    let id: String
    let kind: String
    let path: String
    var epoch = ""

    private var sharedRoot: URL { URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("PromptShelfSync") }
    var eventRoot: URL {
        epoch.isEmpty ? sharedRoot.appendingPathComponent("v1") : sharedRoot.appendingPathComponent("epochs/\(epoch)/v1")
    }
    var graphRoot: URL {
        epoch.isEmpty ? sharedRoot.appendingPathComponent("v2") : sharedRoot.appendingPathComponent("epochs/\(epoch)/v2")
    }
    var maintenanceRoot: URL {
        epoch.isEmpty ? sharedRoot.appendingPathComponent("maintenance") : sharedRoot.appendingPathComponent("epochs/\(epoch)/maintenance")
    }
}

enum SyncFolderStatus {
    case green, yellow, red
}

struct SyncEvent: Codable {
    let version: Int
    let channel: String
    let device: String
    let id: String
    let kind: String
    let object: String
    let base: [String: String]?
    let data: [String: String]?
    let graphBase: String?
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
    var title: String { status == "error" ? "文件异常" : remote?["title"] ?? remote?["name"] ?? local?["title"] ?? local?["name"] ?? "已删除项目" }
}

final class SyncEngine {
    private let store: LibraryStore
    private var db: Database { store.database }
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(store: LibraryStore) {
        self.store = store
        encoder.outputFormatting = [.sortedKeys]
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
        let syncRoot = root.appendingPathComponent("PromptShelfSync/v1", isDirectory: true)
        let manifest = syncRoot.appendingPathComponent("manifest.json")
        let id: String
        if FileManager.default.fileExists(atPath: manifest.path) {
            let value = try decoder.decode([String: String].self, from: Data(contentsOf: manifest))
            guard value["version"] == "1", let existing = value["channel"], UUID(uuidString: existing) != nil else {
                throw StoreError.invalidInput("同步目录的协议或标识无效")
            }
            id = existing
        } else {
            id = UUID().uuidString.lowercased()
            try FileManager.default.createDirectory(at: syncRoot, withIntermediateDirectories: true)
            try encoder.encode(["version": "1", "channel": id]).write(to: manifest, options: .atomic)
        }
        let channel = SyncChannel(id: id, kind: kind, path: root.path)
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
        let manifest = root.appendingPathComponent("PromptShelfSync/v1/manifest.json")
        guard let data = try? Data(contentsOf: manifest),
              let value = try? decoder.decode([String: String].self, from: data),
              value["version"] == "1", value["channel"] == channel.id else { return .red }
        return FileManager.default.isWritableFile(atPath: manifest.deletingLastPathComponent().path) ? .green : .yellow
    }

    func scan() throws -> (sent: Int, received: Int) {
        guard let channel = try activeChannel() else { throw StoreError.invalidInput("请先选择同步目录") }
        let root = channel.eventRoot
        if !channel.epoch.isEmpty && !FileManager.default.fileExists(atPath: root.appendingPathComponent("manifest.json").path) {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try encoder.encode(["version": "1", "channel": channel.id])
                .write(to: root.appendingPathComponent("manifest.json"), options: .atomic)
        }
        let manifest = try decoder.decode([String: String].self,
                                          from: Data(contentsOf: root.appendingPathComponent("manifest.json")))
        guard manifest["channel"] == channel.id else { throw StoreError.invalidInput("同步目录标识已变化，已停止读写") }
        let device = try deviceID()
        let events = root.appendingPathComponent("events", isDirectory: true)
        try FileManager.default.createDirectory(at: events, withIntermediateDirectories: true)
        let outbox = SyncOutbox(store: store)
        var sent = try outbox.flush(channel: channel, kind: "folder")
        sent += try outbox.flush(channel: channel, kind: "prompt")
        try db.execute("DELETE FROM sync_inbox WHERE channel_id = ? AND status = 'error' AND event_id LIKE 'invalid:%'", [channel.id])
        var received = 0
        let deviceDirs = try FileManager.default.contentsOfDirectory(at: events, includingPropertiesForKeys: nil)
        for dir in deviceDirs where dir.lastPathComponent != device {
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "json" {
                do {
                    let stem = file.deletingPathExtension().lastPathComponent
                    let parts = stem.split(separator: "-")
                    guard parts.count >= 6, let digest = parts.last else { throw StoreError.invalidInput("变更文件名无效") }
                    let bytes = try Data(contentsOf: file)
                    guard SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == digest else {
                        throw StoreError.invalidInput("变更文件校验失败")
                    }
                    let event = try decoder.decode(SyncEvent.self, from: bytes)
                    guard event.version == 1, event.channel == channel.id, event.device == dir.lastPathComponent,
                          (event.kind == "folder" || event.kind == "prompt"),
                          stem == "\(event.id)-\(digest)" else {
                        throw StoreError.invalidInput("变更文件的协议或通道不匹配")
                    }
                    if try db.query("SELECT 1 FROM sync_history WHERE channel_id = ? AND event_id = ? LIMIT 1", [channel.id, event.id], map: { $0.int(0) }).first != nil { continue }
                    let previous = try db.query("SELECT kind, object_id, base_json, data_json, COALESCE(graph_base, '-') FROM sync_inbox WHERE channel_id = ? AND event_id = ?",
                                                [channel.id, event.id]) { ($0.text(0), $0.text(1), $0.text(2), $0.text(3), $0.text(4)) }.first
                    if let previous {
                        guard previous.0 == event.kind, previous.1 == event.object,
                              previous.2 == json(event.base), previous.3 == json(event.data), previous.4 == (event.graphBase ?? "-") else {
                            throw StoreError.invalidInput("同一变更编号出现不同内容")
                        }
                        continue
                    }
                    let local = try current(kind: event.kind, object: event.object)
                    let conflicts = merge(base: event.base, local: local, remote: event.data).conflicts
                    let waiting = try needsPredecessor(channel: channel.id, kind: event.kind,
                                                       object: event.object, eventID: event.id,
                                                       base: event.base, remote: event.data)
                    try db.execute("INSERT INTO sync_inbox(channel_id, event_id, kind, object_id, base_json, data_json, status, graph_base) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                                   [channel.id, event.id, event.kind, event.object, json(event.base), json(event.data),
                                    waiting ? "waiting" : !conflicts.isEmpty ? "conflict" : "ready", event.graphBase])
                    received += 1
                } catch {
                    // Keep invalid files on disk for diagnosis; they never enter the business database.
                    let identifier = "invalid:" + file.lastPathComponent
                    try db.execute("INSERT OR REPLACE INTO sync_inbox(channel_id, event_id, kind, object_id, base_json, data_json, status, reason) VALUES (?, ?, '', '', 'null', 'null', 'error', ?)",
                                   [channel.id, identifier, error.localizedDescription])
                }
            }
        }
        for kind in ["folder", "prompt"] {
            let objects = try allObjects(kind: kind)
            for object in objects {
                let currentValue = try current(kind: kind, object: object)
                let old = try baseline(channel: channel.id, kind: kind, object: object)
                if currentValue == old { continue }
                try publish(channel: channel, device: device, kind: kind, object: object,
                            base: old, data: currentValue)
                sent += try outbox.flush(channel: channel, kind: kind)
            }
        }
        return (sent, received)
    }

    func scanV2() throws -> (sent: Int, received: Int) {
        if try FullSnapshotSync(store: store).pending() != nil { return (0, 0) }
        let v1 = try scan()
        guard let channel = try activeChannel() else { throw StoreError.invalidInput("请先选择同步目录") }
        let graph = try GraphSync(store: store).scan(channel: channel, device: deviceID())
        try? SyncCleanup(store: store).run(channel: channel, device: deviceID())
        return (v1.sent + graph.sent, v1.received + graph.received)
    }

    func incoming() throws -> [SyncIncoming] {
        guard let channel = try activeChannel() else { return [] }
        let rows = try db.query("SELECT event_id, kind, object_id, base_json, data_json, status, reason, COALESCE(graph_base, '-') FROM sync_inbox WHERE channel_id = ? AND status IN ('ready','conflict','waiting','error') ORDER BY rowid DESC", [channel.id]) {
            ($0.text(0), $0.text(1), $0.text(2), $0.text(3), $0.text(4), $0.text(5), $0.text(6), $0.text(7))
        }
        let v1 = try rows.map { row in
            let base = decodeMap(row.3), remote = decodeMap(row.4)
            let local = try current(kind: row.1, object: row.2)
            let bootstrap = local == nil && SyncCleanup(store: store).checkpointID(channel: channel, kind: row.1, object: row.2) == row.0
            let conflicts = bootstrap ? [] : merge(base: base, local: local, remote: remote).conflicts
            let graphDiverged: Bool
            if !bootstrap && row.1 == "prompt" && row.7 != "-" && !samePromptVersionContent(base, remote) {
                graphDiverged = try !GraphSync(store: store).contextCompatible(prompt: row.2, expected: row.7, channel: channel)
            } else {
                graphDiverged = false
            }
            let graphPending: Bool
            if graphDiverged {
                graphPending = try db.query("SELECT 1 FROM sync_graph_inbox WHERE channel_id = ? AND prompt_id = ? AND head = ? AND status = 'ready' LIMIT 1", [channel.id, row.2, row.7]) { $0.int(0) }.first != nil
            } else {
                graphPending = false
            }
            let waiting: Bool
            if row.5 == "error" { waiting = false }
            else { waiting = try needsPredecessor(channel: channel.id, kind: row.1,
                                                  object: row.2, eventID: row.0, base: base, remote: remote) || graphPending }
            return SyncIncoming(id: row.0, kind: row.1, object: row.2, base: base,
                                remote: remote, local: local, conflicts: conflicts,
                                status: row.5 == "error" ? "error" : waiting ? "waiting" : graphDiverged || !conflicts.isEmpty ? "conflict" : "ready",
                                reason: row.5 == "error" ? row.6 : waiting ? "等待前置变更或引用的文件夹" : graphDiverged ? "本地版本树与远端变更的起点不同，请确认" : !conflicts.isEmpty ? row.6 : "")
        }
        return v1
    }

    func incomingV2() throws -> [SyncIncoming] {
        let v1 = try incoming()
        guard let channel = try activeChannel() else { return v1 }
        return v1 + (try GraphSync(store: store).incoming(channel: channel))
    }

    func apply(_ eventID: String, remoteFields: Set<String> = []) throws {
        if let channel = try activeChannel(), try GraphSync(store: store).incoming(channel: channel).contains(where: { $0.id == eventID }) {
            try GraphSync(store: store).apply(eventID, channel: channel, remoteFields: remoteFields)
            return
        }
        guard let channel = try activeChannel(), let item = try incoming().first(where: { $0.id == eventID }),
              item.status != "error", item.status != "waiting" else { throw StoreError.invalidInput("待处理变更尚不可应用") }
        let result = merge(base: item.base, local: try current(kind: item.kind, object: item.object), remote: item.remote)
        let bootstrap = item.local == nil && SyncCleanup(store: store).checkpointID(channel: channel, kind: item.kind, object: item.object) == item.id
        var selected = bootstrap ? item.remote : result.value
        for field in bootstrap ? [] : result.conflicts {
            if field == "删除" {
                selected = remoteFields.contains(field) ? item.remote : item.local
            } else if remoteFields.contains(field) {
                selected?[field] = item.remote?[field]
            }
        }
        try db.transaction {
            try write(kind: item.kind, object: item.object, value: selected)
            try setBaseline(channel: channel.id, kind: item.kind, object: item.object,
                            value: selected == item.remote ? selected : item.remote)
            try db.execute("UPDATE sync_inbox SET status = 'applied' WHERE channel_id = ? AND event_id = ?", [channel.id, eventID])
        }
        try store.reload()
    }

    func reject(_ eventID: String) throws {
        if let channel = try activeChannel(), try GraphSync(store: store).incoming(channel: channel).contains(where: { $0.id == eventID }) {
            try GraphSync(store: store).reject(eventID, channel: channel)
            return
        }
        guard let channel = try activeChannel(),
              let item = try incoming().first(where: { $0.id == eventID && $0.status != "error" }) else { return }
        try db.transaction {
            try setBaseline(channel: channel.id, kind: item.kind, object: item.object, value: item.remote)
            try db.execute("UPDATE sync_inbox SET status = 'rejected' WHERE channel_id = ? AND event_id = ?", [channel.id, eventID])
        }
    }

    func deviceID() throws -> String {
        let existing = try db.query("SELECT value FROM meta WHERE key = 'sync_device_id'", map: { $0.text(0) }).first
        if let existing { return existing }
        let value = UUID().uuidString.lowercased()
        try db.execute("INSERT INTO meta(key, value) VALUES ('sync_device_id', ?)", [value])
        return value
    }

    private func needsPredecessor(channel: String, kind: String, object: String, eventID: String,
                                  base: [String: String]?, remote: [String: String]?) throws -> Bool {
        if let base {
            let local = try current(kind: kind, object: object)
            let knownID = try localID(kind: kind, object: object)
            let checkpoint = try activeChannel().flatMap {
                SyncCleanup(store: store).checkpointID(channel: $0, kind: kind, object: object)
            }
            if local == nil && knownID == nil && checkpoint != eventID { return true }
            if local != base {
                let previous = try db.query("SELECT 1 FROM sync_inbox WHERE channel_id = ? AND kind = ? AND object_id = ? AND event_id != ? AND data_json = ? AND status IN ('ready','conflict','waiting') LIMIT 1",
                                            [channel, kind, object, eventID, json(base)]) { $0.int(0) }.first
                if previous != nil { return true }
            }
        }
        guard let remote else { return false }
        let references = kind == "folder" ? [remote["parent"], remote["trashRoot"]]
                                          : [remote["folder"], remote["trashFolder"]]
        for folder in references.compactMap({ $0 }) where !folder.isEmpty {
            guard let id = try localID(kind: "folder", object: folder) else { return true }
            let exists = try db.query("SELECT 1 FROM folders WHERE id = ?", [String(id)]) { $0.int(0) }.first
            if exists == nil { return true }
        }
        return false
    }

    private func objectID(kind: String, localID: Int) throws -> String {
        let existing = try db.query("SELECT object_id FROM sync_objects WHERE kind = ? AND local_id = ?",
                                    [kind, String(localID)], map: { $0.text(0) }).first
        if let existing { return existing }
        let value = UUID().uuidString.lowercased()
        try db.execute("INSERT INTO sync_objects(kind, local_id, object_id) VALUES (?, ?, ?)", [kind, String(localID), value])
        return value
    }

    private func localID(kind: String, object: String) throws -> Int? {
        try db.query("SELECT local_id FROM sync_objects WHERE kind = ? AND object_id = ?", [kind, object]) { $0.int(0) }.first
    }

    private func reference(kind: String, localID: Int?) throws -> String {
        guard let localID else { return "" }
        return try objectID(kind: kind, localID: localID)
    }

    private func allObjects(kind: String) throws -> [String] {
        let table = kind == "folder" ? "folders" : "prompts"
        let ids = try db.query("SELECT id FROM \(table)") { $0.int(0) }
        for id in ids { _ = try objectID(kind: kind, localID: id) }
        return try db.query("SELECT object_id FROM sync_objects WHERE kind = ?", [kind]) { $0.text(0) }
    }

    func prepareFullSnapshotIDs(channel: SyncChannel) throws {
        _ = try allObjects(kind: "folder")
        _ = try allObjects(kind: "prompt")
        try GraphSync(store: store).prepareFullSnapshotIDs(channel: channel)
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

    private func baseline(channel: String, kind: String, object: String) throws -> [String: String]? {
        let value = try db.query("SELECT payload FROM sync_baselines WHERE channel_id = ? AND kind = ? AND object_id = ?", [channel, kind, object]) { $0.text(0) }.first
        return value.flatMap(decodeMap)
    }

    private func setBaseline(channel: String, kind: String, object: String, value: [String: String]?) throws {
        try db.execute("INSERT OR REPLACE INTO sync_baselines(channel_id, kind, object_id, payload) VALUES (?, ?, ?, ?)",
                       [channel, kind, object, json(value)])
    }

    func json(_ value: [String: String]?) -> String {
        guard let value, let data = try? encoder.encode(value) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }

    func samePromptVersionContent(_ a: [String: String]?, _ b: [String: String]?) -> Bool {
        guard let a, let b else { return false }
        return ["title", "body", "tags", "styles"].allSatisfy { field in
            guard let left = a[field], let right = b[field] else { return false }
            return left == right
        }
    }

    func promptContextCompatible(channel: SyncChannel, object: String, expected: [String: String]) throws -> Bool {
        if samePromptVersionContent(try current(kind: "prompt", object: object), expected) { return true }
        func hash(_ value: String) -> String {
            SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        var cursor = hash(json(try current(kind: "prompt", object: object)))
        let target = hash(json(expected))
        if cursor == target { return true }
        var history = try db.query("SELECT base_json, data_json FROM sync_inbox WHERE channel_id = ? AND kind = 'prompt' AND object_id = ? AND status = 'applied'", [channel.id, object]) {
            (hash($0.text(0)), hash($0.text(1)))
        }
        history += try db.query("SELECT base_hash, head_hash FROM sync_history WHERE channel_id = ? AND kind = 'prompt' AND object_id = ?", [channel.id, object]) {
            ($0.text(0), $0.text(1))
        }
        var seen = Set<String>()
        while seen.insert(cursor).inserted {
            guard let previous = history.first(where: { $0.1 == cursor }) else { return false }
            cursor = previous.0
            if cursor == target { return true }
        }
        return false
    }

    private func decodeMap(_ value: String) -> [String: String]? {
        try? decoder.decode([String: String].self, from: Data(value.utf8))
    }

    private func merge(base: [String: String]?, local: [String: String]?, remote: [String: String]?) -> (value: [String: String]?, conflicts: [String]) {
        if local == base { return (remote, []) }
        if remote == base || local == remote { return (local, []) }
        guard let local, let remote, let base else { return (local, ["删除"]) }
        var result = local
        var conflicts: [String] = []
        for field in Set(base.keys).union(local.keys).union(remote.keys).sorted() {
            let old = base[field], left = local[field], right = remote[field]
            if left == old { result[field] = right }
            else if right != old && left != right { conflicts.append(field) }
        }
        return (result, conflicts)
    }

    private func publish(channel: SyncChannel, device: String, kind: String, object: String,
                         base: [String: String]?, data: [String: String]?) throws {
        let event = SyncEvent(version: 1, channel: channel.id, device: device, id: UUID().uuidString.lowercased(),
                              kind: kind, object: object, base: base, data: data,
                              graphBase: kind == "prompt" ? try GraphSync(store: store).publishedHead(prompt: object, channel: channel) : nil)
        let bytes = try encoder.encode(event)
        try SyncOutbox(store: store).enqueue(channel: channel.id, kind: kind, object: object,
                                             id: event.id, bytes: bytes, committedValue: json(data))
    }

    private func resolvedID(kind: String, object: String) throws -> Int? {
        guard !object.isEmpty else { return nil }
        guard let id = try localID(kind: kind, object: object) else {
            throw StoreError.invalidInput("所需的文件夹尚未同步，请先应用文件夹变更")
        }
        return id
    }

    private func write(kind: String, object: String, value: [String: String]?) throws {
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
