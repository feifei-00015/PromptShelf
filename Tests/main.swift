import Foundation
import SQLite3

func check(_ value: @autoclosure () -> Bool, _ message: String) { if !value() { fatalError(message) } }

// MARK: - 纯规则：不触碰 SQLite，也不需要启动 SwiftUI

func makeRevision(_ id: Int, _ number: Int, parent: Int?, branch: Int, archived: Bool = false) -> Revision {
    Revision(id: id, promptID: 1, number: number, title: "t\(number)", body: "b\(number)", tags: "",
             createdAt: Date(timeIntervalSince1970: Double(number)), parentID: parent, branchID: branch,
             versionName: "", note: "", summary: "", details: "", archived: archived, placeholderStyles: [])
}

let mainBranch = PromptBranch(id: 1, promptID: 1, name: "main", tipID: 7, originID: nil)
let sideBranch = PromptBranch(id: 2, promptID: 1, name: "side", tipID: 6, originID: 2)
let graph = VersionGraph(
    promptID: 1, baseID: 7,
    revisions: [
        makeRevision(1, 1, parent: nil, branch: 1),
        makeRevision(2, 2, parent: 1, branch: 1),
        makeRevision(3, 3, parent: 2, branch: 1),
        makeRevision(4, 4, parent: 3, branch: 1),
        makeRevision(5, 5, parent: 4, branch: 1),
        makeRevision(6, 3, parent: 2, branch: 2),
        makeRevision(7, 6, parent: 5, branch: 1)
    ],
    branches: [mainBranch, sideBranch], foldGroups: [])

check(VersionRules.foldEligibility(in: graph, ids: []) == "至少框选两个连续版本", "fold needs two nodes")
check(VersionRules.foldEligibility(in: graph, ids: [3, 4]) == nil, "contiguous fold allowed")
check(VersionRules.foldEligibility(in: graph, ids: [3, 5]) == "所选版本必须连续", "gap rejected")
check(VersionRules.foldEligibility(in: graph, ids: [2, 3]) == "起点、分叉点、分支末端和工作起点不能折叠", "fork point rejected")
check(VersionRules.foldEligibility(in: graph, ids: [5, 7]) == "起点、分叉点、分支末端和工作起点不能折叠", "working base rejected")
check(VersionRules.foldEligibility(in: graph, ids: [3, 3]) == "不能重复选择版本", "duplicate selection rejected")

check(VersionRules.archiveEligibility(in: graph, revisionID: 3) == nil, "middle node archivable")
check(VersionRules.archiveEligibility(in: graph, revisionID: 1) == nil, "root can be gray")
check(VersionRules.archiveEligibility(in: graph, revisionID: 2) == "分叉点不能设为灰色节点", "fork origin protected from archive")
check(VersionRules.archiveEligibility(in: graph, revisionID: 6) == nil, "branch child can be gray")
check(VersionRules.archiveEligibility(in: graph, revisionID: 7) == nil, "tip can be gray")

check(VersionRules.removeEligibility(in: graph, revisionID: 4) == nil, "middle node removable")
check(VersionRules.removeEligibility(in: graph, revisionID: 1) == "首个版本不能移除", "root protected from removal")
check(VersionRules.removeEligibility(in: graph, revisionID: 2) == "分叉点不能移除", "fork protected from removal")

check(VersionRules.nextForkName(forkingAt: 2, existing: []) == "从 #2 分出 1", "first fork name")
check(VersionRules.nextForkName(forkingAt: 2, existing: ["从 #2 分出 1", "从 #2 分出 2"]) == "从 #2 分出 3", "increment fork name")
check(TagText.normalized(" 科研, ,写作 ,") == "科研, 写作", "tag normalization")

// MARK: - 占位符语法

let syntaxText = "访问【网页网址】与【Url（c1）】和【A(c12)】"
let syntaxTokens = PlaceholderSyntax.tokens(in: syntaxText)
check(syntaxTokens.count == 3, "识别三个占位符")
check(syntaxTokens[0].colorIndex == nil && syntaxTokens[0].suffixRange == nil, "普通占位符没有颜色序号")
check(syntaxTokens[1].colorIndex == 1 && syntaxTokens[1].suffixRange != nil, "全角 c1 后缀")
check((syntaxText as NSString).substring(with: syntaxTokens[1].suffixRange!) == "（c1）", "后缀范围不包含 ]")
check(syntaxTokens[2].colorIndex == 12, "半角 cN 后缀")
check(PlaceholderSyntax.tokens(in: "【】").isEmpty, "空占位符不识别")
let blockText = "【\n占位符预览\n占位符预览（c2）\n】"
let blockTokens = PlaceholderSyntax.tokens(in: blockText)
check(blockTokens.count == 1 && blockTokens[0].isBlock, "多行占位符按代码块处理")
check(blockTokens[0].colorIndex == 2, "多行占位符支持颜色序号")
check(PlaceholderSyntax.tokens(in: "【单行】")[0].isBlock == false, "单行占位符不是代码块")
check(PlaceholderPalette.defaults.count == 7, "默认七色")

