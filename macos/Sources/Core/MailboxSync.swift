import CryptoKit
import Foundation

struct MailboxState: Codable, Equatable {
    var fields: [String: String]?
    var revisions: [String: [String: String]] = [:]
    var branches: [String: [String: String]] = [:]
    var folds: [String: [String: String]] = [:]
    var current: [String: String] = [:]
}

struct MailboxEnvelope: Codable {
    let version: Int
    let channel: String
    let device: String
    let deviceName: String?
    let kind: String
    let object: String
    let id: String
    let sequence: Int
    let base: String
    let resolves: [String]
    let savedAt: Int64
    let hash: String
    let data: Data
}

struct MailboxReceipt: Codable {
    let version: Int
    let channel: String
    let device: String
    let sender: String
    let kind: String
    let object: String
    let id: String
    let sequence: Int
}

final class MailboxSync {
    private let store: LibraryStore
    private let engine: SyncEngine
    private var db: Database { store.database }
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(store: LibraryStore) {
        self.store = store
        engine = SyncEngine(store: store)
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    }

    private func root(_ channel: SyncChannel) -> URL {
        let base = URL(fileURLWithPath: channel.path, isDirectory: true).appendingPathComponent("PromptShelfSync")
        return channel.epoch.isEmpty ? base.appendingPathComponent("v3") : base.appendingPathComponent("epochs/\(channel.epoch)/v3")
    }

