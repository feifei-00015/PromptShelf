import CryptoKit
import Foundation

// V2: immutable, content-addressed revision objects plus a tree object for refs.
// V1 still owns folders and draft field merging; both protocols share one channel ID.
struct GraphTree: Codable {
    var revisions: [String: String]
    var branches: [String: [String: String]]
    var folds: [String: [String: String]]
    var current: [String: String]
}

struct GraphEvent: Codable {
    let version: Int
    let channel: String
    let device: String
    let id: String
    let prompt: String
    let base: String
    let head: String
    let promptBase: [String: String]?
}

final class GraphSync {
    private let store: LibraryStore
    private var db: Database { store.database }
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(store: LibraryStore) {
        self.store = store
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    }

    private func root(_ channel: SyncChannel) -> URL {
        channel.graphRoot
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func put<T: Encodable>(_ value: T, channel: SyncChannel) throws -> String {
        let data = try encoder.encode(value)
        let hash = digest(data)
        let url = root(channel).appendingPathComponent("objects/\(hash.prefix(2))/\(hash).json")
        if !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }
        return hash
    }

    private func get<T: Decodable>(_ hash: String, channel: SyncChannel, as type: T.Type) throws -> T {
        guard hash.count == 64, hash.allSatisfy({ $0.isHexDigit }) else { throw StoreError.invalidInput("V2 对象编号无效") }
        let url = root(channel).appendingPathComponent("objects/\(hash.prefix(2))/\(hash).json")
        let data = try Data(contentsOf: url)
        guard digest(data) == hash else { throw StoreError.invalidInput("V2 对象校验失败") }
        return try decoder.decode(type, from: data)
    }

    private func objectID(_ kind: String, _ id: Int) throws -> String {
        if let value = try db.query("SELECT object_id FROM sync_objects WHERE kind = ? AND local_id = ?", [kind, String(id)], map: { $0.text(0) }).first { return value }
        let value = UUID().uuidString.lowercased()
        try db.execute("INSERT INTO sync_objects(kind, local_id, object_id) VALUES (?, ?, ?)", [kind, String(id), value])
        return value
    }

    private func localID(_ kind: String, _ object: String) throws -> Int? {
        guard !object.isEmpty else { return nil }
        return try db.query("SELECT local_id FROM sync_objects WHERE kind = ? AND object_id = ?", [kind, object], map: { $0.int(0) }).first
    }

    private func ref(_ kind: String, _ id: Int?) throws -> String {
        guard let id else { return "" }
        return try objectID(kind, id)
    }

    private func bind(_ kind: String, _ id: Int, _ object: String) throws {
        try db.execute("INSERT INTO sync_objects(kind, local_id, object_id) VALUES (?, ?, ?)", [kind, String(id), object])
    }