// MARK: - 版本对照：规则切行与对齐

let compareOld = """
你是一名资深代码审查员。请审查我提供的代码，并给出改进建议。

背景：
我们是一个小团队，代码 review 的时间有限。希望你能优先指出会影响上线的严重问题，不要纠结格式。

如果代码超过 300 行，我会分段发给你；你可以先告诉我需要补哪些上下文。

审查重点：
1. 正确性：边界条件、空值、并发。
2. 安全性：输入校验、权限、敏感信息。
3. 可维护性：命名、重复代码、过长函数。

输出要求：
先用一段话总结整体风险，再按严重程度列出问题。每个问题说明位置、原因和修复建议。最后给一个总体评价。

注意：
- 不要重写整段代码，只给最小修改。
- 如果信息不足，先提问。
- 用中文回答。
"""

let compareNew = """
# 角色
你是一名资深代码审查员，服务于一个每两天发一次版的小团队。

# 目标
在有限时间内，优先发现会导致线上故障、数据泄漏或难以维护的问题；格式问题只在影响可读性时提出。

# 审查维度
- 正确性：边界条件、空值、并发与重试。
- 安全性：输入校验、权限边界、敏感信息泄漏。
- 可维护性：命名、重复逻辑、过长函数。

# 输出格式
先给出一句话结论（通过 / 有风险 / 阻塞上线），再用表格列出问题：

| 严重程度 | 位置 | 问题 | 证据 | 最小修复 |
|---|---|---|---|---|
| 阻塞 | ... | ... | ... | ... |

最后补充：
1. 本次没有覆盖到的风险；
2. 建议补充的测试。

# 约束
- 只给最小修改，不重写整段代码。
- 信息不足时先提问，不要猜测。
- 如果代码片段不完整，明确指出缺少什么。
- 用中文回答；代码、标识符保持原文。
"""

let oldPseudo = TextSegmentation.split(compareOld)
let newPseudo = TextSegmentation.split(compareNew)
check(oldPseudo.count == 18, "A 切出 18 行")
check(newPseudo.count == 21, "B 切出 21 行")
check(oldPseudo.filter { $0.block == 3 }.count == 2, "背景段切出两句")
check(oldPseudo.filter { $0.block == 10 }.count == 3, "输出段切出三句")
check(newPseudo.filter { $0.block == 4 }.count == 1, "目标段只有一行")
check(newPseudo.first(where: { $0.text == "# 角色" })?.kind == .heading, "标题原子化")
check(oldPseudo.filter { $0.kind == .list }.count == 6, "A 有六个列表项")
check(newPseudo.filter { $0.kind == .list }.count == 9, "B 有九个列表项")

let compareResult = TextDiff.compare(old: compareOld, new: compareNew)
check(compareResult.oldLineCount == 18 && compareResult.newLineCount == 21, "对照行数统计")
check(compareResult.complete, "每个 A/B 行都出现一次")
check(compareResult.rows.count == 15, "15 个对照行")
let statusCounts = Dictionary(grouping: compareResult.rows, by: \.status).mapValues(\.count)
check(statusCounts[.inserted] == 2, "两个新增块: \(statusCounts)")
check(statusCounts[.modified] == 6, "六个小改: \(statusCounts)")
check(statusCounts[.rewrite] == 4, "四个改写: \(statusCounts)")
check(statusCounts[.format] == 3, "三个标题/格式: \(statusCounts)")
check(compareResult.rows[2].old.map(\.id) == ["A02", "A03", "A04", "A05", "A06"], "背景改写块左侧行号")
check(compareResult.rows[2].new.map(\.id) == ["B03", "B04"], "背景改写块右侧行号")
check(compareResult.rows[3].status == .format, "审查重点对标题")
check(compareResult.rows[8].status == .rewrite, "输出段落降级为改写")
check(compareResult.rows[10].status == .format, "注意对约束")
check(compareResult.rows[11].status == .rewrite, "语序调整降级为改写")
check(compareResult.rows[1].new.contains { line in
    line.segments.contains { $0.kind == .insertion }
}, "角色句新增片段")
check(compareResult.rows[4].old.first?.marker == "1. ", "旧列表符号")
check(compareResult.rows[4].new.first?.marker == "- ", "新列表符号")

