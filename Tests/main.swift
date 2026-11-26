import Foundation
import SQLite3

func check(_ value: @autoclosure () -> Bool, _ message: String) { if !value() { fatalError(message) } }
let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PromptShelfTests-\(UUID())")
defer { try? FileManager.default.removeItem(at: dir) }
let url = dir.appendingPathComponent("prompts.sqlite")
let store = try PromptStore(databaseURL: url)
let id = try store.createDraftPrompt(folderID: nil)
try store.loadRevisions(for: id)
try store.saveDraft(promptID: id, title: "标题", body: "草稿 A", tags: "科研")
try store.saveDraft(promptID: id, title: "标题", body: "草稿 B", tags: "科研")
check(store.revisions.isEmpty, "draft saves must not create commits")
let root = try store.commit(promptID: id, versionName: "v1", note: "初稿")
check(store.revisions.first?.body == "草稿 B" && store.revisions.first?.note == "初稿", "commit snapshot and note")
try store.saveDraft(promptID: id, title: "标题", body: "第二稿", tags: "科研")
let second = try store.commit(promptID: id, versionName: "v2", summary: "第二步", details: "1、调整结构\n2、增加限制")
check(store.revisions.first?.summary == "第二步" && store.revisions.first?.details.contains("2、增加限制") == true, "brief and detailed notes")
try store.saveDraft(promptID: id, title: "标题", body: "第三稿", tags: "科研")
let third = try store.commit(promptID: id, versionName: "v3", note: "第三步")
check(store.revisions.first?.parentID == second && store.revisions.last?.id == root, "linear history")
for n in 1...10 {
    _ = try store.newBranch(promptID: id, from: second, name: "实验 \(n)")
    try store.saveDraft(promptID: id, title: "标题", body: "方案 \(n)", tags: "科研")
    _ = try store.commit(promptID: id, versionName: "实验 \(n)", note: "分支")
}
check(store.branches.count == 11 && store.revisions.filter { $0.parentID == second }.count == 11, "ten independent branches")
try store.checkout(promptID: id, revisionID: second)
check(store.prompts.first?.body == "第二稿" && store.revisions.contains { $0.id == third }, "checkout preserves later history")
try store.saveDraft(promptID: id, title: "标题", body: "回退后的路线", tags: "科研")
let fork = try store.commit(promptID: id, versionName: "回退实验", note: "自动分支")
check(store.branches.count == 12 && store.revisions.first(where: { $0.id == fork })?.parentID == second, "automatic fork")
try store.checkout(promptID: id, revisionID: third)
for n in 4...7 {
    try store.saveDraft(promptID: id, title: "标题", body: "主线 \(n)", tags: "科研")
    _ = try store.commit(promptID: id, versionName: "v\(n)", note: "步骤")
}
let main = store.revisions.filter { $0.branchID == store.branches[0].id }.sorted { $0.number < $1.number }
check(store.foldEligibility(promptID: id, ids: [main[2].id, main[3].id]) == nil, "valid fold selection")
check(store.foldEligibility(promptID: id, ids: [main[2].id, main[4].id]) != nil, "noncontiguous selection rejected")
check(store.foldEligibility(promptID: id, ids: [root, second]) != nil, "root and fork rejected")
check(store.foldGroups.isEmpty, "read-only fold check")
try store.fold(promptID: id, ids: [main[2].id, main[3].id])
check(store.foldGroups.count == 1 && store.foldGroups[0].count == 2, "fold")
check(store.foldEligibility(promptID: id, ids: [main[2].id, main[3].id]) != nil, "overlapping group rejected")
try store.unfold(store.foldGroups[0].id, promptID: id)
try store.archive(main[3].id, promptID: id)
check(store.revisions.first(where: { $0.id == main[3].id })?.archived == true, "gray node")
try store.unarchive(main[3].id, promptID: id)
do { try store.archive(root, promptID: id); fatalError("root must be protected") } catch StoreError.invalidInput { }
let reopened = try PromptStore(databaseURL: url)
try reopened.loadRevisions(for: id)
check(reopened.branches.count == 12 && reopened.prompts.first?.body == "主线 7", "persistence")
check(reopened.revisions.first(where: { $0.id == second })?.details.contains("调整结构") == true, "detailed note persists")