    private func snapshot(promptID: Int, channel: SyncChannel) throws -> GraphTree {
        var tree = GraphTree(revisions: [:], branches: [:], folds: [:], current: [:])
        let revisionRows = try db.query("SELECT id, number, title, body, tags, created_at, parent_id, branch_id, version_name, note, summary, details, placeholder_styles, archived, locked, merged_from_id, pending FROM revisions WHERE prompt_id = ?", [String(promptID)]) { row in
            (row.int(0), row.int(1), row.text(2), row.text(3), row.text(4), row.double(5), row.optionalInt(6), row.optionalInt(7), row.text(8), row.text(9), row.text(10), row.text(11), row.text(12), row.int(13), row.int(14), row.optionalInt(15), row.int(16))
        }
        for r in revisionRows {
            let object = try objectID("revision", r.0)
            let value = ["number": String(r.1), "title": r.2, "body": r.3, "tags": r.4,
                         "created": String(r.5), "parent": try ref("revision", r.6), "branch": try ref("branch", r.7),
                         "versionName": r.8, "note": r.9, "summary": r.10, "details": r.11, "styles": r.12,
                         "archived": String(r.13), "locked": String(r.14), "mergedFrom": try ref("revision", r.15), "pending": String(r.16)]
            tree.revisions[object] = try put(value, channel: channel)
        }
        let branchRows = try db.query("SELECT id, name, tip_id, origin_id FROM branches WHERE prompt_id = ?", [String(promptID)]) {
            ($0.int(0), $0.text(1), $0.optionalInt(2), $0.optionalInt(3))
        }
        for b in branchRows {
            tree.branches[try objectID("branch", b.0)] = ["name": b.1, "tip": try ref("revision", b.2), "origin": try ref("revision", b.3)]
        }
        let foldRows = try db.query("SELECT id, branch_id, first_id, last_id, count FROM fold_groups WHERE prompt_id = ?", [String(promptID)]) {
            ($0.int(0), $0.int(1), $0.int(2), $0.int(3), $0.int(4))
        }
        for f in foldRows {
            tree.folds[try objectID("fold", f.0)] = ["branch": try ref("branch", f.1), "first": try ref("revision", f.2), "last": try ref("revision", f.3), "count": String(f.4)]
        }
        if let p = try db.query("SELECT branch_id, base_revision_id, next_number FROM prompts WHERE id = ?", [String(promptID)], map: { ($0.optionalInt(0), $0.optionalInt(1), $0.int(2)) }).first {
            tree.current = ["branch": try ref("branch", p.0), "base": try ref("revision", p.1), "next": String(p.2)]
        }
        return tree
    }

    func prepareFullSnapshotIDs(channel: SyncChannel) throws {
        let ids = try db.query("SELECT id FROM prompts") { $0.int(0) }
        for id in ids { _ = try snapshot(promptID: id, channel: channel) }
    }

    private func storedHead(_ channel: String, _ prompt: String) throws -> String {
        try db.query("SELECT head FROM sync_graph_heads WHERE channel_id = ? AND prompt_id = ?", [channel, prompt], map: { $0.text(0) }).first ?? ""
    }

    func publishedHead(prompt: String, channel: SyncChannel) throws -> String {
        try storedHead(channel.id, prompt)
    }

    func currentHash(prompt: String, channel: SyncChannel) throws -> String {
        guard let id = try localID("prompt", prompt),
              try db.query("SELECT 1 FROM prompts WHERE id = ?", [String(id)], map: { $0.int(0) }).first != nil else { return "" }
        let published = try storedHead(channel.id, prompt)
        if published.isEmpty {
            let material = try db.query("SELECT (SELECT COUNT(*) FROM revisions WHERE prompt_id = ?) + (SELECT COUNT(*) FROM fold_groups WHERE prompt_id = ?) + (SELECT COUNT(*) FROM branches WHERE prompt_id = ? AND (name != 'main' OR tip_id IS NOT NULL OR origin_id IS NOT NULL))", [String(id), String(id), String(id)]) { $0.int(0) }.first ?? 0
            if material == 0 { return "" }
        }
        let tree = try snapshot(promptID: id, channel: channel)
        return digest(try encoder.encode(tree))
    }

    func contextCompatible(prompt: String, expected: String, channel: SyncChannel) throws -> Bool {
        var cursor = try contextHead(prompt: prompt, channel: channel)
        if cursor == expected { return true }
        var history = try db.query("SELECT base, head FROM sync_graph_inbox WHERE channel_id = ? AND prompt_id = ? AND status = 'applied'", [channel.id, prompt]) {
            ($0.text(0), $0.text(1))
        }
        history += try db.query("SELECT base_hash, head_hash FROM sync_history WHERE channel_id = ? AND kind = 'graph' AND object_id = ?", [channel.id, prompt]) {
            ($0.text(0), $0.text(1))
        }
        var seen = Set<String>()
        while seen.insert(cursor).inserted {
            guard let previous = history.first(where: { $0.1 == cursor }) else { return false }
            cursor = previous.0
            if cursor == expected { return true }
        }
        return false
    }

    func contextHead(prompt: String, channel: SyncChannel) throws -> String {
        let current = try currentHash(prompt: prompt, channel: channel)
        let stored = try db.query("SELECT head, local_hash FROM sync_graph_heads WHERE channel_id = ? AND prompt_id = ?", [channel.id, prompt]) {
            ($0.text(0), $0.text(1))
        }.first
        if let stored, stored.1.isEmpty || stored.1 == current { return stored.0 }
        return current
    }