// MARK: - 持久化与用户操作

let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PromptShelfTests-\(UUID())")
defer { try? FileManager.default.removeItem(at: dir) }
let url = dir.appendingPathComponent("prompts.sqlite")
let store = try LibraryStore(databaseURL: url)
let id = try store.createDraftPrompt(folderID: nil)
try store.loadRevisions(for: id)
try store.saveDraft(promptID: id, title: "标题", body: "草稿 A", tags: "科研")
try store.saveDraft(promptID: id, title: "标题", body: "草稿 B", tags: "科研")
check(store.revisions.isEmpty, "draft saves must not create commits")
let root = try store.commit(promptID: id, versionName: "v1", note: "初稿")
check(store.revisions.first?.body == "草稿 B" && store.revisions.first?.note == "初稿", "commit snapshot and note")
try store.saveDraft(promptID: id, title: "标题", body: "草稿 C", tags: "科研")
do { _ = try store.commit(promptID: id, versionName: "v1", note: "重复"); fatalError("duplicate version name must fail") }
catch StoreError.invalidInput { }
try store.saveDraft(promptID: id, title: "标题", body: "第二稿", tags: "科研")
let second = try store.commit(promptID: id, versionName: "v2", summary: "第二步", details: "1、调整结构\n2、增加限制")
check(store.revisions.first?.summary == "第二步" && store.revisions.first?.details.contains("2、增加限制") == true, "brief and detailed notes")
do { _ = try store.commit(promptID: id, versionName: "无改动", note: ""); fatalError("unchanged commit must fail") }
catch StoreError.invalidInput { }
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
check(store.branches.first(where: { $0.tipID == fork })?.originID == second, "automatic fork names its origin")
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
let tip = main.last!
let tipParent = main[main.count - 2]
try store.archive(tip.id, promptID: id)
check(store.branches.first(where: { $0.id == tip.branchID })?.tipID == tipParent.id, "archive tip moves tip to parent")
try store.unarchive(tip.id, promptID: id)
check(store.branches.first(where: { $0.id == tip.branchID })?.tipID == tip.id, "unarchive restores tip")
let reopened = try LibraryStore(databaseURL: url)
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
let savedBoard = try LibraryStore(databaseURL: url).loadWorkbench()
check(savedBoard == board, "workbench survives reopen")
let savedID = try store.saveWorkbenchAsPrompt(board, title: "组合", tags: "测试", folderID: nil)
check(store.prompts.first(where: { $0.id == savedID })?.body == combined.body &&
      store.prompts.first(where: { $0.id == savedID })?.placeholderStyles == combined.styles &&
      store.prompts.first(where: { $0.id == savedID })?.version == 0, "save as independent draft")
let promptCount = store.prompts.count
try store.database.execute("CREATE TEMP TRIGGER fail_workbench_branch BEFORE INSERT ON branches WHEN NEW.name = 'main' BEGIN SELECT RAISE(FAIL, 'forced failure'); END")
do { _ = try store.saveWorkbenchAsPrompt(board, title: "失败草稿", tags: "", folderID: nil); fatalError("save should fail") }
catch StoreError.sqlite { }
try store.reload()
check(store.prompts.count == promptCount, "save as rollback")
try store.database.execute("DROP TRIGGER fail_workbench_branch")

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

// MARK: - 简介与作者

let metaID = try store.createDraftPrompt(folderID: nil)
try store.loadRevisions(for: metaID)
try store.saveDraft(promptID: metaID, title: "元数据", body: "正文", tags: "")
try store.saveMetadata(promptID: metaID, summary: "一句简介", author: "某人")
check(store.prompts.first(where: { $0.id == metaID })?.summary == "一句简介", "简介保存")
check(store.prompts.first(where: { $0.id == metaID })?.author == "某人", "作者保存")
let metaStore = try LibraryStore(databaseURL: url)
check(metaStore.prompts.first(where: { $0.id == metaID })?.summary == "一句简介", "简介持久化")
check(metaStore.prompts.first(where: { $0.id == metaID })?.author == "某人", "作者持久化")

// MARK: - 文件夹垃圾桶