var board = WorkbenchState()
board.add(); board.add(); board.add()
let moduleIDs = board.modules.map(\.id)
let demo = store.prompts.first { $0.id == id }!
check(board.fill(moduleIDs[0], from: demo), "fill empty module")
check(!board.fill(moduleIDs[0], from: demo), "filled module cannot be overwritten")
board.edit(moduleIDs[0], body: "你好【网址】", styles: [PlaceholderStyle(location: 2, length: 4, color: "#5DADE2")])
board.edit(moduleIDs[1], body: "😀第二块", styles: [])
board.edit(moduleIDs[2], body: "第三块", styles: [])
check(board.move(moduleIDs[2], before: nil, groupWith: moduleIDs[0], after: false), "group before")
check(board.entries.first?.grouped == true && board.modules.map(\.id) == [moduleIDs[2], moduleIDs[0], moduleIDs[1]], "group order")
let firstGroup = board.entries[0].id
check(board.move(moduleIDs[1], before: nil, groupWith: moduleIDs[0], after: true), "group after")
check(board.entries.count == 1 && board.modules.map(\.id) == [moduleIDs[2], moduleIDs[0], moduleIDs[1]], "one level group")
check(!board.move(moduleIDs[0], before: nil, groupWith: moduleIDs[0]), "self drop ignored")
check(board.move(moduleIDs[2], before: nil), "drag member out")
check(board.entries.count == 2 && board.modules.map(\.id) == [moduleIDs[0], moduleIDs[1], moduleIDs[2]], "member move")
check(board.move(firstGroup, before: nil, groupWith: moduleIDs[2], after: true), "group flattening")
check(board.entries.count == 1 && board.entries[0].modules.count == 3, "no nested groups")
let combined = board.combined()
check(combined.body == "第三块\n\n你好【网址】\n\n😀第二块", "combined content")
check(combined.styles.first?.location == 7, "placeholder UTF16 offset")
try store.saveWorkbench(board)
let savedBoard = try PromptStore(databaseURL: url).loadWorkbench()
check(savedBoard == board, "workbench survives reopen")
let savedID = try store.saveWorkbenchAsPrompt(board, title: "组合", tags: "测试", folderID: nil)
check(store.prompts.first(where: { $0.id == savedID })?.body == combined.body &&
      store.prompts.first(where: { $0.id == savedID })?.placeholderStyles == combined.styles &&
      store.prompts.first(where: { $0.id == savedID })?.version == 0, "save as independent draft")
let promptCount = store.prompts.count
try store.execute("CREATE TEMP TRIGGER fail_workbench_branch BEFORE INSERT ON branches WHEN NEW.name = 'main' BEGIN SELECT RAISE(FAIL, 'forced failure'); END")
do { _ = try store.saveWorkbenchAsPrompt(board, title: "失败草稿", tags: "", folderID: nil); fatalError("save should fail") }
catch StoreError.sqlite { }
try store.reload()
check(store.prompts.count == promptCount, "save as rollback")
try store.execute("DROP TRIGGER fail_workbench_branch")

let tokenID = try store.createDraftPrompt(folderID: nil)
let token = "访问【网页网址】"
let style = PlaceholderStyle(location: 2, length: 6, color: "#5DADE2")
try store.loadRevisions(for: tokenID)
try store.saveDraft(promptID: tokenID, title: "占位符", body: token, tags: "测试", styles: [style])
let tokenRoot = try store.commit(promptID: tokenID, versionName: "", note: "")
check(store.revisions.first?.placeholderStyles == [style], "placeholder style in commit")
try store.saveDraft(promptID: tokenID, title: "占位符", body: "临时修改", tags: "测试")
try store.checkout(promptID: tokenID, revisionID: tokenRoot)
check(store.prompts.first(where: { $0.id == tokenID })?.body == token &&
      store.prompts.first(where: { $0.id == tokenID })?.placeholderStyles == [style], "placeholder style restored")