    func setHead(_ channel: String, _ prompt: String, _ hash: String) throws {
        let local: String
        if let active = try SyncEngine(store: store).activeChannel() {
            if let id = try localID("prompt", prompt) {
                local = digest(try encoder.encode(snapshot(promptID: id, channel: active)))
            } else {
                local = ""
            }
        } else {
            local = hash
        }
        try db.execute("INSERT OR REPLACE INTO sync_graph_heads(channel_id, prompt_id, head, local_hash) VALUES (?, ?, ?, ?)", [channel, prompt, hash, local])
    }

    func scan(channel: SyncChannel, device: String) throws -> (sent: Int, received: Int) {
        let base = root(channel)
        let manifestURL = base.appendingPathComponent("manifest.json")
        if FileManager.default.fileExists(atPath: manifestURL.path) {
            let manifest = try decoder.decode([String: String].self, from: Data(contentsOf: manifestURL))
            guard manifest["version"] == "2", manifest["channel"] == channel.id else { throw StoreError.invalidInput("V2 同步目录标识不匹配") }
        } else {
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            try encoder.encode(["version": "2", "channel": channel.id]).write(to: manifestURL, options: .atomic)
        }
        var received = 0
        let eventsURL = base.appendingPathComponent("events", isDirectory: true)
        try FileManager.default.createDirectory(at: eventsURL, withIntermediateDirectories: true)
        let outbox = SyncOutbox(store: store)
        var sent = try outbox.flush(channel: channel, kind: "graph")
        try db.execute("DELETE FROM sync_graph_inbox WHERE channel_id = ? AND status = 'error' AND event_id LIKE 'invalid:%'", [channel.id])
        for dir in try FileManager.default.contentsOfDirectory(at: eventsURL, includingPropertiesForKeys: nil) where dir.lastPathComponent != device {
            for file in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "json" {
                do {
                    let data = try Data(contentsOf: file)
                    let event = try decoder.decode(GraphEvent.self, from: data)
                    guard event.version == 2, event.channel == channel.id, event.device == dir.lastPathComponent,
                          file.lastPathComponent == "\(event.id)-\(digest(data)).json" else { throw StoreError.invalidInput("V2 事件校验失败") }
                    if try db.query("SELECT 1 FROM sync_history WHERE channel_id = ? AND event_id = ? LIMIT 1", [channel.id, event.id], map: { $0.int(0) }).first != nil { continue }
                    let tree = try get(event.head, channel: channel, as: GraphTree.self)
                    for hash in tree.revisions.values { _ = try get(hash, channel: channel, as: [String: String].self) }
                    if !event.base.isEmpty { _ = try get(event.base, channel: channel, as: GraphTree.self) }
                    let exists = try db.query("SELECT 1 FROM sync_graph_inbox WHERE channel_id = ? AND event_id = ?", [channel.id, event.id], map: { $0.int(0) }).first
                    if exists == nil {
                        let promptBase = event.promptBase.flatMap { try? encoder.encode($0) }.map { String(decoding: $0, as: UTF8.self) }
                        try db.execute("INSERT INTO sync_graph_inbox(channel_id, event_id, prompt_id, base, head, status, prompt_base) VALUES (?, ?, ?, ?, ?, 'ready', ?)", [channel.id, event.id, event.prompt, event.base, event.head, promptBase])
                        received += 1
                    }
                } catch {
                    let id = "invalid:" + file.lastPathComponent
                    try db.execute("INSERT OR REPLACE INTO sync_graph_inbox(channel_id, event_id, prompt_id, base, head, status, reason) VALUES (?, ?, '', '', '', 'error', ?)", [channel.id, id, error.localizedDescription])
                }
            }
        }
        let promptIDs = try db.query("SELECT id FROM prompts", map: { $0.int(0) })
        for id in promptIDs {
            let object = try objectID("prompt", id)
            let tree = try snapshot(promptID: id, channel: channel)
            let head = try put(tree, channel: channel)
            let previous = try storedHead(channel.id, object)
            if head == previous { continue }
            let promptBase = try SyncEngine(store: store).current(kind: "prompt", object: object)
            let event = GraphEvent(version: 2, channel: channel.id, device: device, id: UUID().uuidString.lowercased(), prompt: object, base: previous, head: head, promptBase: promptBase)
            let data = try encoder.encode(event)
            try outbox.enqueue(channel: channel.id, kind: "graph", object: object,
                               id: event.id, bytes: data, committedValue: head)
            sent += try outbox.flush(channel: channel, kind: "graph")
        }
        return (sent, received)
    }

