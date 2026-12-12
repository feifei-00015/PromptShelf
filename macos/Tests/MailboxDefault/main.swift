import Foundation

func check(_ condition: Bool, _ message: String) {
    if !condition { fatalError(message) }
}

let root = FileManager.default.temporaryDirectory.appendingPathComponent("PromptShelfMailboxDefault-\(UUID().uuidString)", isDirectory: true)
defer { try? FileManager.default.removeItem(at: root) }
let shared = root.appendingPathComponent("shared", isDirectory: true)
try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
let a = try LibraryStore(databaseURL: root.appendingPathComponent("a.sqlite"))
let b = try LibraryStore(databaseURL: root.appendingPathComponent("b.sqlite"))
let engineA = SyncEngine(store: a)
let engineB = SyncEngine(store: b)
let channel = try engineA.configure(kind: "cloud", path: shared.path)
_ = try engineB.configure(kind: "cloud", path: shared.path)
check(engineA.folderStatus(channel) == .green, "v3 should be ready by default")
check(!FileManager.default.fileExists(atPath: shared.appendingPathComponent("PromptShelfSync/v1/manifest.json").path), "new setup must not write v1")
try a.database.execute("INSERT INTO sync_inbox(channel_id,event_id,kind,object_id,base_json,data_json,status,reason) VALUES (?, 'old-event', 'prompt', 'old-object', 'null', 'null', 'error', 'legacy failure')", [channel.id])
let id = try a.createDraftPrompt(folderID: nil, defaultTitle: "整份状态")
try a.saveDraft(promptID: id, title: "整份状态", body: "新正文", tags: "")
_ = try a.commit(promptID: id, versionName: "v1", note: "")
_ = try engineA.scanV2()
_ = try engineB.scanV2()
check(b.prompts.first?.body == "新正文", "remote whole prompt should apply")
check(try engineA.incomingV2().isEmpty, "legacy inbox should be hidden")
_ = try FullSnapshotSync(store: a).publish()
check(!FileManager.default.fileExists(atPath: shared.appendingPathComponent("PromptShelfSync/v2").path), "full snapshot must not write v2")
do {
    try engineA.apply("old-event")
    fatalError("legacy event was accepted")
} catch StoreError.invalidInput { }
print("Mailbox default test passed")