try store.saveDraft(promptID: tokenID, title: "占位符", body: token, tags: "测试",
                    styles: [PlaceholderStyle(location: 2, length: 6, color: "#E87686")])
let tokenSecond = try store.commit(promptID: tokenID, versionName: "", note: "改变占位符颜色")
check(store.revisions.first?.id == tokenSecond, "color-only change can be committed")
try store.removeVersion(promptID: tokenID, revisionID: tokenSecond)
check(store.revisions.first(where: { $0.id == tokenSecond })?.archived == true &&
      store.branches.first?.tipID == tokenRoot &&
      store.prompts.first(where: { $0.id == tokenID })?.baseID == tokenRoot, "remove tip and return to parent")
try store.unarchive(tokenSecond, promptID: tokenID)
check(store.branches.first?.tipID == tokenSecond, "restore removed tip")
try store.checkout(promptID: tokenID, revisionID: tokenSecond)
try store.saveDraft(promptID: tokenID, title: "占位符", body: "下一稿", tags: "测试")
let tokenThird = try store.commit(promptID: tokenID, versionName: "", note: "下一稿")
try store.removeVersion(promptID: tokenID, revisionID: tokenThird)
try store.removeVersion(promptID: tokenID, revisionID: tokenSecond)
try store.unarchive(tokenThird, promptID: tokenID)
check(store.branches.first?.tipID == tokenThird &&
      store.revisions.first(where: { $0.id == tokenSecond })?.archived == true, "restore tip past gray parent")
check(store.removeVersionEligibility(promptID: tokenID, revisionID: tokenRoot) != nil, "root is protected")
try store.trashPrompt(tokenID)
check(store.prompts.first(where: { $0.id == tokenID })?.deletedAt != nil, "trash prompt")
try store.restorePrompt(tokenID)
check(store.prompts.first(where: { $0.id == tokenID })?.deletedAt == nil, "restore prompt")
try store.trashPrompt(tokenID)
try store.loadRevisions(for: id)
try store.deletePrompt(tokenID)
check(!store.prompts.contains(where: { $0.id == tokenID }) && store.revisions.first?.promptID == id,
      "purge prompt without clearing another prompt's history")

let oldURL = dir.appendingPathComponent("old.sqlite")
var old: OpaquePointer?
check(sqlite3_open(oldURL.path, &old) == SQLITE_OK, "create old fixture")
let sql = """
CREATE TABLE folders (id INTEGER PRIMARY KEY, parent_id INTEGER, name TEXT NOT NULL);
CREATE TABLE prompts (id INTEGER PRIMARY KEY, folder_id INTEGER);
CREATE TABLE revisions (id INTEGER PRIMARY KEY, prompt_id INTEGER NOT NULL, number INTEGER NOT NULL, title TEXT NOT NULL, body TEXT NOT NULL, tags TEXT NOT NULL DEFAULT '', created_at REAL NOT NULL, UNIQUE(prompt_id, number));
INSERT INTO prompts(id) VALUES (1);
INSERT INTO revisions(prompt_id,number,title,body,tags,created_at) VALUES (1,1,'旧标题','旧内容','',1),(1,2,'旧标题','新内容','',2);
"""
check(sqlite3_exec(old, sql, nil, nil, nil) == SQLITE_OK, "old fixture")
sqlite3_close(old)
let migrated = try PromptStore(databaseURL: oldURL)
try migrated.loadRevisions(for: 1)
check(migrated.revisions.count == 2 && migrated.revisions[0].parentID == migrated.revisions[1].id, "migration history")
check(migrated.prompts.first?.body == "新内容" && migrated.branches.first?.name == "main", "migration draft and branch")
let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
check(files.contains { $0.hasPrefix("prompts.pre-v2-") }, "migration backup")
print("Versioning tests passed")