    func incoming(channel: SyncChannel) throws -> [SyncIncoming] {
        let rows = try db.query("SELECT event_id, prompt_id, base, head, status, reason, COALESCE(prompt_base, 'null') FROM sync_graph_inbox WHERE channel_id = ? AND status IN ('ready','error') ORDER BY rowid ASC", [channel.id]) {
            ($0.text(0), $0.text(1), $0.text(2), $0.text(3), $0.text(4), $0.text(5), $0.text(6))
        }
        return try rows.map { r in
            if r.4 == "error" { return SyncIncoming(id: r.0, kind: "graph", object: r.1, base: nil, remote: nil, local: nil, conflicts: [], status: "error", reason: r.5) }
            let remote = try get(r.3, channel: channel, as: GraphTree.self)
            let predecessor = try db.query("SELECT 1 FROM sync_graph_inbox WHERE channel_id = ? AND head = ? AND event_id != ? AND status = 'ready' LIMIT 1", [channel.id, r.2, r.0], map: { $0.int(0) }).first
            var waiting = try localID("prompt", r.1) == nil || predecessor != nil
            let promptBase = try? decoder.decode([String: String].self, from: Data(r.6.utf8))
            let promptID = try localID("prompt", r.1)
            let hasLocalRevisions = try promptID.flatMap { id in
                try db.query("SELECT 1 FROM revisions WHERE prompt_id = ? LIMIT 1", [String(id)], map: { $0.int(0) }).first
            } != nil
            var hasDeletedLocalRevision = false
            if promptID != nil && !hasLocalRevisions && !r.2.isEmpty {
                let baseTree = try get(r.2, channel: channel, as: GraphTree.self)
                for object in baseTree.revisions.keys where try localID("revision", object) != nil {
                    hasDeletedLocalRevision = true
                    break
                }
            }
            let currentDraft = try SyncEngine(store: store).current(kind: "prompt", object: r.1)
            let draftBaseline = try db.query("SELECT payload FROM sync_baselines WHERE channel_id = ? AND kind = 'prompt' AND object_id = ?", [channel.id, r.1]) { $0.text(0) }.first
            let emptyHead = try storedHead(channel.id, r.1).isEmpty
            let checkpointBootstrap = !hasLocalRevisions &&
                emptyHead &&
                SyncCleanup(store: store).checkpointID(channel: channel, kind: "graph", object: r.1) == r.0 &&
                draftBaseline == SyncEngine(store: store).json(currentDraft)
            let promptDiverged: Bool
            if let promptBase, !checkpointBootstrap {
                promptDiverged = try !SyncEngine(store: store).promptContextCompatible(channel: channel, object: r.1, expected: promptBase)
                if promptDiverged {
                    let pending = try db.query("SELECT 1 FROM sync_inbox WHERE channel_id = ? AND kind = 'prompt' AND object_id = ? AND data_json = ? AND status IN ('ready','waiting') LIMIT 1", [channel.id, r.1, SyncEngine(store: store).json(promptBase)]) { $0.int(0) }.first
                    if pending != nil { waiting = true }
                }
            } else {
                promptDiverged = false
            }
            var remoteMap = ["title": "版本树", "body": "\(remote.revisions.count) 个版本 · \(remote.branches.count) 条分支 · \(remote.folds.count) 个折叠组"]
            var baseMap = [String: String](), localMap = [String: String]()
            var conflicts = [String]()
            var diverged = false
            if let promptID, hasLocalRevisions || hasDeletedLocalRevision {
                let base = r.2.isEmpty ? GraphTree(revisions: [:], branches: [:], folds: [:], current: [:]) : try get(r.2, channel: channel, as: GraphTree.self)
                let local = try snapshot(promptID: promptID, channel: channel)
                let localHead = try contextHead(prompt: r.1, channel: channel)
                diverged = localHead != r.2 && r.3 != r.2 && localHead != r.3
                for (object, hash) in remote.revisions {
                    let here = local.revisions[object]
                    let old = base.revisions[object]
                    if here == old || here == hash || here == nil && (old == nil || old == hash) { continue }
                    conflicts.append(object)
                    remoteMap[object] = try revisionPreview(hash, channel: channel)
                    if let old { baseMap[object] = try revisionPreview(old, channel: channel) }
                    if let here { localMap[object] = try revisionPreview(here, channel: channel) }
                    else { localMap[object] = "已删除" }
                }
                for (object, old) in base.revisions where remote.revisions[object] == nil {
                    if let here = local.revisions[object], here != old {
                        conflicts.append(object)
                        remoteMap[object] = "已删除"
                        baseMap[object] = try revisionPreview(old, channel: channel)
                        localMap[object] = try revisionPreview(here, channel: channel)
                    }
                }
                for (object, value) in remote.folds where local.folds[object] != nil && local.folds[object] != base.folds[object] && local.folds[object] != value {
                    conflicts.append(object)
                    remoteMap[object] = String(describing: value)
                    baseMap[object] = String(describing: base.folds[object] ?? [:])
                    localMap[object] = String(describing: local.folds[object] ?? [:])
                }
            }
            return SyncIncoming(id: r.0, kind: "graph", object: r.1, base: baseMap, remote: remoteMap, local: localMap,
                                conflicts: conflicts.sorted(), status: waiting ? "waiting" : diverged || promptDiverged || !conflicts.isEmpty ? "conflict" : "ready",
                                reason: waiting ? "请先应用对应提示词或前一条版本树变更" : promptDiverged ? "本地草稿与远端版本树的起点不同，请确认" : diverged ? "两端都修改了此提示词的版本树，请确认合并结果" : "")
        }
    }