let projectFolder = try store.addFolder(name: "项目", parentID: nil)
let draftFolder = try store.addFolder(name: "草稿", parentID: projectFolder)
let folderPrompt = try store.createDraftPrompt(folderID: draftFolder)
try store.loadRevisions(for: folderPrompt)
try store.saveDraft(promptID: folderPrompt, title: "文件夹里的提示词", body: "内容", tags: "")
_ = try store.commit(promptID: folderPrompt, versionName: "", note: "")
try store.trashFolder(projectFolder)
check(!store.folders.contains { $0.id == projectFolder || $0.id == draftFolder }, "文件夹整体移入垃圾桶")
check(store.trashedFolders.contains { $0.id == projectFolder && $0.trashRootID == projectFolder }, "垃圾桶保留根文件夹")
check(store.prompts.first(where: { $0.id == folderPrompt })?.deletedAt != nil, "提示词随文件夹删除")
check(store.prompts.first(where: { $0.id == folderPrompt })?.trashFolderID == projectFolder, "提示词记录所属垃圾桶根")
do { try store.restorePrompt(folderPrompt); fatalError("prompt in trashed folder must not restore alone") }
catch StoreError.invalidInput { }
try store.restoreFolder(projectFolder)
check(store.folders.contains { $0.id == projectFolder } && store.folders.contains { $0.id == draftFolder }, "文件夹整体恢复")
check(store.prompts.first(where: { $0.id == folderPrompt })?.deletedAt == nil, "提示词随文件夹恢复")
check(store.prompts.first(where: { $0.id == folderPrompt })?.folderID == draftFolder, "提示词回到原文件夹")

try store.trashFolder(projectFolder)
try store.purgeFolder(projectFolder)
check(!store.trashedFolders.contains { $0.id == projectFolder }, "永久删除文件夹")
check(!store.prompts.contains { $0.id == folderPrompt }, "永久删除文件夹内提示词")

let originFolder = try store.addFolder(name: "论文", parentID: nil)
let originPrompt = try store.createDraftPrompt(folderID: originFolder)
try store.loadRevisions(for: originPrompt)
try store.saveDraft(promptID: originPrompt, title: "原位", body: "x", tags: "")
_ = try store.commit(promptID: originPrompt, versionName: "", note: "")
try store.trashPrompt(originPrompt)
try store.restorePrompt(originPrompt)
check(store.prompts.first(where: { $0.id == originPrompt })?.folderID == originFolder, "提示词恢复到原文件夹")

try store.trashPrompt(originPrompt)
try store.trashFolder(originFolder)
try store.purgeAllTrash()
check(store.prompts.allSatisfy { $0.deletedAt == nil }, "清空垃圾桶后没有已删除提示词")
check(store.trashedFolders.isEmpty, "清空垃圾桶后没有已删除文件夹")
let purgePrompt = try store.createDraftPrompt(folderID: nil)
try store.loadRevisions(for: purgePrompt)
try store.saveDraft(promptID: purgePrompt, title: "删除测试", body: "A", tags: "")
let purgeRoot = try store.commit(promptID: purgePrompt, versionName: "", note: "")
try store.saveDraft(promptID: purgePrompt, title: "删除测试", body: "B", tags: "")
let purgeMiddle = try store.commit(promptID: purgePrompt, versionName: "", note: "")
try store.saveDraft(promptID: purgePrompt, title: "删除测试", body: "C", tags: "")
let purgeTip = try store.commit(promptID: purgePrompt, versionName: "", note: "")
try store.archive(purgeMiddle, promptID: purgePrompt)
try store.purgeArchivedRevision(promptID: purgePrompt, revisionID: purgeMiddle)
check(!store.revisions.contains { $0.id == purgeMiddle }, "gray node permanently deleted")
check(store.revisions.first(where: { $0.id == purgeTip })?.parentID == purgeRoot, "children reconnect past deleted gray node")

let schemaVersion = try store.database.query("PRAGMA user_version") { $0.int(0) }.first ?? 0
check(schemaVersion == 7, "schema reaches v7")

// MARK: - 旧库迁移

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
let migrated = try LibraryStore(databaseURL: oldURL)
try migrated.loadRevisions(for: 1)
check(migrated.revisions.count == 2 && migrated.revisions[0].parentID == migrated.revisions[1].id, "migration history")
check(migrated.prompts.first?.body == "新内容" && migrated.branches.first?.name == "main", "migration draft and branch")
let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
check(files.contains { $0.hasPrefix("prompts.pre-v2-") }, "migration backup")
let migratedVersion = try migrated.database.query("PRAGMA user_version") { $0.int(0) }.first ?? 0
check(migratedVersion == 7, "old fixture migrates to v7")
print("Versioning tests passed")