    func folderStatus(_ channel: SyncChannel) -> SyncFolderStatus {
        let manifest = root(channel).appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifest),
              let value = try? decoder.decode([String: String].self, from: data),
              value["version"] == "3", value["channel"] == channel.id else { return .red }
        return FileManager.default.isWritableFile(atPath: manifest.deletingLastPathComponent().path) ? .green : .yellow
    }

    private func slot(_ channel: SyncChannel, device: String, kind: String, object: String) -> URL {
        root(channel).appendingPathComponent("pending/\(device)/\(kind)/\(object).json")
    }

    private func receiptPath(_ channel: SyncChannel, receiver: String, sender: String, kind: String, object: String) -> URL {
        root(channel).appendingPathComponent("receipts/\(receiver)/\(sender)/\(kind)/\(object).json")
    }

    private func hash(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    func ensureManifest(_ channel: SyncChannel) throws {
        let manifest = root(channel).appendingPathComponent("manifest.json")
        if FileManager.default.fileExists(atPath: manifest.path) {
            let value = try decoder.decode([String: String].self, from: Data(contentsOf: manifest))
            guard value["version"] == "3", value["channel"] == channel.id else {
                throw StoreError.invalidInput("新版同步目录标识不匹配")
            }
        } else {
            try write(encoder.encode(["version": "3", "channel": channel.id]), to: manifest)
        }
    }

    private func ref(_ kind: String, _ id: Int?) throws -> String {
        guard let id else { return "" }
        return try engine.objectID(kind: kind, localID: id)
    }

    private func export(_ kind: String, _ object: String) throws -> MailboxState {
        let fields = try engine.current(kind: kind, object: object)
        var value = MailboxState(fields: fields)
        guard kind == "prompt", fields != nil, let promptID = try engine.localID(kind: "prompt", object: object) else { return value }

        let revisions = try db.query("SELECT id,number,title,body,tags,created_at,parent_id,branch_id,version_name,note,summary,details,placeholder_styles,archived,locked,merged_from_id,pending FROM revisions WHERE prompt_id = ?", [String(promptID)]) { r in
            (r.int(0), r.int(1), r.text(2), r.text(3), r.text(4), r.double(5), r.optionalInt(6), r.optionalInt(7),
             r.text(8), r.text(9), r.text(10), r.text(11), r.text(12), r.int(13), r.int(14), r.optionalInt(15), r.int(16))
        }
        for r in revisions {
            value.revisions[try ref("revision", r.0)] = ["number": String(r.1), "title": r.2, "body": r.3,
                "tags": r.4, "created": String(r.5), "parent": try ref("revision", r.6), "branch": try ref("branch", r.7),
                "versionName": r.8, "note": r.9, "summary": r.10, "details": r.11, "styles": r.12,
                "archived": String(r.13), "locked": String(r.14), "mergedFrom": try ref("revision", r.15), "pending": String(r.16)]
        }
        let branches = try db.query("SELECT id,name,tip_id,origin_id FROM branches WHERE prompt_id = ?", [String(promptID)]) {
            ($0.int(0), $0.text(1), $0.optionalInt(2), $0.optionalInt(3))
        }
        for b in branches {
            value.branches[try ref("branch", b.0)] = ["name": b.1, "tip": try ref("revision", b.2), "origin": try ref("revision", b.3)]
        }
        let folds = try db.query("SELECT id,branch_id,first_id,last_id,count FROM fold_groups WHERE prompt_id = ?", [String(promptID)]) {
            ($0.int(0), $0.int(1), $0.int(2), $0.int(3), $0.int(4))
        }
        for f in folds {
            value.folds[try ref("fold", f.0)] = ["branch": try ref("branch", f.1), "first": try ref("revision", f.2),
                                                       "last": try ref("revision", f.3), "count": String(f.4)]
        }
        if let current = try db.query("SELECT branch_id,base_revision_id,next_number FROM prompts WHERE id = ?", [String(promptID)], map: {
            ($0.optionalInt(0), $0.optionalInt(1), $0.int(2))
        }).first {
            value.current = ["branch": try ref("branch", current.0), "base": try ref("revision", current.1), "next": String(current.2)]
        }
        return value
    }

    private func stateBytes(_ value: MailboxState) throws -> Data { try encoder.encode(value) }

    private func validID(_ value: String) -> Bool { UUID(uuidString: value) != nil }

    private func read(_ url: URL, channel: SyncChannel, device: String, kind: String, object: String) throws -> (MailboxEnvelope, MailboxState) {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 64 << 20 else { throw StoreError.invalidInput("同步快照超过 64 MB") }
        let envelope = try decoder.decode(MailboxEnvelope.self, from: Data(contentsOf: url))
        guard envelope.version == 3, envelope.channel == channel.id, envelope.device == device,
              envelope.kind == kind, envelope.object == object, validID(envelope.id), envelope.sequence > 0,
              hash(envelope.data) == envelope.hash else {
            throw StoreError.invalidInput("同步快照的协议、身份或校验值无效")
        }
        return (envelope, try decoder.decode(MailboxState.self, from: envelope.data))
    }

    private func data(_ envelope: MailboxEnvelope) throws -> Data { try encoder.encode(envelope) }

    private func currentHead(_ channel: SyncChannel, _ kind: String, _ object: String) throws -> (String, String) {
        try db.query("SELECT head_id,local_hash FROM sync_mailbox_state WHERE channel_id = ? AND kind = ? AND object_id = ?",
                     [channel.id, kind, object]) { ($0.text(0), $0.text(1)) }.first ?? ("", "")
    }

    private func outbox(_ channel: SyncChannel, _ kind: String, _ object: String) throws -> MailboxEnvelope? {
        guard let payload = try db.query("SELECT payload FROM sync_mailbox_outbox WHERE channel_id = ? AND kind = ? AND object_id = ?",
                                         [channel.id, kind, object], map: { $0.text(0) }).first else { return nil }
        return try decoder.decode(MailboxEnvelope.self, from: Data(payload.utf8))
    }

    private func bind(_ kind: String, _ object: String) throws -> Int {
        guard validID(object) else { throw StoreError.invalidInput("同步对象编号无效") }
        if let id = try engine.localID(kind: kind, object: object) { return id }
        let id = try db.nextSyncSafeID(kind)
        try db.execute("INSERT INTO sync_objects(kind,local_id,object_id) VALUES (?,?,?)", [kind, String(id), object])
        return id
    }

    private func id(_ kind: String, _ object: String?) throws -> String? {
        guard let object, !object.isEmpty else { return nil }
        guard let id = try engine.localID(kind: kind, object: object) else {
            throw StoreError.invalidInput("同步快照引用了不存在的\(kind)对象")
        }
        return String(id)
    }

    private func validate(_ state: MailboxState) throws {
        func has(_ values: [String: [String: String]], _ key: String?) -> Bool {
            guard let key, !key.isEmpty else { return true }
            return values[key] != nil
        }
        for revision in state.revisions.values {
            guard has(state.revisions, revision["parent"]), has(state.revisions, revision["mergedFrom"]),
                  has(state.branches, revision["branch"]) else {
                throw StoreError.invalidInput("同步快照引用了不存在的版本或分支")
            }
        }
        for branch in state.branches.values {
            guard has(state.revisions, branch["tip"]), has(state.revisions, branch["origin"]) else {
                throw StoreError.invalidInput("同步快照的分支指向不存在的版本")
            }
        }
        for fold in state.folds.values {
            guard has(state.branches, fold["branch"]), has(state.revisions, fold["first"]), has(state.revisions, fold["last"]) else {
                throw StoreError.invalidInput("同步快照的折叠组引用无效")
            }
        }
        guard has(state.branches, state.current["branch"]), has(state.revisions, state.current["base"]) else {
            throw StoreError.invalidInput("同步快照的工作位置引用无效")
        }
    }

    private func replaceGraph(promptID: Int, state: MailboxState) throws {
        try validate(state)
        try db.execute("DELETE FROM fold_groups WHERE prompt_id = ?", [String(promptID)])
        try db.execute("UPDATE prompts SET branch_id = NULL, base_revision_id = NULL WHERE id = ?", [String(promptID)])
        try db.execute("DELETE FROM revisions WHERE prompt_id = ?", [String(promptID)])
        try db.execute("DELETE FROM branches WHERE prompt_id = ?", [String(promptID)])

        for object in state.branches.keys.sorted() {
            let branch = state.branches[object]!
            guard let name = branch["name"], !name.isEmpty else { throw StoreError.invalidInput("同步分支名称为空") }
            let localID = try bind("branch", object)
            try db.execute("INSERT INTO branches(id,prompt_id,name) VALUES (?,?,?)", [String(localID), String(promptID), name])
        }
        for object in state.revisions.keys.sorted() {
            let revision = state.revisions[object]!
            let localID = try bind("revision", object)
            guard Int(revision["number"] ?? "") != nil, Double(revision["created"] ?? "") != nil,
                  Int(revision["archived"] ?? "") != nil, Int(revision["locked"] ?? "") != nil,
                  Int(revision["pending"] ?? "") != nil else { throw StoreError.invalidInput("同步版本数据无效") }
            try db.execute("INSERT INTO revisions(id,prompt_id,number,title,body,tags,created_at,version_name,note,summary,details,placeholder_styles,archived,locked,pending) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                           [String(localID), String(promptID), revision["number"], revision["title"], revision["body"], revision["tags"],
                            revision["created"], revision["versionName"], revision["note"], revision["summary"], revision["details"],
                            revision["styles"], revision["archived"], revision["locked"], revision["pending"]])
        }
        for object in state.revisions.keys.sorted() {
            let revision = state.revisions[object]!
            try db.execute("UPDATE revisions SET parent_id = ?, branch_id = ?, merged_from_id = ? WHERE id = ?",
                           [try id("revision", revision["parent"]), try id("branch", revision["branch"]),
                            try id("revision", revision["mergedFrom"]), try id("revision", object)])
        }
        for object in state.branches.keys.sorted() {
            let branch = state.branches[object]!
            try db.execute("UPDATE branches SET tip_id = ?, origin_id = ? WHERE id = ?",
                           [try id("revision", branch["tip"]), try id("revision", branch["origin"]), try id("branch", object)])
        }
        for object in state.folds.keys.sorted() {
            let fold = state.folds[object]!
            let localID = try bind("fold", object)
            guard Int(fold["count"] ?? "") != nil else { throw StoreError.invalidInput("同步折叠组数量无效") }
            try db.execute("INSERT INTO fold_groups(id,prompt_id,branch_id,first_id,last_id,count) VALUES (?,?,?,?,?,?)",
                           [String(localID), String(promptID), try id("branch", fold["branch"]),
                            try id("revision", fold["first"]), try id("revision", fold["last"]), fold["count"]])
        }
        guard Int(state.current["next"] ?? "") != nil else { throw StoreError.invalidInput("同步版本编号无效") }
        try db.execute("UPDATE prompts SET branch_id = ?, base_revision_id = ?, next_number = MAX(?, (SELECT COALESCE(MAX(number),0)+1 FROM revisions WHERE prompt_id = ?)) WHERE id = ?",
                       [try id("branch", state.current["branch"]), try id("revision", state.current["base"]),
                        state.current["next"], String(promptID), String(promptID)])
    }

    private func applyTx(channel: SyncChannel, envelope: MailboxEnvelope, state: MailboxState) throws {
        guard envelope.kind == "folder" || envelope.kind == "prompt" else { throw StoreError.invalidInput("同步对象类型无效") }
        if envelope.kind == "prompt", state.fields != nil { try validate(state) }
        if let fields = state.fields {
            let refs = envelope.kind == "prompt" ? [fields["folder"], fields["trashFolder"]] : [fields["parent"], fields["trashRoot"]]
            for folder in refs.compactMap({ $0 }) where !folder.isEmpty {
                guard let folderID = try engine.localID(kind: "folder", object: folder),
                      try db.query("SELECT 1 FROM folders WHERE id = ?", [String(folderID)], map: { $0.int(0) }).first != nil else {
                    throw StoreError.invalidInput("等待引用的文件夹或版本对象")
                }
            }
        }
        try engine.write(kind: envelope.kind, object: envelope.object, value: state.fields)
        if envelope.kind == "prompt", state.fields != nil {
            guard let promptID = try engine.localID(kind: "prompt", object: envelope.object) else {
                throw StoreError.invalidInput("同步提示词编号丢失")
            }
            try replaceGraph(promptID: promptID, state: state)
        }
        let actual = try export(envelope.kind, envelope.object)
        guard actual == state else { throw StoreError.invalidInput("同步快照应用后内容不一致，已回滚") }
        try db.execute("INSERT OR REPLACE INTO sync_mailbox_state(channel_id,kind,object_id,head_id,local_hash) VALUES (?,?,?,?,?)",
                       [channel.id, envelope.kind, envelope.object, envelope.id, hash(try stateBytes(actual))])
        try db.execute("INSERT OR REPLACE INTO sync_mailbox_seen(channel_id,device_id,kind,object_id,sequence,snapshot_id) VALUES (?,?,?,?,?,?)",
                       [channel.id, envelope.device, envelope.kind, envelope.object, String(envelope.sequence), envelope.id])
        try db.execute("DELETE FROM sync_mailbox_outbox WHERE channel_id = ? AND kind = ? AND object_id = ?", [channel.id, envelope.kind, envelope.object])
        try db.execute("DELETE FROM sync_mailbox_conflict WHERE channel_id = ? AND kind = ? AND object_id = ?", [channel.id, envelope.kind, envelope.object])
    }

    private func nextSequenceTx(_ channel: SyncChannel, _ kind: String, _ object: String) throws -> Int {
        let current = try db.query("SELECT sequence FROM sync_mailbox_counter WHERE channel_id = ? AND kind = ? AND object_id = ?",
                                   [channel.id, kind, object]) { $0.int(0) }.first ?? 0
        let next = current + 1
        try db.execute("INSERT OR REPLACE INTO sync_mailbox_counter(channel_id,kind,object_id,sequence) VALUES (?,?,?,?)",
                       [channel.id, kind, object, String(next)])
        return next
    }

    private func queueTx(channel: SyncChannel, device: String, kind: String, object: String,
                         base: String, resolves: [String], data: Data) throws -> MailboxEnvelope {
        let sequence = try nextSequenceTx(channel, kind, object)
        let envelope = MailboxEnvelope(version: 3, channel: channel.id, device: device,
                                       deviceName: Host.current().localizedName ?? ProcessInfo.processInfo.hostName,
                                       kind: kind, object: object,
                                       id: UUID().uuidString.lowercased(), sequence: sequence, base: base,
                                       resolves: resolves, savedAt: Int64(Date().timeIntervalSince1970 * 1000),
                                       hash: hash(data), data: data)
        try db.execute("INSERT OR REPLACE INTO sync_mailbox_outbox(channel_id,kind,object_id,snapshot_id,sequence,payload) VALUES (?,?,?,?,?,?)",
                       [channel.id, kind, object, envelope.id, String(sequence), String(decoding: try self.data(envelope), as: UTF8.self)])
        try db.execute("INSERT OR REPLACE INTO sync_mailbox_state(channel_id,kind,object_id,head_id,local_hash) VALUES (?,?,?,COALESCE((SELECT head_id FROM sync_mailbox_state WHERE channel_id = ? AND kind = ? AND object_id = ?),''),?)",
                       [channel.id, kind, object, channel.id, kind, object, hash(data)])
        return envelope
    }

    private func queueChanges(channel: SyncChannel, device: String) throws -> Int {
        var count = 0
        for kind in ["folder", "prompt"] {
            for object in try engine.allObjects(kind: kind) {
                let state = try export(kind, object)
                let data = try stateBytes(state)
                let currentHash = hash(data)
                let stored = try db.query("SELECT head_id,local_hash FROM sync_mailbox_state WHERE channel_id = ? AND kind = ? AND object_id = ?",
                                          [channel.id, kind, object]) { ($0.text(0), $0.text(1)) }.first
                if state.fields == nil && stored == nil { continue }
                if currentHash == stored?.1 { continue }
                let previous = try outbox(channel, kind, object)
                try db.transaction {
                    _ = try queueTx(channel: channel, device: device, kind: kind, object: object,
                                    base: stored?.0 ?? "", resolves: previous?.resolves ?? [], data: data)
                }
                count += 1
            }
        }
        return count
    }

    private func flush(channel: SyncChannel, device: String) throws -> Int {
        let rows = try db.query("SELECT kind,object_id,payload FROM sync_mailbox_outbox WHERE channel_id = ? ORDER BY kind,object_id", [channel.id]) {
            ($0.text(0), $0.text(1), $0.text(2))
        }
        var count = 0
        for (kind, object, payload) in rows {
            let url = slot(channel, device: device, kind: kind, object: object)
            let bytes = Data(payload.utf8)
            if (try? Data(contentsOf: url)) == bytes { continue }
            try write(bytes, to: url)
            count += 1
        }
        return count
    }

    private func recordIssue(channel: SyncChannel, kind: String, object: String,
                             payload: String, status: String, reason: String) throws {
        try db.execute("INSERT OR REPLACE INTO sync_mailbox_conflict(channel_id,kind,object_id,payload,status,reason) VALUES (?,?,?,?,?,?)",
                       [channel.id, kind, object, payload, status, reason])
    }

    private func writeReceipt(channel: SyncChannel, receiver: String, sender: String, envelope: MailboxEnvelope) throws {
        let receipt = MailboxReceipt(version: 3, channel: channel.id, device: receiver, sender: sender, kind: envelope.kind,
                                     object: envelope.object, id: envelope.id, sequence: envelope.sequence)
        let bytes = try encoder.encode(receipt)
        let url = receiptPath(channel, receiver: receiver, sender: sender, kind: envelope.kind, object: envelope.object)
        if (try? Data(contentsOf: url)) == bytes { return }
        try write(bytes, to: url)
    }

    private func seen(channel: SyncChannel, envelope: MailboxEnvelope) throws -> (Int, String) {
        try db.query("SELECT sequence,snapshot_id FROM sync_mailbox_seen WHERE channel_id = ? AND device_id = ? AND kind = ? AND object_id = ?",
                     [channel.id, envelope.device, envelope.kind, envelope.object]) { ($0.int(0), $0.text(1)) }.first ?? (0, "")
    }

    private func children(_ url: URL) throws -> [URL] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
    }

    private func receive(channel: SyncChannel, device: String) throws -> Int {
        var count = 0
        for sender in try children(root(channel).appendingPathComponent("pending")) where sender.lastPathComponent != device {
            guard try sender.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { continue }
            for kind in ["folder", "prompt"] {
                for file in try children(sender.appendingPathComponent(kind)) where file.pathExtension == "json" {
                    let object = file.deletingPathExtension().lastPathComponent
                    guard validID(sender.lastPathComponent), validID(object) else {
                        try recordIssue(channel: channel, kind: kind, object: object, payload: "", status: "error",
                                        reason: "同步文件的对象或设备编号无效")
                        continue
                    }
                    let envelope: MailboxEnvelope
                    let remote: MailboxState
                    do {
                        (envelope, remote) = try read(file, channel: channel, device: sender.lastPathComponent, kind: kind, object: object)
                    } catch {
                        try recordIssue(channel: channel, kind: kind, object: object, payload: "", status: "error", reason: error.localizedDescription)
                        continue
                    }
                    let (seenSequence, seenID) = try seen(channel: channel, envelope: envelope)
                    if envelope.sequence <= seenSequence {
                        if envelope.sequence == seenSequence && envelope.id == seenID {
                            try writeReceipt(channel: channel, receiver: device, sender: sender.lastPathComponent, envelope: envelope)
                        } else if envelope.sequence == seenSequence {
                            try recordIssue(channel: channel, kind: kind, object: object, payload: "", status: "error",
                                            reason: "同一代数出现不同的快照编号")
                        }
                        continue
                    }
                    let pending = try outbox(channel, kind, object)
                    if let pending, !envelope.resolves.contains(pending.id), try export(kind, object) != remote {
                        try recordIssue(channel: channel, kind: kind, object: object,
                                        payload: String(decoding: try data(envelope), as: UTF8.self), status: "conflict",
                                        reason: "两台设备都修改了此项目，请选择一份完整状态")
                        continue
                    }
                    do {
                        try db.transaction { try applyTx(channel: channel, envelope: envelope, state: remote) }
                    } catch {
                        let waiting = error.localizedDescription.contains("等待引用的文件夹")
                        try recordIssue(channel: channel, kind: kind, object: object,
                                        payload: waiting ? String(decoding: try data(envelope), as: UTF8.self) : "",
                                        status: waiting ? "waiting" : "error", reason: error.localizedDescription)
                        continue
                    }
                    try writeReceipt(channel: channel, receiver: device, sender: sender.lastPathComponent, envelope: envelope)
                    count += 1
                }
            }
        }
        return count
    }

    private func receiveReceipts(channel: SyncChannel, device: String) throws {
        for receiver in try children(root(channel).appendingPathComponent("receipts")) where receiver.lastPathComponent != device {
            let senderRoot = receiver.appendingPathComponent(device)
            for kind in ["folder", "prompt"] {
                for file in try children(senderRoot.appendingPathComponent(kind)) where file.pathExtension == "json" {
                    let object = file.deletingPathExtension().lastPathComponent
                    guard let receipt = try? decoder.decode(MailboxReceipt.self, from: Data(contentsOf: file)),
                          receipt.version == 3, receipt.channel == channel.id, receipt.device == receiver.lastPathComponent,
                          receipt.sender == device, receipt.kind == kind, receipt.object == object,
                          let pending = try outbox(channel, kind, object),
                          pending.id == receipt.id, pending.sequence == receipt.sequence else { continue }
                    try db.transaction {
                        try db.execute("UPDATE sync_mailbox_state SET head_id = ? WHERE channel_id = ? AND kind = ? AND object_id = ?",
                                       [pending.id, channel.id, kind, object])
                        try db.execute("DELETE FROM sync_mailbox_outbox WHERE channel_id = ? AND kind = ? AND object_id = ? AND snapshot_id = ?",
                                       [channel.id, kind, object, pending.id])
                    }
                    let outgoing = slot(channel, device: device, kind: kind, object: object)
                    if let (existing, _) = try? read(outgoing, channel: channel, device: device, kind: kind, object: object), existing.id == pending.id {
                        try FileManager.default.removeItem(at: outgoing)
                    }
                }
            }
        }
    }

    private func cleanup(channel: SyncChannel, device: String) throws {
        for kind in ["folder", "prompt"] {
            for file in try children(root(channel).appendingPathComponent("pending/\(device)/\(kind)")) where file.pathExtension == "json" {
                let object = file.deletingPathExtension().lastPathComponent
                if try outbox(channel, kind, object) == nil { try FileManager.default.removeItem(at: file) }
            }
        }
        for sender in try children(root(channel).appendingPathComponent("receipts/\(device)")) {
            for kind in ["folder", "prompt"] {
                for file in try children(sender.appendingPathComponent(kind)) where file.pathExtension == "json" {
                    let object = file.deletingPathExtension().lastPathComponent
                    if !FileManager.default.fileExists(atPath: slot(channel, device: sender.lastPathComponent, kind: kind, object: object).path) {
                        try FileManager.default.removeItem(at: file)
                    }
                }
            }
        }
    }

    func scan() throws -> (sent: Int, received: Int) {
        guard let channel = try engine.activeChannel() else {
            throw StoreError.invalidInput("请先选择同步目录")
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: channel.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw StoreError.invalidInput("同步文件夹不可访问")
        }
        if try FullSnapshotSync(store: store).pending() != nil { return (0, 0) }
        try ensureManifest(channel)
        let device = try engine.deviceID()
        let sent = try queueChanges(channel: channel, device: device)
        _ = try flush(channel: channel, device: device)
        try db.execute("DELETE FROM sync_mailbox_conflict WHERE channel_id = ?", [channel.id])
        let received = try receive(channel: channel, device: device)
        try receiveReceipts(channel: channel, device: device)
        try cleanup(channel: channel, device: device)
        if received > 0 { try store.reload() }
        return (sent, received)
    }

    func incoming() throws -> [SyncIncoming] {
        guard let channel = try engine.activeChannel() else { return [] }
        let rows = try db.query("SELECT kind,object_id,payload,status,reason FROM sync_mailbox_conflict WHERE channel_id = ? ORDER BY kind,object_id", [channel.id]) {
            ($0.text(0), $0.text(1), $0.text(2), $0.text(3), $0.text(4))
        }
        return try rows.map { row in
            let local = try export(row.0, row.1)
            var remote: MailboxState?
            var envelope: MailboxEnvelope?
            if !row.2.isEmpty {
                envelope = try decoder.decode(MailboxEnvelope.self, from: Data(row.2.utf8))
                remote = try decoder.decode(MailboxState.self, from: envelope!.data)
            }
            var item = SyncIncoming(id: "mailbox:\(row.0):\(row.1)", kind: row.0, object: row.1,
                                    base: nil, remote: remote?.fields, local: local.fields,
                                    conflicts: row.3 == "conflict" ? ["snapshot"] : [], status: row.3, reason: row.4)
            item.device = envelope?.device ?? ""
            item.deviceName = envelope?.deviceName ?? ""
            item.savedAt = envelope?.savedAt ?? 0
            item.localVersions = local.revisions.count
            item.remoteVersions = remote?.revisions.count ?? 0
            item.localRevisionPreview = preview(local)
            item.remoteRevisionPreview = remote.map(preview) ?? ""
            return item
        }
    }

    private func preview(_ state: MailboxState) -> String {
        var lines: [(Int, String, String)] = []
        for (id, node) in state.revisions {
            let number = Int(node["number"] ?? "") ?? 0
            let branch = state.branches[node["branch"] ?? ""]?["name"] ?? ""
            let name = node["versionName"] ?? ""
            let title = node["title"] ?? ""
            let body = node["body"] ?? ""
            lines.append((number, id, "v\(number) · \(branch) · \(name) · \(title)\n\(body)"))
        }
        lines.sort { a, b in a.0 == b.0 ? a.1 < b.1 : a.0 < b.0 }
        return lines.map { $0.2 }.joined(separator: "\n\n")
    }

    func resolve(_ eventID: String, chooseRemote: Bool) throws {
        let parts = eventID.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[0] == "mailbox", ["folder", "prompt"].contains(parts[1]),
              let channel = try engine.activeChannel() else { throw StoreError.invalidInput("待处理项目编号无效") }
        let kind = parts[1], object = parts[2]
        guard let row = try db.query("SELECT payload,status FROM sync_mailbox_conflict WHERE channel_id = ? AND kind = ? AND object_id = ?",
                                     [channel.id, kind, object], map: { ($0.text(0), $0.text(1)) }).first,
              row.1 == "conflict" else { throw StoreError.invalidInput("此项目尚不需要选择版本") }
        let remote = try decoder.decode(MailboxEnvelope.self, from: Data(row.0.utf8))
        let remoteState = try decoder.decode(MailboxState.self, from: remote.data)
        let localState = try export(kind, object)
        let pending = try outbox(channel, kind, object)
        let resolves = [remote.id] + (pending.map { [$0.id] } ?? [])
        let device = try engine.deviceID()
        let chosen = chooseRemote ? remoteState : localState
        try db.transaction {
            if chooseRemote {
                try applyTx(channel: channel, envelope: remote, state: remoteState)
            } else {
                try db.execute("INSERT OR REPLACE INTO sync_mailbox_seen(channel_id,device_id,kind,object_id,sequence,snapshot_id) VALUES (?,?,?,?,?,?)",
                               [channel.id, remote.device, kind, object, String(remote.sequence), remote.id])
                try db.execute("DELETE FROM sync_mailbox_conflict WHERE channel_id = ? AND kind = ? AND object_id = ?", [channel.id, kind, object])
            }
            _ = try queueTx(channel: channel, device: device, kind: kind, object: object, base: remote.id,
                            resolves: resolves, data: stateBytes(chosen))
        }
        _ = try flush(channel: channel, device: device)
        try writeReceipt(channel: channel, receiver: device, sender: remote.device, envelope: remote)
        try store.reload()
    }
}