    private func revisionPreview(_ hash: String, channel: SyncChannel) throws -> String {
        let node = try get(hash, channel: channel, as: [String: String].self)
        return "\(node["versionName"] ?? "") · \(node["title"] ?? "")\n\(node["body"] ?? "")"
    }

    func apply(_ eventID: String, channel: SyncChannel, remoteFields: Set<String>) throws {
        guard let r = try db.query("SELECT prompt_id, base, head FROM sync_graph_inbox WHERE channel_id = ? AND event_id = ? AND status = 'ready'", [channel.id, eventID], map: { ($0.text(0), $0.text(1), $0.text(2)) }).first,
              let promptID = try localID("prompt", r.0) else { throw StoreError.invalidInput("请先导入对应提示词") }
        let remote = try get(r.2, channel: channel, as: GraphTree.self)
        let base = r.1.isEmpty ? GraphTree(revisions: [:], branches: [:], folds: [:], current: [:]) : try get(r.1, channel: channel, as: GraphTree.self)
        if let main = remote.branches.first(where: { $0.value["name"] == "main" })?.key,
           try localID("branch", main) == nil,
           let branchID = try db.query("SELECT id FROM branches WHERE prompt_id = ? AND name = 'main' LIMIT 1", [String(promptID)], map: { $0.int(0) }).first,
           try db.query("SELECT 1 FROM sync_objects WHERE kind = 'branch' AND local_id = ?", [String(branchID)], map: { $0.int(0) }).first == nil {
            try bind("branch", branchID, main)
        }
        let local = try snapshot(promptID: promptID, channel: channel)
        let localHead = digest(try encoder.encode(local))
        try db.transaction {
            // Insert branches first so revision.branch_id can resolve on the second pass.
            for (object, value) in remote.branches.sorted(by: { $0.key < $1.key }) where try localID("branch", object) == nil {
                let name = uniqueBranchName(promptID: promptID, desired: value["name"] ?? "branch")
                let id = try db.nextSyncSafeID("branch")
                try db.execute("INSERT INTO branches(id, prompt_id, name) VALUES (?, ?, ?)", [String(id), String(promptID), name])
                try bind("branch", id, object)
            }
            for (object, hash) in remote.revisions.sorted(by: { $0.key < $1.key }) {
                let value = try get(hash, channel: channel, as: [String: String].self)
                if let id = try localID("revision", object) {
                    if local.revisions[object] == hash { continue }
                    if local.revisions[object] != base.revisions[object] && !remoteFields.contains(object) { continue }
                    if local.revisions[object] != nil {
                        try writeRevision(id: id, promptID: promptID, value: value, update: true)
                    } else {
                        if base.revisions[object] != nil && !remoteFields.contains(object) { continue }
                        let newID = try db.nextSyncSafeID("revision")
                        try writeRevision(id: newID, promptID: promptID, value: value, update: false)
                        try db.execute("UPDATE sync_objects SET local_id = ? WHERE kind = 'revision' AND object_id = ?", [String(newID), object])
                    }
                } else {
                    let id = try db.nextSyncSafeID("revision")
                    try writeRevision(id: id, promptID: promptID, value: value, update: false)
                    try bind("revision", id, object)
                }
            }
            for (object, hash) in remote.revisions {
                if local.revisions[object] == nil && base.revisions[object] != nil && !remoteFields.contains(object) { continue }
                let value = try get(hash, channel: channel, as: [String: String].self)
                if local.revisions[object] != nil && local.revisions[object] != base.revisions[object] && !remoteFields.contains(object) { continue }
                guard let id = try localID("revision", object) else { continue }
                try db.execute("UPDATE revisions SET parent_id = ?, branch_id = ?, merged_from_id = ? WHERE id = ?", [try refID("revision", value["parent"]), try refID("branch", value["branch"]), try refID("revision", value["mergedFrom"]), String(id)])
            }
            for (object, value) in remote.branches {
                guard let id = try localID("branch", object) else { continue }
                let old = base.branches[object], here = local.branches[object]
                if old != nil && here != nil && here != old && here != value {
                    if value == old { continue }
                    if here?["tip"] != value["tip"], let tip = try refID("revision", value["tip"]) {
                        let name = uniqueBranchName(promptID: promptID, desired: (value["name"] ?? "branch") + " (远端)")
                        try db.execute("INSERT INTO branches(id, prompt_id, name, tip_id, origin_id) VALUES (?, ?, ?, ?, ?)", [String(try db.nextSyncSafeID("branch")), String(promptID), name, tip, try refID("revision", value["origin"])])
                    }
                    continue
                }
                try db.execute("UPDATE branches SET tip_id = ?, origin_id = ? WHERE id = ?", [try refID("revision", value["tip"]), try refID("revision", value["origin"]), String(id)])
            }
            for (object, value) in remote.folds {
                if let id = try localID("fold", object) {
                    if local.folds[object] != base.folds[object] && local.folds[object] != value && !remoteFields.contains(object) { continue }
                    try db.execute("UPDATE fold_groups SET branch_id = ?, first_id = ?, last_id = ?, count = ? WHERE id = ?", [try refID("branch", value["branch"]), try refID("revision", value["first"]), try refID("revision", value["last"]), value["count"], String(id)])
                } else {
                    let id = try db.nextSyncSafeID("fold")
                    try db.execute("INSERT INTO fold_groups(id, prompt_id, branch_id, first_id, last_id, count) VALUES (?, ?, ?, ?, ?, ?)", [String(id), String(promptID), try refID("branch", value["branch"]), try refID("revision", value["first"]), try refID("revision", value["last"]), value["count"]])
                    try bind("fold", id, object)
                }
            }
            for (object, old) in base.folds where remote.folds[object] == nil {
                if let here = local.folds[object], here == old || remoteFields.contains(object), let id = try localID("fold", object) {
                    try db.execute("DELETE FROM fold_groups WHERE id = ?", [String(id)])
                }
            }
            if local.current == base.current || local.revisions.isEmpty {
                try db.execute("UPDATE prompts SET branch_id = ?, base_revision_id = ?, next_number = MAX(next_number, ?) WHERE id = ?", [try refID("branch", remote.current["branch"]), try refID("revision", remote.current["base"]), remote.current["next"] ?? "1", String(promptID)])
            }
            try db.execute("UPDATE prompts SET next_number = MAX(next_number, (SELECT COALESCE(MAX(number), 0) + 1 FROM revisions WHERE prompt_id = ?)) WHERE id = ?", [String(promptID), String(promptID)])
            for (object, old) in base.revisions where remote.revisions[object] == nil {
                if let here = local.revisions[object], here == old || remoteFields.contains(object), let id = try localID("revision", object) {
                    try db.execute("DELETE FROM revisions WHERE id = ?", [String(id)])
                }
            }
            for (object, old) in base.branches where remote.branches[object] == nil {
                if let here = local.branches[object], here == old || remoteFields.contains(object), let id = try localID("branch", object) {
                    try db.execute("DELETE FROM branches WHERE id = ?", [String(id)])
                }
            }
            if localHead == r.1 {
                let actual = try snapshot(promptID: promptID, channel: channel)
                guard digest(try encoder.encode(actual)) == r.2 else {
                    throw StoreError.invalidInput("版本树接收后与目标快照不一致，已回滚")
                }
            }
            try setHead(channel.id, r.0, r.2)
            try db.execute("UPDATE sync_graph_inbox SET status = 'applied' WHERE channel_id = ? AND event_id = ?", [channel.id, eventID])
        }
        try store.reload()
    }

    private func refID(_ kind: String, _ value: String?) throws -> String? {
        guard let value, !value.isEmpty else { return nil }
        guard let id = try localID(kind, value) else { throw StoreError.invalidInput("V2 对象引用尚未导入：\(kind)") }
        return String(id)
    }

    private func uniqueBranchName(promptID: Int, desired: String) -> String {
        let names = (try? db.query("SELECT name FROM branches WHERE prompt_id = ?", [String(promptID)], map: { $0.text(0) })) ?? []
        if !names.contains(desired) { return desired }
        var i = 2
        while names.contains("\(desired) \(i)") { i += 1 }
        return "\(desired) \(i)"
    }

    private func writeRevision(id: Int, promptID: Int, value: [String: String], update: Bool) throws {
        let requested = Int(value["number"] ?? "") ?? 0
        let occupied = try db.query("SELECT id FROM revisions WHERE prompt_id = ? AND number = ?", [String(promptID), String(requested)], map: { $0.int(0) }).first
        let number: Int
        if occupied == nil || occupied == id { number = requested }
        else { number = try db.query("SELECT COALESCE(MAX(number), 0) + 1 FROM revisions WHERE prompt_id = ?", [String(promptID)], map: { $0.int(0) }).first ?? 1 }
        let fields = [String(number), value["title"], value["body"], value["tags"], value["created"], value["versionName"], value["note"], value["summary"], value["details"], value["styles"], value["archived"], value["locked"], value["pending"]]
        if update {
            try db.execute("UPDATE revisions SET number = ?, title = ?, body = ?, tags = ?, created_at = ?, version_name = ?, note = ?, summary = ?, details = ?, placeholder_styles = ?, archived = ?, locked = ?, pending = ? WHERE id = ?", fields + [String(id)])
        } else {
            try db.execute("INSERT INTO revisions(id, prompt_id, number, title, body, tags, created_at, version_name, note, summary, details, placeholder_styles, archived, locked, pending) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", [String(id), String(promptID)] + fields)
        }
    }

    func reject(_ eventID: String, channel: SyncChannel) throws {
        try db.execute("UPDATE sync_graph_inbox SET status = 'rejected' WHERE channel_id = ? AND event_id = ?", [channel.id, eventID])
    }
}
