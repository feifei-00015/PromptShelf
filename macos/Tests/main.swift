import CryptoKit
import Foundation
import SQLite3

func check(_ value: @autoclosure () -> Bool, _ message: String) { if !value() { fatalError(message) } }

// MARK: - 纯规则：不触碰 SQLite，也不需要启动 SwiftUI

func makeRevision(_ id: Int, _ number: Int, parent: Int?, branch: Int, archived: Bool = false,
                  locked: Bool = false, mergedFrom: Int? = nil, pending: Bool = false) -> Revision {
    Revision(id: id, promptID: 1, number: number, title: "t\(number)", body: "b\(number)", tags: "",
             createdAt: Date(timeIntervalSince1970: Double(number)), parentID: parent, branchID: branch,
             versionName: "", note: "", summary: "", details: "", archived: archived, placeholderStyles: [],
             locked: locked, mergedFromID: mergedFrom, pending: pending)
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
check(VersionRules.archiveEligibility(in: graph, revisionID: 2) == nil, "fork origin can become gray")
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
let firstID = board.add()
let secondID = board.add()
let thirdID = board.add()
let demo = store.prompts.first { $0.id == id }!
check(board.fill(firstID, from: demo), "fill empty module")
check(!board.fill(firstID, from: demo), "filled module cannot be overwritten")
board.edit(firstID, body: "你好【网址】", styles: [PlaceholderStyle(location: 2, length: 4, color: "#5DADE2")])
board.edit(secondID, body: "😀第二块", styles: [])
board.edit(thirdID, body: "第三块", styles: [])
check(board.combined().body == "你好【网址】\n\n😀第二块\n\n第三块", "combined content")

var importBoard = WorkbenchState()
let importedID = importBoard.add(from: demo)
check(importBoard.cards.count == 1 && importBoard.cards[0].id == importedID, "add prompt as card")
check(importBoard.cards[0].sourceID == demo.id && importBoard.cards[0].body == demo.body,
      "import copies prompt body")
check(importBoard.duplicate(importedID) != nil && importBoard.cards.count == 2, "duplicate card")

let groupID = board.groupCards([thirdID, firstID])
check(groupID != nil, "group selected cards")
check(board.cards.map(\.id) == [firstID, thirdID, secondID], "group order follows visual order")
check(board.cards[0].groupID == groupID && board.cards[1].groupID == groupID, "group shares id")
check(board.cards[2].groupID == nil, "unselected stays outside")
check(board.move(firstID, relativeTo: thirdID, after: false), "reorder inside group")
check(board.cards.map(\.id) == [firstID, thirdID, secondID], "inside group reorder")
check(board.cards[0].groupID == board.cards[1].groupID, "reorder keeps group")
board.ungroup(groupID!)
check(board.cards.allSatisfy { $0.groupID == nil }, "ungroup dissolves")

check(board.group(firstID, with: thirdID, after: true), "group two cards")
check(board.cards[0].groupID != nil && board.cards[0].groupID == board.cards[1].groupID, "two card group")
check(board.cards.map(\.id) == [thirdID, firstID, secondID], "group inserts after target")
check(board.move(secondID, relativeTo: thirdID, after: true), "drop between grouped cards")
check(board.cards.map(\.id) == [thirdID, secondID, firstID], "drop between joins group")
check(board.cards.allSatisfy { $0.groupID != nil }, "dragged card joined group")

let fourthID = board.add()
check(board.move(secondID, relativeTo: fourthID, after: true), "drag out of group")
check(board.cards.map(\.id) == [thirdID, firstID, fourthID, secondID], "drag out order")
check(board.cards.last?.groupID == nil, "dragged card leaves group")
check(board.cards[0].groupID == board.cards[1].groupID, "remaining group stays")

board.toggleCollapse(firstID)
check(board.cards.first(where: { $0.id == firstID })?.collapsed == true, "collapse card")
board.setCollapsed(false)
check(board.cards.allSatisfy { !$0.collapsed }, "expand all")
board.deleteGroup(board.cards[0].groupID!)
check(board.cards.map(\.id) == [fourthID, secondID], "delete group removes members")
var groupBoard = WorkbenchState()
let groupA = groupBoard.add()
let groupB = groupBoard.add()
let groupC = groupBoard.add()
let groupD = groupBoard.add()
let wholeGroup = groupBoard.groupCards([groupB, groupC])!
check(groupBoard.moveGroup(wholeGroup, relativeTo: groupD, after: true), "move whole group")
check(groupBoard.cards.map(\.id) == [groupA, groupD, groupB, groupC], "group moves as a unit")
check(groupBoard.cards.filter { $0.groupID == wholeGroup }.count == 2, "group membership kept")

let groupE = groupBoard.add()
let groupF = groupBoard.add()
_ = groupBoard.groupCards([groupE, groupF])
check(groupBoard.moveGroup(wholeGroup, relativeTo: groupE, after: true), "move group past another group")
check(groupBoard.cards.map(\.id) == [groupA, groupD, groupE, groupF, groupB, groupC],
      "group inserts after target group boundary")


var offsetBoard = WorkbenchState()
let offsetA = offsetBoard.add()
let offsetB = offsetBoard.add()
offsetBoard.edit(offsetA, body: "😀", styles: [])
offsetBoard.edit(offsetB, body: "【网址】", styles: [PlaceholderStyle(location: 0, length: 4, color: "#5DADE2")])
check(offsetBoard.combined().styles.first?.location == 4, "placeholder UTF16 offset after emoji")

struct LegacyEntry: Encodable {
    var grouped: Bool
    var modules: [WorkbenchModule]
}
struct LegacyBoard: Encodable {
    var entries: [LegacyEntry]
}
let legacy = LegacyBoard(entries: [
    LegacyEntry(grouped: true, modules: [WorkbenchModule(name: "旧一"), WorkbenchModule(name: "旧二")]),
    LegacyEntry(grouped: false, modules: [WorkbenchModule(name: "旧三")])
])
let legacyData = try JSONEncoder().encode(legacy)
let migratedBoard = try JSONDecoder().decode(WorkbenchState.self, from: legacyData)
check(migratedBoard.cards.count == 3, "legacy entries migrate")
check(migratedBoard.cards[0].groupID != nil && migratedBoard.cards[0].groupID == migratedBoard.cards[1].groupID,
      "legacy group keeps id")
check(migratedBoard.cards[2].groupID == nil, "legacy single stays outside")

var previewBoard = WorkbenchState()
let previewA = previewBoard.add()
let previewB = previewBoard.add()
previewBoard.edit(previewA, body: "开头【项目背景】。",
                  styles: [PlaceholderStyle(location: 2, length: 6, color: "#5DADE2")])
previewBoard.edit(previewB, body: "结尾【技术栈（c2）】。", styles: [])
let preview = previewBoard.preview(palette: PlaceholderPalette.defaults)
check(preview.text == "开头【项目背景】。\n\n结尾【技术栈】。", "preview joins with blank line and strips suffix")
check(preview.segments.count == 2 && preview.segments[1].range.location == 11, "preview segment offsets")
check(preview.placeholders.count == 2, "preview lists every placeholder")
check(preview.placeholders[0].name == "项目背景" && preview.placeholders[0].color == "#5DADE2",
      "preview keeps stored placeholder color")
check(preview.placeholders[1].name == "技术栈" &&
      preview.placeholders[1].color == PlaceholderPalette.defaults[1],
      "preview resolves cN color and strips suffix")
check(preview.placeholders[1].range == NSRange(location: 13, length: 5), "preview placeholder range")
check(preview.styles.count == 2 && preview.styles[1].color == PlaceholderPalette.defaults[1],
      "preview exposes styles for saving")

var bareCSuffixBoard = WorkbenchState()
let bareCard = bareCSuffixBoard.add()
bareCSuffixBoard.edit(bareCard, body: "【真的吗（c）】", styles: [])
let barePreview = bareCSuffixBoard.preview(palette: PlaceholderPalette.defaults)
check(barePreview.text == "【真的吗】", "preview displays placeholder without bare c suffix")
check(barePreview.placeholders.first?.name == "真的吗", "bare c placeholder name is the content")
check(PlaceholderSyntax.plainText(barePreview.text) == "真的吗",
      "final copy removes brackets from bare c placeholder")

let editedPreview = previewBoard.preview(palette: PlaceholderPalette.defaults,
                                         edits: ["项目背景": "SaaS 团队", "技术栈": "Swift"])
check(editedPreview.text == "开头【SaaS 团队】。\n\n结尾【Swift】。", "preview applies edits inside brackets")
check(editedPreview.placeholders[0].name == "项目背景" && editedPreview.placeholders[0].occurrence == 1,
      "edits keep original placeholder identity")

var leaveBoard = WorkbenchState()
let leaveA = leaveBoard.add()
let leaveB = leaveBoard.add()
let leaveC = leaveBoard.add()
let leaveD = leaveBoard.add()
let leaveGroup = leaveBoard.groupCards([leaveA, leaveB])!
check(leaveBoard.move(leaveA, relativeTo: leaveC, after: true, leavingGroup: true),
      "drag card out of group")
check(leaveBoard.cards.first(where: { $0.id == leaveA })?.groupID == nil,
      "dragged card leaves group")
check(leaveBoard.cards.first(where: { $0.id == leaveB })?.groupID == nil,
      "last remaining member dissolves group")
check(leaveBoard.groupIDs.isEmpty, "two-card group disappears after one leaves")

var leaveThreeBoard = WorkbenchState()
let threeA = leaveThreeBoard.add()
let threeB = leaveThreeBoard.add()
let threeC = leaveThreeBoard.add()
let threeD = leaveThreeBoard.add()
let threeGroup = leaveThreeBoard.groupCards([threeA, threeB, threeC])!
check(leaveThreeBoard.move(threeA, relativeTo: threeD, after: true, leavingGroup: true),
      "drag one card out of three-card group")
check(leaveThreeBoard.cards.first(where: { $0.id == threeA })?.groupID == nil,
      "moved card is standalone")
check(leaveThreeBoard.cards.filter { $0.groupID == threeGroup }.count == 2,
      "remaining two cards keep group")

try store.saveWorkbench(board)
let savedBoard = try LibraryStore(databaseURL: url).loadWorkbench()
check(savedBoard == board, "workbench survives reopen")

// MARK: - 快捷球设置

var quickBall = try store.loadQuickBall()
check(quickBall.enabled && quickBall.slots.count == QuickBallSettings.slotCount, "快捷球默认启用且 10 个空栏位")
check(quickBall.hotkey == .default && quickBall.hotkey.displayString == "⌃⌥Q", "快捷球默认快捷键")
check(QuickBallHotkey(keyCode: 12, key: "Q", modifiers: [.control]).displayString == "⌃Q",
      "只按 Control 时显示 ⌃ 而不是 ⌘")
check(QuickBallHotkey(keyCode: 12, key: "Q", modifiers: [.command, .shift]).displayString == "⇧⌘Q",
      "修饰键按 ⌃⌥⇧⌘ 顺序显示")
check(quickBall.assignedCount == 0, "默认没有设置栏位")
quickBall.setPromptID(id, at: 2)
quickBall.setPromptID(9999, at: 11)
check(quickBall.promptID(at: 2) == id && quickBall.assignedCount == 1, "栏位保存提示词并忽略越界序号")
quickBall.setPromptID(id, at: 9)
check(quickBall.promptID(at: 9) == id, "第十个栏位也能设置")
try store.saveQuickBall(quickBall)
let reopenedBall = try LibraryStore(databaseURL: url).loadQuickBall()
check(reopenedBall == quickBall, "快捷球设置落库并重开可用")
let ballJSON = #"{"enabled":false,"slots":[4]}"#
let partialBall = try JSONDecoder().decode(QuickBallSettings.self, from: Data(ballJSON.utf8))
check(!partialBall.enabled && partialBall.slots.count == QuickBallSettings.slotCount
        && partialBall.promptID(at: 0) == 4 && partialBall.promptID(at: 9) == nil,
      "旧快捷球数据补齐栏位")

let encodedBall = try JSONEncoder().encode(quickBall)
let decodedBall = try JSONDecoder().decode(QuickBallSettings.self, from: encodedBall)
check(decodedBall == quickBall, "快捷球设置 JSON 往返")
let savedID = try store.saveWorkbenchAsPrompt(board, title: "组合", tags: "测试", folderID: nil)
let combined = board.combined()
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

check(PlaceholderSyntax.plainText("访问【网页网址（c1）】和【主题】") == "访问网页网址和主题",
      "final copy keeps content and removes wrappers")
check(PlaceholderSyntax.plainText("普通（c1）文字") == "普通（c1）文字",
      "final copy keeps parentheses outside placeholders")
check(PlaceholderSyntax.plainText("【😀（c2）】") == "😀",
      "final copy keeps emoji content")
check(PlaceholderSyntax.tokens(in: "【真的吗（c）】").first?.suffixRange != nil,
      "bare c suffix is recognized")
check(PlaceholderSyntax.plainText("【真的吗（c）】") == "真的吗",
      "final copy removes bare c wrapper and keeps content")
check(PlaceholderSyntax.plainText("访问【网页网址（c1）】和【真的吗（c）】") == "访问网页网址和真的吗",
      "final copy removes placeholder wrappers and keeps content")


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
try store.saveTags(promptID: metaID, tags: "初始标签")
let metaFirst = try store.commit(promptID: metaID, versionName: "", note: "初版")
try store.saveDraft(promptID: metaID, title: "元数据", body: "第二版正文", tags: "初始标签")
_ = try store.commit(promptID: metaID, versionName: "", note: "二版")
try store.saveTags(promptID: metaID, tags: "共享标签")
try store.saveMetadata(promptID: metaID, summary: "共享简介", author: "共享作者")
try store.checkout(promptID: metaID, revisionID: metaFirst)
check(store.prompts.first(where: { $0.id == metaID })?.tags == "共享标签" &&
      store.prompts.first(where: { $0.id == metaID })?.summary == "共享简介" &&
      store.prompts.first(where: { $0.id == metaID })?.author == "共享作者",
      "查看旧版不回退提示词级标签简介作者")
do { _ = try store.commit(promptID: metaID, versionName: "", note: "仅修改标签"); fatalError("tags must not create a version") }
catch StoreError.invalidInput { }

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

// MARK: - 合并、上锁与节点版本名

let mergePrompt = try store.createDraftPrompt(folderID: nil)
try store.loadRevisions(for: mergePrompt)
try store.saveDraft(promptID: mergePrompt, title: "合并标题", body: "主线一", tags: "主线")
let mergeRoot = try store.commit(promptID: mergePrompt, versionName: "", note: "主线起点")
try store.saveDraft(promptID: mergePrompt, title: "合并标题", body: "主线二", tags: "主线")
let mergeMainTip = try store.commit(promptID: mergePrompt, versionName: "", note: "主线末端")
let mainBranchID = store.branches.first(where: { $0.originID == nil })!.id
let sideBranchID = try store.newBranch(promptID: mergePrompt, from: mergeRoot, name: "支线")
let mergeStyle = PlaceholderStyle(location: 0, length: 4, color: "#66BB88")
try store.saveDraft(promptID: mergePrompt, title: "支线标题", body: "支线内容", tags: "支线",
                    styles: [mergeStyle])
let sideTip = try store.commit(promptID: mergePrompt, versionName: "支线版", summary: "支线备注",
                               details: "支线详情")
check(store.revisions.first(where: { $0.id == sideTip })?.branchID == sideBranchID, "支线提交落在支线")
check(store.mergeEligibility(promptID: mergePrompt, sourceID: sideTip, targetBranchID: sideBranchID) != nil,
      "不能合并到节点所在分支")
let mergedID = try store.merge(promptID: mergePrompt, sourceID: sideTip, into: mainBranchID)
let merged = store.revisions.first(where: { $0.id == mergedID })!
check(merged.branchID == mainBranchID, "合并节点落在主线")
check(merged.parentID == mergeMainTip, "合并节点接在主线末端")
check(merged.mergedFromID == sideTip, "合并节点记录虚线来源")
check(merged.body == "支线内容" && merged.title == "支线标题" && merged.tags == "支线", "合并复制支线内容")
check(merged.summary == "支线备注" && merged.details == "支线详情" && merged.placeholderStyles == [mergeStyle],
      "合并复制支线备注与样式")
check(store.branches.first(where: { $0.id == mainBranchID })?.tipID == mergedID, "合并推进主线末端")
check(store.branches.first(where: { $0.id == sideBranchID })?.tipID == sideTip, "合并保留支线末端")
check(store.prompts.first(where: { $0.id == mergePrompt })?.baseID == mergedID &&
      store.prompts.first(where: { $0.id == mergePrompt })?.branchID == mainBranchID,
      "合并后工作起点切到主线新节点")
try store.renameRevision(promptID: mergePrompt, revisionID: mergedID, name: "并入版")
check(store.revisions.first(where: { $0.id == mergedID })?.versionName == "并入版", "节点版本名可修改")
do { try store.renameRevision(promptID: mergePrompt, revisionID: mergeMainTip, name: "并入版"); fatalError("duplicate names must fail") }
catch StoreError.invalidInput { }

try store.lock(mergedID, promptID: mergePrompt)
check(store.revisions.first(where: { $0.id == mergedID })?.locked == true, "节点可以上锁")
check(VersionRules.lockEligibility(in: VersionGraph(
    promptID: mergePrompt, baseID: mergedID,
    revisions: store.revisions, branches: store.branches, foldGroups: store.foldGroups),
    revisionID: mergedID) == "这个节点已经上锁", "重复上锁被拒绝")
do { _ = try store.newBranch(promptID: mergePrompt, from: mergedID, name: "锁后分支"); fatalError("locked node must not branch") }
catch StoreError.invalidInput { }
do { try store.renameRevision(promptID: mergePrompt, revisionID: mergedID, name: "锁后改名"); fatalError("locked node must not rename") }
catch StoreError.invalidInput { }
do { try store.archive(mergedID, promptID: mergePrompt); fatalError("locked node must not archive") }
catch StoreError.invalidInput { }
do { try store.removeVersion(promptID: mergePrompt, revisionID: mergedID); fatalError("locked node must not be removed") }
catch StoreError.invalidInput { }
do { try store.checkout(promptID: mergePrompt, revisionID: mergedID); fatalError("locked node must not checkout") }
catch StoreError.invalidInput { }
do { try store.merge(promptID: mergePrompt, sourceID: mergedID, into: sideBranchID); fatalError("locked node must not merge") }
catch StoreError.invalidInput { }
try store.saveDraft(promptID: mergePrompt, title: "支线标题", body: "上锁后的修改", tags: "支线")
do { _ = try store.commit(promptID: mergePrompt, versionName: "", note: "锁后提交"); fatalError("locked base must not commit") }
catch StoreError.invalidInput { }
try store.unlock(mergedID, promptID: mergePrompt)
check(store.revisions.first(where: { $0.id == mergedID })?.locked == false, "节点可以解锁")

do { try store.purgeArchivedRevision(promptID: mergePrompt, revisionID: sideTip); fatalError("purge requires gray node") }
catch StoreError.invalidInput { }
try store.archive(sideTip, promptID: mergePrompt)
try store.purgeArchivedRevision(promptID: mergePrompt, revisionID: sideTip)
check(store.revisions.first(where: { $0.id == mergedID })?.mergedFromID == nil,
      "彻底删除合并来源后合并节点退回普通节点")
try store.checkout(promptID: mergePrompt, revisionID: mergedID)
try store.saveDraft(promptID: mergePrompt, title: "支线标题", body: "并回主线后", tags: "主线")
let afterMerge = try store.commit(promptID: mergePrompt, versionName: "", note: "合并后继续")
check(store.revisions.first(where: { $0.id == afterMerge })?.parentID == mergedID, "合并后提交留在主线")

let receiverBranch = try store.newBranch(promptID: mergePrompt, from: mergeRoot, name: "接收分支")
try store.saveDraft(promptID: mergePrompt, title: "支线标题", body: "接收分支内容", tags: "支线")
let receiverTip = try store.commit(promptID: mergePrompt, versionName: "", note: "接收末端")
let crossMerge = try store.merge(promptID: mergePrompt, sourceID: afterMerge, into: receiverBranch)
let crossNode = store.revisions.first(where: { $0.id == crossMerge })
check(crossNode?.branchID == receiverBranch && crossNode?.parentID == receiverTip,
      "支线之间也能合并，新节点落在目标支线末端")
check(crossNode?.mergedFromID == afterMerge, "支线合并同样记录虚线来源")
check(crossNode?.body == "并回主线后", "支线合并复制来源内容")

// MARK: - 分叉点也可以变灰并彻底删除

let forkPrompt = try store.createDraftPrompt(folderID: nil)
try store.loadRevisions(for: forkPrompt)
try store.saveDraft(promptID: forkPrompt, title: "分叉", body: "根", tags: "")
let forkRoot = try store.commit(promptID: forkPrompt, versionName: "根", note: "")
try store.saveDraft(promptID: forkPrompt, title: "分叉", body: "中间", tags: "")
let forkMiddle = try store.commit(promptID: forkPrompt, versionName: "中间", note: "")
try store.saveDraft(promptID: forkPrompt, title: "分叉", body: "主末", tags: "")
let forkTip = try store.commit(promptID: forkPrompt, versionName: "主末", note: "")
let forkBranchA = try store.newBranch(promptID: forkPrompt, from: forkMiddle, name: "分叉A")
try store.saveDraft(promptID: forkPrompt, title: "分叉", body: "A 内容", tags: "")
let forkTipA = try store.commit(promptID: forkPrompt, versionName: "A", note: "")
let forkBranchB = try store.newBranch(promptID: forkPrompt, from: forkMiddle, name: "分叉B")
try store.saveDraft(promptID: forkPrompt, title: "分叉", body: "B 内容", tags: "")
let forkTipB = try store.commit(promptID: forkPrompt, versionName: "B", note: "")

let forkGraph = VersionGraph(promptID: forkPrompt,
                             baseID: store.prompts.first(where: { $0.id == forkPrompt })?.baseID,
                             revisions: store.revisions, branches: store.branches, foldGroups: store.foldGroups)
check(VersionRules.archiveEligibility(in: forkGraph, revisionID: forkMiddle) == nil, "分叉点可以变灰")
try store.archive(forkMiddle, promptID: forkPrompt)
check(store.revisions.first(where: { $0.id == forkMiddle })?.archived == true, "分叉点变灰")
let branchCountBeforeForkPurge = store.branches.count
try store.purgeArchivedRevision(promptID: forkPrompt, revisionID: forkMiddle)
check(!store.revisions.contains { $0.id == forkMiddle }, "分叉点可以彻底删除")
check(store.revisions.first(where: { $0.id == forkTip })?.parentID == forkRoot, "主分支子节点接回父节点")
check(store.revisions.first(where: { $0.id == forkTipA })?.parentID == forkRoot, "支线 A 子节点接回父节点")
check(store.revisions.first(where: { $0.id == forkTipB })?.parentID == forkRoot, "支线 B 子节点接回父节点")
check(store.branches.first(where: { $0.id == forkBranchA })?.originID == forkRoot, "支线 A 起点改接父节点")
check(store.branches.first(where: { $0.id == forkBranchB })?.originID == forkRoot, "支线 B 起点改接父节点")
check(store.branches.count == branchCountBeforeForkPurge, "删除分叉点不删除分支")

// MARK: - 新建分支的虚节点

let pendingPrompt = try store.createDraftPrompt(folderID: nil)
try store.loadRevisions(for: pendingPrompt)
try store.saveDraft(promptID: pendingPrompt, title: "虚节点", body: "根内容", tags: "暂存")
let pendingRoot = try store.commit(promptID: pendingPrompt, versionName: "根版本", note: "根")
try store.saveDraft(promptID: pendingPrompt, title: "虚节点", body: "主末内容", tags: "暂存")
let pendingMainTip = try store.commit(promptID: pendingPrompt, versionName: "主末", note: "主末")
let pendingMainID = store.branches.first(where: { $0.originID == nil })!.id
let pendingBranchID = try store.newBranch(promptID: pendingPrompt, from: pendingRoot, name: "虚节点分支")
let pendingID = store.prompts.first(where: { $0.id == pendingPrompt })!.baseID!
let pendingNode = store.revisions.first(where: { $0.id == pendingID })!
check(pendingNode.pending, "新建分支立即生成虚节点")
check(pendingNode.parentID == pendingRoot && pendingNode.branchID == pendingBranchID, "虚节点接在来源节点下面")
check(pendingNode.body == "根内容" && pendingNode.title == "虚节点", "虚节点先复制来源内容")
check(store.branches.first(where: { $0.id == pendingBranchID })?.tipID == pendingID, "虚节点是分支末端")
check(store.prompts.first(where: { $0.id == pendingPrompt })?.baseID == pendingID &&
      store.prompts.first(where: { $0.id == pendingPrompt })?.branchID == pendingBranchID,
      "新建分支后工作起点落在虚节点上")

let pendingSave = try store.saveDraft(promptID: pendingPrompt, title: "虚节点", body: "虚节点修改", tags: "暂存")
check(pendingSave == pendingID, "暂存返回虚节点 ID")
check(store.revisions.first(where: { $0.id == pendingID })?.body == "虚节点修改" &&
      store.revisions.first(where: { $0.id == pendingID })?.pending == true,
      "暂存更新虚节点内容且仍保持虚化")

let pendingGraph = VersionGraph(promptID: pendingPrompt, baseID: pendingID,
                                revisions: store.revisions, branches: store.branches, foldGroups: store.foldGroups)
check(VersionRules.newBranchEligibility(in: pendingGraph, revisionID: pendingID) != nil, "虚节点不能再次建分支")
check(VersionRules.lockEligibility(in: pendingGraph, revisionID: pendingID) == "暂存节点不能上锁，请先提交",
      "虚节点不能上锁")
check(VersionRules.archiveEligibility(in: pendingGraph, revisionID: pendingID) != nil, "虚节点不能变灰")
check(VersionRules.removeEligibility(in: pendingGraph, revisionID: pendingID) != nil, "虚节点不能移除")
check(VersionRules.mergeEligibility(in: pendingGraph, sourceID: pendingID, targetBranchID: pendingMainID) != nil,
      "虚节点不能作为合并来源")
check(VersionRules.mergeEligibility(in: pendingGraph, sourceID: pendingMainTip, targetBranchID: pendingBranchID) != nil,
      "目标末端是虚节点时不能合并")
do { try store.lock(pendingID, promptID: pendingPrompt); fatalError("pending must not lock") }
catch StoreError.invalidInput { }

let solidifiedID = try store.commit(promptID: pendingPrompt, versionName: "虚节点提交", summary: "转正",
                                    details: "提交后变实")
check(solidifiedID == pendingID, "提交虚节点沿用同一个节点 ID")
let solidified = store.revisions.first(where: { $0.id == pendingID })!
check(!solidified.pending, "提交后虚节点变实")
check(solidified.versionName == "虚节点提交" && solidified.summary == "转正" && solidified.details == "提交后变实",
      "提交写入版本名与备注")
check(store.branches.first(where: { $0.id == pendingBranchID })?.tipID == pendingID, "提交后仍指向该分支末端")
try store.saveDraft(promptID: pendingPrompt, title: "虚节点", body: "转正后继续", tags: "暂存")
let afterSolid = try store.commit(promptID: pendingPrompt, versionName: "继续", note: "继续")
check(store.revisions.first(where: { $0.id == afterSolid })?.parentID == pendingID &&
      store.revisions.first(where: { $0.id == afterSolid })?.pending == false,
      "变实后继续提交普通节点")

let branchesBeforeDiscard = store.branches.count
_ = try store.newBranch(promptID: pendingPrompt, from: pendingID, name: "待放弃分支")
let discardPendingID = store.prompts.first(where: { $0.id == pendingPrompt })!.baseID!
check(store.revisions.first(where: { $0.id == discardPendingID })?.pending == true, "再建分支生成新虚节点")
try store.discardPending(promptID: pendingPrompt, revisionID: discardPendingID)
check(!store.revisions.contains { $0.id == discardPendingID }, "放弃暂存删除虚节点")
check(store.branches.count == branchesBeforeDiscard, "放弃暂存删除只含虚节点的空分支")
check(store.prompts.first(where: { $0.id == pendingPrompt })?.baseID == afterSolid,
      "放弃暂存回到来源分支当前末节点")

let mergeSchema = try store.database.query("PRAGMA table_info(revisions)") { $0.text(1) }
check(mergeSchema.contains("locked") && mergeSchema.contains("merged_from_id") && mergeSchema.contains("pending"),
      "合并、锁定与虚节点字段已迁移")

let schemaVersion = try store.database.query("PRAGMA user_version") { $0.int(0) }.first ?? 0
check(schemaVersion == 15, "schema reaches v15")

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
check(migratedVersion == 15, "old fixture migrates to v15")

// MARK: - 数据库快照（更换存储位置）

let snapshotDir = dir.appendingPathComponent("snapshot", isDirectory: true)
try? FileManager.default.removeItem(at: snapshotDir)
try FileManager.default.createDirectory(at: snapshotDir, withIntermediateDirectories: true)
let snapshotURL = snapshotDir.appendingPathComponent("prompts.sqlite")
try migrated.snapshotDatabase(to: snapshotURL)
let snapshotStore = try LibraryStore(databaseURL: snapshotURL)
check(snapshotStore.prompts.count == migrated.prompts.count, "snapshot keeps prompts")
let snapshotVersion = try snapshotStore.database.query("PRAGMA user_version") { $0.int(0) }.first
check(snapshotVersion == 15, "snapshot keeps schema version")

// MARK: - 共享目录同步 v1

let syncDir = dir.appendingPathComponent("sync-test", isDirectory: true)
try FileManager.default.createDirectory(at: syncDir, withIntermediateDirectories: true)
let syncA = try LibraryStore(databaseURL: dir.appendingPathComponent("sync-a.sqlite"))
let syncB = try LibraryStore(databaseURL: dir.appendingPathComponent("sync-b.sqlite"))
let engineA = SyncEngine(store: syncA)
let engineB = SyncEngine(store: syncB)
let syncChannel = try engineA.configure(kind: "cloud", path: syncDir.path)
_ = try engineB.configure(kind: "tailscale", path: syncDir.path)
check(engineA.folderStatus(syncChannel) == .green, "有效同步目录显示绿色")
check(engineA.folderStatus(SyncChannel(id: syncChannel.id, kind: "cloud", path: dir.appendingPathComponent("missing-sync").path)) == .red,
      "丢失的同步目录显示红色")
let brokenV1Dir = syncDir.appendingPathComponent("PromptShelfSync/v1/events/test-peer", isDirectory: true)
try FileManager.default.createDirectory(at: brokenV1Dir, withIntermediateDirectories: true)
let brokenV1File = brokenV1Dir.appendingPathComponent("broken.json")
try Data("{".utf8).write(to: brokenV1File)
_ = try engineA.scan()
let brokenV1Items = try engineA.incoming()
check(brokenV1Items.contains { $0.status == "error" }, "损坏的同步文件显示异常")
try FileManager.default.removeItem(at: brokenV1File)
_ = try engineA.scan()
let repairedV1Items = try engineA.incoming()
check(!repairedV1Items.contains { $0.status == "error" }, "修复后重新检查会清除异常")
let sharedFolderID = try syncA.addFolder(name: "同步文件夹", parentID: nil)
let sharedPromptID = try syncA.createDraftPrompt(folderID: sharedFolderID)
_ = try syncA.saveDraft(promptID: sharedPromptID, title: "同步标题", body: "第一版正文", tags: "tag")
let firstSent = try engineA.scan()
check(firstSent.sent == 2, "同步发布文件夹和草稿")
let firstReceived = try engineB.scan()
check(firstReceived.received == 2, "另一设备收到两项变更")
check(syncB.prompts.isEmpty, "待处理变更未自动写入业务表")
let waitingItems = try engineB.incoming()
check(waitingItems.contains { $0.kind == "prompt" && $0.status == "waiting" }, "提示词等待引用的文件夹")
for item in try engineB.incoming().filter({ $0.kind == "folder" }) { try engineB.apply(item.id) }
let readyItems = try engineB.incoming()
check(readyItems.contains { $0.kind == "prompt" && $0.status == "ready" }, "文件夹应用后提示词可处理")
for item in try engineB.incoming().filter({ $0.kind == "prompt" }) { try engineB.apply(item.id) }
check(syncB.prompts.first?.body == "第一版正文" && syncB.folders.first?.name == "同步文件夹", "确认后导入草稿和文件夹")
let repeatedSync = try engineB.scan()
check(repeatedSync.sent == 0 && repeatedSync.received == 0, "重复扫描不会回传已应用内容")
_ = try syncA.saveDraft(promptID: sharedPromptID, title: "同步标题", body: "来自 A", tags: "tag")
let promptBID = syncB.prompts.first!.id
_ = try syncB.saveDraft(promptID: promptBID, title: "同步标题", body: "来自 B", tags: "tag")
_ = try engineA.scan()
_ = try engineB.scan()
let conflict = try engineB.incoming().first { $0.kind == "prompt" && $0.conflicts.contains("body") }
check(conflict != nil, "同一字段的离线修改显示冲突")
if let conflict { try engineB.apply(conflict.id, remoteFields: ["body"]) }
check(syncB.prompts.first?.body == "来自 A", "冲突可选择远端字段")
_ = try syncA.saveDraft(promptID: sharedPromptID, title: "A 的新标题", body: "来自 A", tags: "tag")
_ = try syncB.saveDraft(promptID: promptBID, title: "同步标题", body: "B 的新正文", tags: "tag")
_ = try engineA.scan()
_ = try engineB.scan()
try syncB.database.execute("UPDATE sync_inbox SET status = 'conflict', reason = '旧的冲突提示' WHERE kind = 'prompt' AND status = 'ready'")
if let independent = try engineB.incoming().first(where: { $0.kind == "prompt" }) {
    check(independent.conflicts.isEmpty, "不同字段的并发修改不算冲突")
    check(independent.status == "ready", "不同字段的并发修改可自动接收")
    check(independent.reason.isEmpty, "已解决的冲突不保留旧提示")
    try engineB.apply(independent.id)
}
check(syncB.prompts.first?.title == "A 的新标题" && syncB.prompts.first?.body == "B 的新正文", "无冲突字段合并后都保留")
_ = try syncA.saveDraft(promptID: sharedPromptID, title: "A 的新标题", body: "A 再次修改", tags: "tag")
_ = try engineA.scan()
_ = try engineB.scan()
if let rejected = try engineB.incoming().first(where: { $0.kind == "prompt" }) {
    try engineB.reject(rejected.id)
}
check(syncB.prompts.first?.body == "B 的新正文", "拒绝整项不改本地内容")
let rejectedSync = try engineB.scan()
check(rejectedSync.sent == 1, "拒绝后发布保留本地的解决事件")
let otherSyncDir = dir.appendingPathComponent("sync-other", isDirectory: true)
try FileManager.default.createDirectory(at: otherSyncDir, withIntermediateDirectories: true)
_ = try engineB.configure(kind: "cloud", path: otherSyncDir.path)
let switchedSync = try engineB.scan()
check(switchedSync.received == 0, "切换通道后不读取旧目录")

// MARK: - V2 内容对象与并发分叉

let reusedDir = dir.appendingPathComponent("sync-reused-id", isDirectory: true)
try FileManager.default.createDirectory(at: reusedDir, withIntermediateDirectories: true)
let reusedA = try LibraryStore(databaseURL: dir.appendingPathComponent("reused-a.sqlite"))
let reusedB = try LibraryStore(databaseURL: dir.appendingPathComponent("reused-b.sqlite"))
let reusedSender = SyncEngine(store: reusedA), reusedReceiver = SyncEngine(store: reusedB)
_ = try reusedSender.configure(kind: "cloud", path: reusedDir.path)
_ = try reusedReceiver.configure(kind: "cloud", path: reusedDir.path)
for kind in ["folder", "prompt", "branch", "revision"] {
    try reusedB.database.execute("INSERT INTO sync_objects(kind, local_id, object_id) VALUES (?, 1, ?)",
                                 [kind, UUID().uuidString.lowercased()])
}
let reusedFolder = try reusedA.addFolder(name: "重新导入", parentID: nil)
let reusedPrompt = try reusedA.createDraftPrompt(folderID: reusedFolder)
_ = try reusedA.saveDraft(promptID: reusedPrompt, title: "重新导入", body: "正文", tags: "")
_ = try reusedA.commit(promptID: reusedPrompt, versionName: "", note: "")
_ = try reusedSender.scanV2()
_ = try reusedReceiver.scanV2()
for kind in ["folder", "prompt", "graph"] {
    for item in try reusedReceiver.incomingV2().filter({ $0.kind == kind && $0.status == "ready" }) {
        try reusedReceiver.apply(item.id)
    }
}
check(reusedB.folders.first?.id == 2 && reusedB.prompts.first?.id == 2, "同步导入避开已删除对象的历史 ID")
try reusedB.loadRevisions(for: reusedB.prompts.first!.id)
check(reusedB.revisions.first?.id == 2 && reusedB.branches.first?.id == 2, "版本树导入避开历史 ID")
let reusedLocal = try LibraryStore(databaseURL: dir.appendingPathComponent("reused-local.sqlite"))
for kind in ["folder", "prompt", "branch", "revision"] {
    try reusedLocal.database.execute("INSERT INTO sync_objects(kind, local_id, object_id) VALUES (?, 1, ?)",
                                     [kind, UUID().uuidString.lowercased()])
}
let localFolder = try reusedLocal.addFolder(name: "本地新建", parentID: nil)
let localPrompt = try reusedLocal.createDraftPrompt(folderID: localFolder)
_ = try reusedLocal.saveDraft(promptID: localPrompt, title: "本地新建", body: "正文", tags: "")
let localRevision = try reusedLocal.commit(promptID: localPrompt, versionName: "", note: "")
check(localFolder == 2 && localPrompt == 2 && localRevision == 2, "本地新建也避开已删除对象的历史 ID")

let v2Dir = dir.appendingPathComponent("sync-v2", isDirectory: true)
try FileManager.default.createDirectory(at: v2Dir, withIntermediateDirectories: true)
let v2A = try LibraryStore(databaseURL: dir.appendingPathComponent("v2-a.sqlite"))
let v2B = try LibraryStore(databaseURL: dir.appendingPathComponent("v2-b.sqlite"))
let graphA = SyncEngine(store: v2A), graphB = SyncEngine(store: v2B)
_ = try graphA.configure(kind: "cloud", path: v2Dir.path)
_ = try graphB.configure(kind: "cloud", path: v2Dir.path)
let brokenV2Dir = v2Dir.appendingPathComponent("PromptShelfSync/v2/events/test-peer", isDirectory: true)
try FileManager.default.createDirectory(at: brokenV2Dir, withIntermediateDirectories: true)
let brokenV2File = brokenV2Dir.appendingPathComponent("broken.json")
try Data("{".utf8).write(to: brokenV2File)
_ = try graphA.scanV2()
let brokenV2Items = try graphA.incomingV2()
check(brokenV2Items.contains { $0.kind == "graph" && $0.status == "error" }, "损坏的版本树文件显示异常")
try FileManager.default.removeItem(at: brokenV2File)
_ = try graphA.scanV2()
let repairedV2Items = try graphA.incomingV2()
check(!repairedV2Items.contains { $0.kind == "graph" && $0.status == "error" }, "版本树文件修复后清除异常")
let graphPrompt = try v2A.createDraftPrompt(folderID: nil)
for number in 1...3 {
    _ = try v2A.saveDraft(promptID: graphPrompt, title: "版本对象", body: "正文 \(number)", tags: "")
    _ = try v2A.commit(promptID: graphPrompt, versionName: "v\(number)", note: "")
}
let v2First = try graphA.scanV2()
check(v2First.sent == 2, "三次提交一次扫描只发布草稿和树头")
let objectDir = v2Dir.appendingPathComponent("PromptShelfSync/v2/objects")
func objectCount() throws -> Int {
    guard let enumerator = FileManager.default.enumerator(at: objectDir, includingPropertiesForKeys: nil) else { return 0 }
    return enumerator.allObjects.compactMap { $0 as? URL }.filter { $0.pathExtension == "json" }.count
}
let firstObjectCount = try objectCount()
check(firstObjectCount == 4, "三个版本节点和一个树对象")
_ = try graphB.scanV2()
for item in try graphB.incomingV2().filter({ $0.kind == "prompt" }) { try graphB.apply(item.id) }
for item in try graphB.incomingV2().filter({ $0.kind == "graph" }) { try graphB.apply(item.id) }
let graphPromptB = v2B.prompts.first!.id
try v2B.loadRevisions(for: graphPromptB)
check(v2B.revisions.count == 3 && v2B.branches.count == 1, "V2 首次导入保留版本和主分支")
let importedRescan = try graphB.scanV2()
check(importedRescan.sent == 0, "导入后不回传相同对象")
_ = try v2A.saveDraft(promptID: graphPrompt, title: "版本对象", body: "来自 A", tags: "")
_ = try v2A.commit(promptID: graphPrompt, versionName: "v4a", note: "")
let incrementalScan = try graphA.scanV2()
check(incrementalScan.sent == 2, "A 新提交产生草稿和树头")
let secondObjectCount = try objectCount()
check(secondObjectCount == 6, "新提交只增加版本对象和树对象")
_ = try v2B.saveDraft(promptID: graphPromptB, title: "版本对象", body: "来自 B", tags: "")
_ = try v2B.commit(promptID: graphPromptB, versionName: "v4b", note: "")
_ = try graphB.scanV2()
let divergedGraph = try graphB.incomingV2().first { $0.kind == "graph" }!
check(divergedGraph.status == "conflict", "不同版本节点并发提交也需确认")
try graphB.apply(divergedGraph.id)
try v2B.loadRevisions(for: graphPromptB)
check(v2B.revisions.count == 5 && v2B.branches.count == 2, "并发提交保留两个版本和分叉")

let deletionDir = dir.appendingPathComponent("sync-v2-deletion", isDirectory: true)
try FileManager.default.createDirectory(at: deletionDir, withIntermediateDirectories: true)
let deletionA = try LibraryStore(databaseURL: dir.appendingPathComponent("deletion-a.sqlite"))
let deletionB = try LibraryStore(databaseURL: dir.appendingPathComponent("deletion-b.sqlite"))
let deletionEngineA = SyncEngine(store: deletionA), deletionEngineB = SyncEngine(store: deletionB)
_ = try deletionEngineA.configure(kind: "cloud", path: deletionDir.path)
_ = try deletionEngineB.configure(kind: "cloud", path: deletionDir.path)
let deletionPrompt = try deletionA.createDraftPrompt(folderID: nil)
let deletionRevision = try deletionA.commit(promptID: deletionPrompt, versionName: "v1", note: "")
_ = try deletionEngineA.scanV2()
_ = try deletionEngineB.scanV2()
for _ in 0..<10 {
    guard let ready = try deletionEngineB.incomingV2().first(where: { $0.status == "ready" }) else { break }
    try deletionEngineB.apply(ready.id)
}
let deletionInitialCount = try deletionB.database.query("SELECT COUNT(*) FROM revisions") { $0.int(0) }.first ?? -1
check(deletionInitialCount == 1, "删除测试先导入一个版本节点")
try deletionA.database.transaction {
    try deletionA.database.execute("UPDATE branches SET tip_id = NULL WHERE prompt_id = ?", [String(deletionPrompt)])
    try deletionA.database.execute("UPDATE prompts SET base_revision_id = NULL WHERE id = ?", [String(deletionPrompt)])
    try deletionA.database.execute("DELETE FROM revisions WHERE id = ?", [String(deletionRevision)])
}
_ = try deletionEngineA.scanV2()
_ = try deletionEngineB.scanV2()
let remoteDeletion = try deletionEngineB.incomingV2().first(where: { $0.kind == "graph" && $0.status == "ready" })
check(remoteDeletion != nil, "版本节点删除可自动接收")
try deletionEngineB.apply(remoteDeletion!.id)
let deletionRemoteCount = try deletionB.database.query("SELECT COUNT(*) FROM revisions") { $0.int(0) }.first ?? -1
check(deletionRemoteCount == 0, "版本节点删除真实写入接收端")
for _ in 0..<10 {
    let first = try deletionEngineA.scanV2()
    let second = try deletionEngineB.scanV2()
    check(first.sent == 0, "删除后 Mac 不重复发布")
    check(second.sent == 0, "删除后接收端不回传旧节点")
}
let deletionBranch = try deletionA.database.query("SELECT id FROM branches WHERE prompt_id = ?", [String(deletionPrompt)]) { $0.int(0) }.first!
try deletionA.database.transaction {
    try deletionA.database.execute("INSERT INTO revisions(id, prompt_id, number, title, body, tags, created_at, branch_id, version_name) VALUES (?, ?, 1, '删除测试', '恢复正文', '', 0, ?, 'v1')", [String(deletionRevision), String(deletionPrompt), String(deletionBranch)])
    try deletionA.database.execute("UPDATE branches SET tip_id = ? WHERE id = ?", [String(deletionRevision), String(deletionBranch)])
    try deletionA.database.execute("UPDATE prompts SET base_revision_id = ? WHERE id = ?", [String(deletionRevision), String(deletionPrompt)])
}
_ = try deletionEngineA.scanV2()
_ = try deletionEngineB.scanV2()
let remoteRestore = try deletionEngineB.incomingV2().first(where: { $0.kind == "graph" && $0.status == "ready" })
check(remoteRestore != nil, "删除后的节点恢复可接收")
try deletionEngineB.apply(remoteRestore!.id)
let restoredCount = try deletionB.database.query("SELECT COUNT(*) FROM revisions WHERE body = '恢复正文'") { $0.int(0) }.first ?? -1
check(restoredCount == 1, "保留历史映射的节点能真实恢复")
for _ in 0..<10 {
    let first = try deletionEngineA.scanV2()
    let second = try deletionEngineB.scanV2()
    check(first.sent == 0 && second.sent == 0, "恢复后双端不回传旧快照")
}
let bRevision = try deletionB.database.query("SELECT id FROM revisions WHERE body = '恢复正文'") { $0.int(0) }.first!
try deletionB.database.execute("UPDATE revisions SET body = 'B 离线编辑' WHERE id = ?", [String(bRevision)])
try deletionA.database.transaction {
    try deletionA.database.execute("UPDATE branches SET tip_id = NULL WHERE prompt_id = ?", [String(deletionPrompt)])
    try deletionA.database.execute("UPDATE prompts SET base_revision_id = NULL WHERE id = ?", [String(deletionPrompt)])
    try deletionA.database.execute("DELETE FROM revisions WHERE id = ?", [String(deletionRevision)])
}
_ = try deletionEngineA.scanV2()
_ = try deletionEngineB.scanV2()
let deleteEdit = try deletionEngineB.incomingV2().first(where: { $0.kind == "graph" && $0.status == "conflict" && !$0.conflicts.isEmpty })
check(deleteEdit?.conflicts.first.flatMap { deleteEdit?.remote?[$0] } == "已删除", "删除与编辑并发时展示节点冲突")
try deletionEngineB.apply(deleteEdit!.id, remoteFields: Set(deleteEdit!.conflicts))
let aEditConflict = try deletionEngineA.scanV2()
check(aEditConflict.received > 0, "删除端看到另一台设备的离线编辑")
let editDelete = try deletionEngineA.incomingV2().first(where: { $0.kind == "graph" && $0.status == "conflict" && !$0.conflicts.isEmpty })
check(editDelete != nil, "编辑与删除并发时保留本机删除选项")
try deletionEngineA.apply(editDelete!.id)
for _ in 0..<20 {
    _ = try deletionEngineA.scanV2()
    _ = try deletionEngineB.scanV2()
    for engine in [deletionEngineA, deletionEngineB] {
        for item in try engine.incomingV2().filter({ $0.kind == "graph" && $0.status == "ready" }) {
            try engine.apply(item.id)
        }
    }
}
for (store, engine) in [(deletionA, deletionEngineA), (deletionB, deletionEngineB)] {
    let revisions = try store.database.query("SELECT COUNT(*) FROM revisions") { $0.int(0) }.first ?? -1
    let branches = try store.database.query("SELECT COUNT(*) FROM branches") { $0.int(0) }.first ?? -1
    check(revisions == 0 && branches == 1, "并发删除合并后不产生多余版本或分支")
    let scan = try engine.scanV2()
    check(scan.sent == 0, "并发删除合并后不再回传")
}

let conflictDir = dir.appendingPathComponent("sync-v2-conflict", isDirectory: true)
try FileManager.default.createDirectory(at: conflictDir, withIntermediateDirectories: true)
let conflictA = try LibraryStore(databaseURL: dir.appendingPathComponent("v2-conflict-a.sqlite"))
let conflictB = try LibraryStore(databaseURL: dir.appendingPathComponent("v2-conflict-b.sqlite"))
let conflictEngineA = SyncEngine(store: conflictA), conflictEngineB = SyncEngine(store: conflictB)
_ = try conflictEngineA.configure(kind: "cloud", path: conflictDir.path)
_ = try conflictEngineB.configure(kind: "cloud", path: conflictDir.path)
let conflictPromptA = try conflictA.createDraftPrompt(folderID: nil)
_ = try conflictA.saveDraft(promptID: conflictPromptA, title: "版本冲突", body: "共同正文", tags: "")
_ = try conflictA.commit(promptID: conflictPromptA, versionName: "共同版本", note: "")
_ = try conflictEngineA.scanV2()
_ = try conflictEngineB.scanV2()
for item in try conflictEngineB.incomingV2().filter({ $0.kind == "prompt" }) { try conflictEngineB.apply(item.id) }
for item in try conflictEngineB.incomingV2().filter({ $0.kind == "graph" }) { try conflictEngineB.apply(item.id) }
let conflictPromptB = conflictB.prompts.first!.id
try conflictA.loadRevisions(for: conflictPromptA)
try conflictB.loadRevisions(for: conflictPromptB)
let sharedARevision = conflictA.revisions.first!.id, sharedBRevision = conflictB.revisions.first!.id
try conflictA.renameRevision(promptID: conflictPromptA, revisionID: sharedARevision, name: "A 版本名")
try conflictB.renameRevision(promptID: conflictPromptB, revisionID: sharedBRevision, name: "B 版本名")
_ = try conflictEngineA.scanV2()
_ = try conflictEngineB.scanV2()
let graphConflict = try conflictEngineB.incomingV2().first { $0.kind == "graph" && !$0.conflicts.isEmpty }
check(graphConflict != nil && graphConflict?.status == "conflict", "同一版本节点并发修改显示冲突")
if let graphConflict, let field = graphConflict.conflicts.first {
    check(graphConflict.local?[field]?.contains("B 版本名") == true && graphConflict.remote?[field]?.contains("A 版本名") == true,
          "版本节点冲突展示本地和远端内容")
    try conflictEngineB.apply(graphConflict.id, remoteFields: [field])
    try conflictB.loadRevisions(for: conflictPromptB)
    check(conflictB.revisions.first { $0.id == sharedBRevision }?.versionName == "A 版本名", "冲突可选远端版本节点")
}

let metadataDir = dir.appendingPathComponent("sync-metadata-version", isDirectory: true)
try FileManager.default.createDirectory(at: metadataDir, withIntermediateDirectories: true)
let metadataA = try LibraryStore(databaseURL: dir.appendingPathComponent("metadata-a.sqlite"))
let metadataB = try LibraryStore(databaseURL: dir.appendingPathComponent("metadata-b.sqlite"))
let metadataEngineA = SyncEngine(store: metadataA), metadataEngineB = SyncEngine(store: metadataB)
_ = try metadataEngineA.configure(kind: "cloud", path: metadataDir.path)
_ = try metadataEngineB.configure(kind: "cloud", path: metadataDir.path)
let metadataPromptA = try metadataA.createDraftPrompt(folderID: nil)
_ = try metadataA.saveDraft(promptID: metadataPromptA, title: "说明与版本", body: "起点", tags: "")
_ = try metadataA.commit(promptID: metadataPromptA, versionName: "v1", note: "")
_ = try metadataEngineA.scanV2()
_ = try metadataEngineB.scanV2()
for _ in 0..<10 {
    guard let ready = try metadataEngineB.incomingV2().first(where: { $0.status == "ready" }) else { break }
    try metadataEngineB.apply(ready.id)
}
let metadataPromptB = metadataB.prompts.first!.id
try metadataA.saveMetadata(promptID: metadataPromptA, summary: "A 的简介", author: "")
_ = try metadataB.saveDraft(promptID: metadataPromptB, title: "说明与版本", body: "B 的正文", tags: "")
_ = try metadataB.commit(promptID: metadataPromptB, versionName: "v2", note: "")
_ = try metadataEngineA.scanV2()
_ = try metadataEngineB.scanV2()
let metadataReady = try metadataEngineB.incomingV2().first(where: { $0.kind == "prompt" })
check(metadataReady?.status == "ready" && metadataReady?.conflicts.isEmpty == true, "独立简介修改不阻挡版本提交")
try metadataEngineB.apply(metadataReady!.id)
check(metadataB.prompts.first?.summary == "A 的简介" && metadataB.prompts.first?.body == "B 的正文", "简介与正文自动合并")
for item in try metadataEngineA.incomingV2().filter({ $0.kind == "prompt" && $0.status == "ready" }) { try metadataEngineA.apply(item.id) }
_ = try metadataEngineA.scanV2()
for item in try metadataEngineA.incomingV2().filter({ $0.kind == "prompt" && $0.status == "ready" }) { try metadataEngineA.apply(item.id) }
let metadataGraph = try metadataEngineA.incomingV2().first(where: { $0.kind == "graph" })
check(metadataGraph?.status == "ready", "简介差异不要求人工确认版本树：\(metadataGraph?.status ?? "nil") \(metadataGraph?.reason ?? "nil") \(metadataGraph?.conflicts ?? [])")
try metadataEngineA.apply(metadataGraph!.id)
for _ in 0..<20 {
    for engine in [metadataEngineA, metadataEngineB] {
        _ = try engine.scanV2()
        for _ in 0..<10 {
            let incoming = try engine.incomingV2()
            check(!incoming.contains(where: { $0.status == "conflict" || $0.status == "error" }), "独立简介和版本变化不需人工确认")
            guard let ready = incoming.first(where: { $0.status == "ready" }) else { break }
            try engine.apply(ready.id)
        }
    }
}
for (engine, store, promptID) in [(metadataEngineA, metadataA, metadataPromptA), (metadataEngineB, metadataB, metadataPromptB)] {
    let result = try engine.scanV2()
    check(result.sent == 0, "独立简介和版本变化已收敛")
    check(store.prompts.first?.summary == "A 的简介" && store.prompts.first?.body == "B 的正文", "两端保留简介和正文")
    try store.loadRevisions(for: promptID)
    check(store.revisions.count == 2, "两端保留两个版本")
}

let sequenceDir = dir.appendingPathComponent("sync-v2-sequence", isDirectory: true)
try FileManager.default.createDirectory(at: sequenceDir, withIntermediateDirectories: true)
let sequenceA = try LibraryStore(databaseURL: dir.appendingPathComponent("v2-sequence-a.sqlite"))
let sequenceB = try LibraryStore(databaseURL: dir.appendingPathComponent("v2-sequence-b.sqlite"))
let sequenceEngineA = SyncEngine(store: sequenceA), sequenceEngineB = SyncEngine(store: sequenceB)
_ = try sequenceEngineA.configure(kind: "cloud", path: sequenceDir.path)
_ = try sequenceEngineB.configure(kind: "cloud", path: sequenceDir.path)
let sequencePrompt = try sequenceA.createDraftPrompt(folderID: nil)
for number in 1...2 {
    _ = try sequenceA.saveDraft(promptID: sequencePrompt, title: "顺序测试", body: "第 \(number) 版", tags: "")
    _ = try sequenceA.commit(promptID: sequencePrompt, versionName: "v\(number)", note: "")
    _ = try sequenceEngineA.scanV2()
}
_ = try sequenceEngineB.scanV2()
for item in try sequenceEngineB.incomingV2().filter({ $0.kind == "prompt" && $0.status == "ready" }) { try sequenceEngineB.apply(item.id) }
let waitingSequence = try sequenceEngineB.incomingV2().filter { $0.kind == "graph" && $0.status == "waiting" }
check(waitingSequence.count == 1, "后续树事件等待前置事件")
for _ in 1...3 {
    let ready = try sequenceEngineB.incomingV2().first { $0.status == "ready" }
    check(ready != nil, "草稿和版本树事件按依赖顺序可处理")
    if let ready { try sequenceEngineB.apply(ready.id) }
}
try sequenceB.loadRevisions(for: sequenceB.prompts.first!.id)
check(sequenceB.revisions.count == 2 && sequenceB.branches.count == 1, "连续事件导入后树完整")

let cleanupDir = dir.appendingPathComponent("sync-v3-cleanup", isDirectory: true)
try FileManager.default.createDirectory(at: cleanupDir, withIntermediateDirectories: true)
let cleanupA = try LibraryStore(databaseURL: dir.appendingPathComponent("cleanup-a.sqlite"))
let cleanupB = try LibraryStore(databaseURL: dir.appendingPathComponent("cleanup-b.sqlite"))
let cleanupEngineA = SyncEngine(store: cleanupA), cleanupEngineB = SyncEngine(store: cleanupB)
_ = try cleanupEngineA.configure(kind: "cloud", path: cleanupDir.path)
_ = try cleanupEngineB.configure(kind: "cloud", path: cleanupDir.path)
let cleanupPrompt = try cleanupA.createDraftPrompt(folderID: nil)
_ = try cleanupEngineA.scanV2()
_ = try cleanupEngineB.scanV2()
for _ in 1...2 {
    if let ready = try cleanupEngineB.incomingV2().first(where: { $0.status == "ready" }) { try cleanupEngineB.apply(ready.id) }
}
for number in 1...3 {
    _ = try cleanupA.saveDraft(promptID: cleanupPrompt, title: "清理测试", body: "第 \(number) 次", tags: "")
    _ = try cleanupEngineA.scanV2()
}
_ = try cleanupEngineB.scanV2()
for _ in 1...3 {
    if let ready = try cleanupEngineB.incomingV2().first(where: { $0.status == "ready" }) { try cleanupEngineB.apply(ready.id) }
}
for _ in 1...5 { _ = try cleanupEngineA.scanV2(); _ = try cleanupEngineB.scanV2() }
let cleanupEvents = cleanupDir.appendingPathComponent("PromptShelfSync/v1/events")
let remainingEvents = (FileManager.default.enumerator(at: cleanupEvents, includingPropertiesForKeys: nil)?.allObjects ?? [])
    .compactMap { $0 as? URL }.filter { $0.pathExtension == "json" }
check(remainingEvents.count == 1, "双端确认后只保留最新草稿事件")
let cleanupC = try LibraryStore(databaseURL: dir.appendingPathComponent("cleanup-c.sqlite"))
let cleanupEngineC = SyncEngine(store: cleanupC)
_ = try cleanupEngineC.configure(kind: "cloud", path: cleanupDir.path)
_ = try cleanupEngineC.scanV2()
for _ in 1...2 {
    if let ready = try cleanupEngineC.incomingV2().first(where: { $0.status == "ready" }) { try cleanupEngineC.apply(ready.id) }
}
check(cleanupC.prompts.first?.body == "第 3 次", "新设备可从清理后的检查点恢复")

if let crossRoot = ProcessInfo.processInfo.environment["PROMPTSHELF_CROSS_SYNC_DIR"] {
    let root = URL(fileURLWithPath: crossRoot, isDirectory: true)
    let shared = root.appendingPathComponent("transport", isDirectory: true)
    try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
    let mode = ProcessInfo.processInfo.environment["PROMPTSHELF_CROSS_SYNC_MODE"]
    let macStore = try LibraryStore(databaseURL: root.appendingPathComponent("mac.sqlite"),
                                    seedExampleData: mode == "complex-publish" || mode == "complex-v2-publish")
    let macEngine = SyncEngine(store: macStore)
    _ = try macEngine.configure(kind: "cloud", path: shared.path)
    if mode == "complex-v2-publish" {
        let weekly = macStore.prompts.first { $0.title == "周报生成" }!
        try macStore.loadRevisions(for: weekly.id)
        check(macStore.revisions.count == 15 && macStore.branches.count == 4 && macStore.foldGroups.count == 2,
              "V2 复杂树测试数据完整")
        let result = try macEngine.scanV2()
        check(result.sent == 5, "V2 发布两条提示词版本树")
    } else if mode == "complex-publish" {
        let weekly = macStore.prompts.first { $0.title == "周报生成" }!
        try macStore.loadRevisions(for: weekly.id)
        check(macStore.revisions.count == 15 && macStore.branches.count == 4 && macStore.foldGroups.count == 2,
              "复杂树包含 15 个节点、4 条分支和 2 个折叠组")
        check(macStore.revisions.contains { $0.archived } && macStore.revisions.contains { $0.mergedFromID != nil } &&
              macStore.revisions.contains { $0.locked }, "复杂树包含灰色、合并和上锁节点")
        let first = try macEngine.scan()
        check(first.sent == 3, "复杂树初次发布只产生文件夹和两条提示词变更")
        let originalFold = macStore.foldGroups.first!
        try macStore.unfold(originalFold.id, promptID: weekly.id)
        let unfolded = try macEngine.scan()
        check(unfolded.sent == 0, "解除折叠只改版本树，不发布草稿变更")
        try macStore.fold(promptID: weekly.id, ids: [originalFold.firstID, originalFold.lastID])
        let refolded = try macEngine.scan()
        check(refolded.sent == 0 && macStore.foldGroups.count == 2, "重新折叠也不发布草稿变更")
        let choices = macStore.revisions.filter { !$0.archived && !$0.locked && !$0.pending && $0.body != weekly.body }
        check(choices.count >= 2 && choices.first!.body != choices.last!.body, "复杂树有两个可切换的不同节点")
        for revision in [choices.first!, choices.last!] {
            try macStore.checkout(promptID: weekly.id, revisionID: revision.id)
            let result = try macEngine.scan()
            check(result.sent == 1, "切换工作节点后只发布最新草稿")
            check(macStore.revisions.count == 15 && macStore.branches.count == 4 && macStore.foldGroups.count == 2,
                  "重复发布不改变复杂版本树")
        }
        let unchanged = try macEngine.scan()
        check(unchanged.sent == 0, "复杂树未变化时不重复生成事件")
    } else if mode == "multi-publish" {
        let sequential = try macStore.createDraftPrompt(folderID: nil)
        for number in 1...3 {
            _ = try macStore.saveDraft(promptID: sequential, title: "逐次发布", body: "第\(number)稿", tags: "")
            _ = try macStore.commit(promptID: sequential, versionName: "v\(number)", note: "第\(number)次提交")
            let result = try macEngine.scan()
            check(result.sent == 1, "逐次提交后每次扫描发布一份变更")
        }
        let batched = try macStore.createDraftPrompt(folderID: nil)
        for number in 1...3 {
            _ = try macStore.saveDraft(promptID: batched, title: "集中发布", body: "第\(number)稿", tags: "")
            _ = try macStore.commit(promptID: batched, versionName: "v\(number)", note: "第\(number)次提交")
        }
        let result = try macEngine.scan()
        check(result.sent == 1, "多次提交后只扫描一次发布一份变更")
        let revisions = try macStore.database.query("SELECT COUNT(*) FROM revisions WHERE prompt_id = ?", [String(sequential)]) { $0.int(0) }.first
        check(revisions == 3, "发布不删除 Mac 版本树")
    } else if mode == "multi-conflict" {
        let sequential = macStore.prompts.first { $0.title == "逐次发布" }!.id
        _ = try macStore.saveDraft(promptID: sequential, title: "逐次发布", body: "Mac 离线修改", tags: "")
        _ = try macStore.commit(promptID: sequential, versionName: "v4", note: "Mac 冲突修改")
        let result = try macEngine.scan()
        check(result.sent == 1, "Mac 冲突修改发布一份变更")
        let revisions = try macStore.database.query("SELECT COUNT(*) FROM revisions WHERE prompt_id = ?", [String(sequential)]) { $0.int(0) }.first
        check(revisions == 4, "再次发布后 Mac 版本树保留四个节点")
    } else if mode == "verify" {
        _ = try macEngine.scan()
        for item in try macEngine.incoming().filter({ $0.kind == "prompt" }) {
            try macEngine.apply(item.id)
        }
        check(macStore.prompts.first?.body == "来自 Go", "Go 变更返回 Mac")
    } else {
        let folderID = try macStore.addFolder(name: "跨平台文件夹", parentID: nil)
        let promptID = try macStore.createDraftPrompt(folderID: folderID)
        _ = try macStore.saveDraft(promptID: promptID, title: "跨平台提示词", body: "来自 Swift", tags: "sync")
        _ = try macEngine.scan()
    }
}

// MARK: - 导出可读提示词文件

let exportRoot = dir.appendingPathComponent("export", isDirectory: true)
try? FileManager.default.removeItem(at: exportRoot)
let exportFolder = Folder(id: 1, parentID: nil, name: "Work", deletedAt: nil, trashRootID: nil)
let nestedFolder = Folder(id: 2, parentID: 1, name: "Nested", deletedAt: nil, trashRootID: nil)
let exportPrompt = Prompt(id: 7, folderID: 1, title: "A/B", body: "正文第一行\n第二行", tags: "a, b",
                          version: 3, updatedAt: Date(timeIntervalSince1970: 100), branchID: 1, baseID: 1,
                          deletedAt: nil, placeholderStyles: [], trashFolderID: nil,
                          summary: "摘要", author: "作者")
let exportResult = try PromptExporter.export(folders: [exportFolder, nestedFolder],
                                             prompts: [exportPrompt], to: exportRoot)
check(exportResult.promptCount == 1 && exportResult.folderCount == 2, "export summary")
let exportedFile = exportRoot.appendingPathComponent("Work/A-B.md")
check(FileManager.default.fileExists(atPath: exportedFile.path), "export creates nested markdown")
let exportedText = try String(contentsOf: exportedFile, encoding: .utf8)
check(exportedText.contains("title: \"A/B\""), "export front matter title")
check(exportedText.contains("tags: [\"a\", \"b\"]"), "export tags array")
check(exportedText.contains("正文第一行\n第二行"), "export body")
check(FileManager.default.fileExists(atPath: exportRoot.appendingPathComponent("Work/Nested").path),
      "export creates empty folders")

// MARK: - 本轮修复的回归测试

// 垃圾桶批次：先删子文件夹，再删父文件夹，子项必须仍能单独恢复。
let trashDir = FileManager.default.temporaryDirectory.appendingPathComponent("PSTrash-\(UUID())")
defer { try? FileManager.default.removeItem(at: trashDir) }
let trashStore = try LibraryStore(databaseURL: trashDir.appendingPathComponent("p.sqlite"))
let parent = try trashStore.addFolder(name: "父", parentID: nil)
let child = try trashStore.addFolder(name: "子", parentID: parent)
let inside = try trashStore.createDraftPrompt(folderID: child, defaultTitle: "子里的提示词")
try trashStore.saveDraft(promptID: inside, title: "子里的提示词", body: "x", tags: "")
try trashStore.trashFolder(child)
try trashStore.trashFolder(parent)
check(trashStore.trashedFolders.first { $0.id == child }?.trashRootID == child,
      "再次删除父文件夹不会改写子文件夹的批次")
do {
    try trashStore.restoreFolder(child)
    check(!trashStore.trashedFolders.contains { $0.id == child }, "子文件夹仍可单独恢复")
} catch {
    check(false, "子文件夹仍可单独恢复（\(error.localizedDescription)）")
}

// 首个版本不允许变灰 / 彻底删除：否则 base 变 NULL，再提交会多出一个根。
let rootDir = FileManager.default.temporaryDirectory.appendingPathComponent("PSRoot-\(UUID())")
defer { try? FileManager.default.removeItem(at: rootDir) }
let rootStore = try LibraryStore(databaseURL: rootDir.appendingPathComponent("p.sqlite"))
let rootPrompt = try rootStore.createDraftPrompt(folderID: nil, defaultTitle: "只有一版")
try rootStore.saveDraft(promptID: rootPrompt, title: "只有一版", body: "第一版", tags: "")
let firstVersion = try rootStore.commit(promptID: rootPrompt, versionName: "v1", note: "初稿")
do {
    try rootStore.archive(firstVersion, promptID: rootPrompt)
    check(false, "首个版本不能变为灰色节点")
} catch StoreError.invalidInput {
    check(true, "首个版本不能变为灰色节点")
}
try rootStore.saveDraft(promptID: rootPrompt, title: "只有一版", body: "第二版", tags: "")
_ = try rootStore.commit(promptID: rootPrompt, versionName: "v2", note: "再提交")
try rootStore.loadRevisions(for: rootPrompt)
check(rootStore.revisions.filter { $0.parentID == nil }.count == 1, "提交后仍然只有一个根")

// 从已有编组里抽卡再组队：不能留下单卡编组，也不能把没选中的成员踢出去。
var splitGroupBoard = WorkbenchState()
let spA = splitGroupBoard.add(defaultName: "A")
let spC = splitGroupBoard.add(defaultName: "C")
let spD = splitGroupBoard.add(defaultName: "D")
let spE = splitGroupBoard.add(defaultName: "E")
_ = splitGroupBoard.groupCards([spA, spC, spD])
_ = splitGroupBoard.groupCards([spC, spE])
check(!splitGroupBoard.cards.contains { card in
    guard let groupID = card.groupID else { return false }
    return splitGroupBoard.cards.filter { $0.groupID == groupID }.count < 2
}, "不存在只剩一张卡片的编组")
check(splitGroupBoard.cards.first { $0.id == spD }?.groupID != nil, "没被选中的成员留在原编组")

// 表格单元格拆列必须被识别为改动。
let tableResult = TextDiff.compare(old: "| 甲 | 乙 |", new: "| 甲乙 |")
check(tableResult.rows.contains { $0.status != .same }, "表格拆列变化会被识别")

// 导出：大小写不同的同名标题不能互相覆盖。
let exportDir = FileManager.default.temporaryDirectory.appendingPathComponent("PSExport-\(UUID())")
defer { try? FileManager.default.removeItem(at: exportDir) }
func makePrompt(_ id: Int, _ title: String, _ body: String) -> Prompt {
    Prompt(id: id, folderID: nil, title: title, body: body, tags: "", version: 1,
           updatedAt: Date(), branchID: nil, baseID: nil, deletedAt: nil,
           placeholderStyles: [], trashFolderID: nil, summary: "", author: "")
}
let caseExport = try PromptExporter.export(folders: [], prompts: [
    makePrompt(1, "Test", "第一条"), makePrompt(2, "test", "第二条")
], to: exportDir)
let exportedFiles = try FileManager.default.contentsOfDirectory(atPath: exportDir.path)
check(caseExport.promptCount == exportedFiles.count, "导出文件数与磁盘一致（大小写同名不覆盖）")

// 多窗格 / 跨提示词保存：虚节点正文要跟着草稿走。
let pendingDir = FileManager.default.temporaryDirectory.appendingPathComponent("PSPending-\(UUID())")
defer { try? FileManager.default.removeItem(at: pendingDir) }
let pendingStore = try LibraryStore(databaseURL: pendingDir.appendingPathComponent("p.sqlite"))
let promptA = try pendingStore.createDraftPrompt(folderID: nil, defaultTitle: "A")
try pendingStore.saveDraft(promptID: promptA, title: "A", body: "第一版", tags: "")
_ = try pendingStore.commit(promptID: promptA, versionName: "v1", note: "初稿")
_ = try pendingStore.newBranch(promptID: promptA, from: pendingStore.revisions.first!.id, name: "试验")
let promptB = try pendingStore.createDraftPrompt(folderID: nil, defaultTitle: "B")
try pendingStore.loadRevisions(for: promptB)
try pendingStore.saveDraft(promptID: promptA, title: "A", body: "改过的内容", tags: "")
try pendingStore.loadRevisions(for: promptA)
check(pendingStore.revisions.first { $0.pending }?.body == "改过的内容", "跨提示词保存时虚节点同步更新")

// 导出：大小写不同的同级文件夹必须分开，不能合并成一个目录。
let caseFolderDir = FileManager.default.temporaryDirectory.appendingPathComponent("PSFolderCase-\(UUID())")
defer { try? FileManager.default.removeItem(at: caseFolderDir) }
let upperFolder = Folder(id: 1, parentID: nil, name: "Work", deletedAt: nil, trashRootID: nil)
let lowerFolder = Folder(id: 2, parentID: nil, name: "work", deletedAt: nil, trashRootID: nil)
let caseFolderResult = try PromptExporter.export(
    folders: [upperFolder, lowerFolder],
    prompts: [makePrompt(1, "甲", "内容甲"), makePrompt(2, "乙", "内容乙")].enumerated().map { index, prompt in
        Prompt(id: prompt.id, folderID: index + 1, title: prompt.title, body: prompt.body, tags: "",
               version: prompt.version, updatedAt: prompt.updatedAt, branchID: nil, baseID: nil,
               deletedAt: nil, placeholderStyles: [], trashFolderID: nil, summary: "", author: "")
    },
    to: caseFolderDir)
let caseFolderItems = try FileManager.default.contentsOfDirectory(atPath: caseFolderDir.path)
    .filter { name in
        (try? FileManager.default.attributesOfItem(atPath: caseFolderDir.path + "/" + name)[.type] as? FileAttributeType) == .typeDirectory
    }
check(caseFolderResult.folderCount == caseFolderItems.count,
      "大小写不同的同级文件夹导出后是两个目录（声明 \(caseFolderResult.folderCount)，实际 \(caseFolderItems.count)）")

// 覆盖已有目标库时的备份：内容要换掉，旧 WAL 不能残留，临时文件不能留下。
let backupDir = FileManager.default.temporaryDirectory.appendingPathComponent("PSBackup-\(UUID())")
defer { try? FileManager.default.removeItem(at: backupDir) }
try? FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
let backupSource = try LibraryStore(databaseURL: backupDir.appendingPathComponent("src.sqlite"))
let backupPrompt = try backupSource.createDraftPrompt(folderID: nil, defaultTitle: "备份验证")
try backupSource.saveDraft(promptID: backupPrompt, title: "备份验证", body: "内容", tags: "")
_ = try backupSource.commit(promptID: backupPrompt, versionName: "v1", note: "1")
let backupTargetDir = backupDir.appendingPathComponent("existing", isDirectory: true)
try FileManager.default.createDirectory(at: backupTargetDir, withIntermediateDirectories: true)
let backupTarget = backupTargetDir.appendingPathComponent("prompts.sqlite")
do {
    let stale = try LibraryStore(databaseURL: backupTarget)
    _ = try stale.createDraftPrompt(folderID: nil, defaultTitle: "旧目标")
    try stale.loadRevisions(for: nil)
}
try backupSource.snapshotDatabase(to: backupTarget)
// 打开目标库会再生成 WAL，所以必须在重新打开之前检查旧日志有没有残留。
check(!FileManager.default.fileExists(atPath: backupTarget.path + "-wal"), "覆盖后旧 WAL 已清理")
let backupLeftovers = try FileManager.default.contentsOfDirectory(atPath: backupTargetDir.path)
check(!backupLeftovers.contains { $0.hasPrefix(".backup-") }, "备份临时文件已清理")
let backupReopened = try LibraryStore(databaseURL: backupTarget)
check(backupReopened.prompts.count == 1 && backupReopened.prompts.first?.title == "备份验证",
      "备份覆盖已有目标库后内容是新的")

// 旧库的版本号有空洞时，迁移后的 next_number 必须跳过空洞，否则提交必撞唯一约束。
let holesDir = FileManager.default.temporaryDirectory.appendingPathComponent("PSHoles-\(UUID())")
defer { try? FileManager.default.removeItem(at: holesDir) }
try? FileManager.default.createDirectory(at: holesDir, withIntermediateDirectories: true)
let holesURL = holesDir.appendingPathComponent("old.sqlite")
var holesDB: OpaquePointer?
check(sqlite3_open(holesURL.path, &holesDB) == SQLITE_OK, "创建带空洞的旧库")
let holesSQL = """
CREATE TABLE folders (id INTEGER PRIMARY KEY, parent_id INTEGER, name TEXT NOT NULL);
CREATE TABLE prompts (id INTEGER PRIMARY KEY, folder_id INTEGER);
CREATE TABLE revisions (id INTEGER PRIMARY KEY, prompt_id INTEGER NOT NULL, number INTEGER NOT NULL, title TEXT NOT NULL, body TEXT NOT NULL, tags TEXT NOT NULL DEFAULT '', created_at REAL NOT NULL, UNIQUE(prompt_id, number));
INSERT INTO prompts(id) VALUES (1);
INSERT INTO revisions(prompt_id,number,title,body,tags,created_at) VALUES (1,1,'旧','一','',1),(1,3,'旧','三','',2);
"""
check(sqlite3_exec(holesDB, holesSQL, nil, nil, nil) == SQLITE_OK, "写入带空洞的旧库")
sqlite3_close(holesDB)
let holesStore = try LibraryStore(databaseURL: holesURL)
try holesStore.saveDraft(promptID: 1, title: "旧", body: "新的内容", tags: "")
do {
    _ = try holesStore.commit(promptID: 1, versionName: "v4", note: "继续")
    check(true, "带空洞的旧库迁移后仍能提交")
} catch {
    check(false, "带空洞的旧库迁移后仍能提交（\(error.localizedDescription)）")
}

// 大文本对照要在线性时间内完成，不再冻结主线程。
let longOld = (0..<600).map { "第\($0)条：把指标从 \($0 * 3) 提升到 \($0 * 3 + 5)，并说明原因。" }.joined(separator: "\n")
let longNew = (0..<600).map { "第\($0)条：把指标从 \($0 * 3) 提升到 \($0 * 3 + 7)，并说明原因。" }.joined(separator: "\n")
let longStart = Date()
let longResult = TextDiff.compare(old: longOld, new: longNew)
let longElapsed = Date().timeIntervalSince(longStart)
check(longResult.complete, "长文本对照仍能覆盖全部行")
check(longElapsed < 2.0, "600×600 行对照在 2 秒内完成（实际 \(String(format: "%.2f", longElapsed)) 秒）")

// MARK: - 首次启动的示例数据

let seedDir = FileManager.default.temporaryDirectory.appendingPathComponent("PromptShelfSeed-\(UUID())")
defer { try? FileManager.default.removeItem(at: seedDir) }
let seedURL = seedDir.appendingPathComponent("prompts.sqlite")
let seeded = try LibraryStore(databaseURL: seedURL, seedExampleData: true)
check(seeded.folders.contains { $0.name == "示例" }, "示例数据放进示例文件夹")
check(seeded.prompts.count == 2, "示例数据有两条提示词")
if let weekly = seeded.prompts.first(where: { $0.title == "周报生成" }) {
    try seeded.loadRevisions(for: weekly.id)
    check(seeded.revisions.count == 15, "周报示例有 15 个版本")
    check(seeded.branches.count == 4, "周报示例有主线与三条支线")
    check(seeded.branches.contains { $0.originID == nil && $0.name == "main" }, "主线存在")
    check(seeded.foldGroups.count == 2, "周报示例有两个折叠组")
    check(seeded.revisions.contains { $0.archived }, "周报示例有灰色节点")
    check(seeded.revisions.contains { $0.mergedFromID != nil }, "周报示例有合并节点")
    check(seeded.revisions.contains { $0.locked }, "周报示例有上锁节点")
    check(weekly.baseID != nil, "周报示例有工作起点")
    check(weekly.body == seeded.revisions.first(where: { $0.id == weekly.baseID })?.body,
          "草稿与定稿节点内容一致")
    check(PlaceholderSyntax.tokens(in: weekly.body).count >= 3, "周报正文包含占位符")
    check(seeded.revisions.allSatisfy { $0.pending == false }, "示例没有残留虚节点")
    // 折叠组内节点必须连续，否则版本树会画歪。
    for group in seeded.foldGroups {
        let members = seeded.revisions
            .filter { $0.branchID == group.branchID && $0.id >= group.firstID && $0.id <= group.lastID }
            .sorted { $0.number < $1.number }
        check(members.count == group.count, "折叠组包含 \(group.count) 个连续版本")
    }
    // 版本树按「分支轨道 + 深度」定位，同一分支同一深度会重叠画在一起。
    // 真实操作里新分支总有自己的轨道，只有示例数据可能造出这种图，这里守住。
    var byParent: [Int: Revision] = [:]
    for revision in seeded.revisions { byParent[revision.id] = revision }
    func depthOf(_ revision: Revision) -> Int {
        var depth = 0
        var cursor = revision.parentID
        while let id = cursor, let parent = byParent[id] {
            depth += 1
            cursor = parent.parentID
        }
        return depth
    }
    var occupied: [String: String] = [:]
    for revision in seeded.revisions {
        let key = "\(revision.branchID ?? 0)-\(depthOf(revision))"
        if let other = occupied[key] {
            check(false, "同一分支同一深度不能有两个节点：\(revision.versionName) 与 \(other) 会重叠")
        }
        occupied[key] = revision.versionName
    }

    // 每条分支的末端都必须是真实节点，且未归档。
    for branch in seeded.branches {
        if let tipID = branch.tipID, let tip = seeded.revisions.first(where: { $0.id == tipID }) {
            check(!tip.archived, "分支末端不是灰色节点")
        } else {
            check(false, "分支必须有末端节点")
        }
    }
}
let seededBoard = try seeded.loadWorkbench()
check(seededBoard.cards.count == 2, "工作台预置两条卡片")

// 示例只写一次：删掉后重开不会回来。
for prompt in seeded.prompts { try seeded.trashPrompt(prompt.id) }
try seeded.purgeAllTrash()
check(seeded.prompts.isEmpty, "示例提示词可以全部删除")
let reopenedSeeded = try LibraryStore(databaseURL: seedURL, seedExampleData: true)
check(reopenedSeeded.prompts.isEmpty, "删除示例后不再写回")

for alreadyWritten in [false, true] {
    let name = alreadyWritten ? "after-file" : "before-file"
    let shared = dir.appendingPathComponent("outbox-\(name)", isDirectory: true)
    try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
    let databaseURL = dir.appendingPathComponent("outbox-\(name).sqlite")
    let eventID = UUID().uuidString.lowercased()
    let device: String
    let channelID: String
    let expectedFile: String
    do {
        let local = try LibraryStore(databaseURL: databaseURL)
        let engine = SyncEngine(store: local)
        let channel = try engine.configure(kind: "cloud", path: shared.path)
        channelID = channel.id
        device = try engine.deviceID()
        let folder = try local.addFolder(name: "待发布", parentID: nil)
        let object = UUID().uuidString.lowercased()
        try local.database.execute("INSERT INTO sync_objects(kind, local_id, object_id) VALUES ('folder', ?, ?)",
                                   [String(folder), object])
        let value = try engine.current(kind: "folder", object: object)
        let event = SyncEvent(version: 1, channel: channelID, device: device, id: eventID,
                              kind: "folder", object: object, base: nil, data: value, graphBase: nil)
        let bytes = try JSONEncoder().encode(event)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        expectedFile = "\(eventID)-\(digest).json"
        try SyncOutbox(store: local).enqueue(channel: channelID, kind: "folder", object: object,
                                              id: eventID, bytes: bytes, committedValue: engine.json(value))
        if alreadyWritten {
            let events = shared.appendingPathComponent("PromptShelfSync/v1/events/\(device)", isDirectory: true)
            try FileManager.default.createDirectory(at: events, withIntermediateDirectories: true)
            try bytes.write(to: events.appendingPathComponent(expectedFile))
        } else {
            let blocked = shared.appendingPathComponent("PromptShelfSync/v1/events/\(device)")
            try FileManager.default.createDirectory(at: blocked.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("offline".utf8).write(to: blocked)
            do {
                _ = try SyncOutbox(store: local).flush(channel: channel, kind: "folder")
                fatalError("阻断的事件目录不应发布成功")
            } catch { }
            try FileManager.default.removeItem(at: blocked)
        }
    }
    let restarted = try LibraryStore(databaseURL: databaseURL)
    let restartedEngine = SyncEngine(store: restarted)
    let retry = try restartedEngine.scanV2()
    check(retry.sent == 1, "\(name) 重启重试只发布一次")
    let repeated = try restartedEngine.scanV2()
    check(repeated.sent == 0, "\(name) 重复扫描不再发布")
    let events = shared.appendingPathComponent("PromptShelfSync/v1/events/\(device)", isDirectory: true)
    let files = try FileManager.default.contentsOfDirectory(atPath: events.path).filter { $0.hasSuffix(".json") }
    check(files == [expectedFile], "\(name) 保持原事件编号和内容")
    let pending = try restarted.database.query("SELECT COUNT(*) FROM sync_outbox WHERE channel_id = ?", [channelID]) { $0.int(0) }.first ?? -1
    check(pending == 0, "\(name) 发布后清空待发送记录")
}

// MARK: - 完整快照覆盖与旧事件隔离
let fullDir = dir.appendingPathComponent("full-snapshot-test", isDirectory: true)
try FileManager.default.createDirectory(at: fullDir, withIntermediateDirectories: true)
let fullA = try LibraryStore(databaseURL: dir.appendingPathComponent("full-a.sqlite"))
let fullB = try LibraryStore(databaseURL: dir.appendingPathComponent("full-b.sqlite"))
_ = try SyncEngine(store: fullA).configure(kind: "cloud", path: fullDir.path)
_ = try SyncEngine(store: fullB).configure(kind: "cloud", path: fullDir.path)
let fullOldDevice = try SyncEngine(store: fullB).deviceID()
let fullOld = try fullB.createDraftPrompt(folderID: nil, defaultTitle: "只在本机")
_ = try fullB.commit(promptID: fullOld, versionName: "v1", note: "")
_ = try SyncEngine(store: fullB).scanV2()
let fullPrompt = try fullA.createDraftPrompt(folderID: nil, defaultTitle: "完整快照来源")
_ = try fullA.commit(promptID: fullPrompt, versionName: "v1", note: "")
let fullSnapshot = try FullSnapshotSync(store: fullA).publish()
let listed = try FullSnapshotSync(store: fullB).available()
check(listed.count == 1 && listed[0].id == fullSnapshot.id, "接收端看到完整快照")
let fullPending = try FullSnapshotSync(store: fullB).pending()
check(fullPending?.id == fullSnapshot.id, "完整快照等待本机确认")
let fullScanBeforeApply = try SyncEngine(store: fullB).scanV2()
check(fullScanBeforeApply.received == 0, "等待确认时暂停增量接收")
_ = try FullSnapshotSync(store: fullB).apply(fullSnapshot.id)
check(fullB.prompts.count == 1 && fullB.prompts[0].title == "完整快照来源", "完整快照替换本机独有内容")
let fullNewDevice = try SyncEngine(store: fullB).deviceID()
let fullNewChannel = try SyncEngine(store: fullB).activeChannel()
check(fullNewDevice == fullOldDevice, "完整快照保留接收设备身份")
check(fullNewChannel?.epoch == fullSnapshot.id, "完整快照切换事件代次")
_ = try SyncEngine(store: fullB).scanV2()
_ = try SyncEngine(store: fullA).scanV2()
_ = try SyncEngine(store: fullB).scanV2()
check(fullB.prompts.count == 1, "旧代次事件没有回灌")
_ = try fullB.createDraftPrompt(folderID: nil, defaultTitle: "快照后的增量")
_ = try SyncEngine(store: fullB).scanV2()
_ = try SyncEngine(store: fullA).scanV2()
for _ in 0..<10 {
    guard let ready = try SyncEngine(store: fullA).incomingV2().first(where: { $0.status == "ready" }) else { break }
    try SyncEngine(store: fullA).apply(ready.id)
}
check(fullA.prompts.count == 2, "完整快照之后仍能接收增量变更")
let corruptFile = fullDir.appendingPathComponent("PromptShelfSync/full/\(fullSnapshot.device)/\(fullSnapshot.id)/prompts.sqlite")
var corrupted = try Data(contentsOf: corruptFile)
corrupted[corrupted.count - 1] ^= 1
try corrupted.write(to: corruptFile)
let beforeCorruptApply = fullB.prompts.map(\.title)
check((try? FullSnapshotSync(store: fullB).apply(fullSnapshot.id)) == nil, "同尺寸损坏快照被拒绝")
check(fullB.prompts.map(\.title) == beforeCorruptApply, "损坏快照不改动本机内容")

if let crossRoot = ProcessInfo.processInfo.environment["PROMPTSHELF_FULL_CROSS_ROOT"] {
    let root = URL(fileURLWithPath: crossRoot, isDirectory: true)
    let shared = root.appendingPathComponent("shared", isDirectory: true)
    try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
    if ProcessInfo.processInfo.environment["PROMPTSHELF_FULL_CROSS_APPLY"] == "1" {
        let receiver = try LibraryStore(databaseURL: root.appendingPathComponent("mac-receiver.sqlite"))
        _ = try SyncEngine(store: receiver).configure(kind: "cloud", path: shared.path)
        let snapshots = try FullSnapshotSync(store: receiver).available()
        guard let latest = snapshots.first else { fatalError("Go 完整快照未到达") }
        _ = try FullSnapshotSync(store: receiver).apply(latest.id)
        check(receiver.prompts.contains(where: { $0.title == "Go完整快照" }), "Mac 接收 Go 完整快照")
    } else {
        let sender = try LibraryStore(databaseURL: root.appendingPathComponent("mac-sender.sqlite"))
        _ = try SyncEngine(store: sender).configure(kind: "cloud", path: shared.path)
        let id = try sender.createDraftPrompt(folderID: nil, defaultTitle: "Swift完整快照")
        _ = try sender.commit(promptID: id, versionName: "v1", note: "")
        _ = try FullSnapshotSync(store: sender).publish()
    }
}

print("Versioning tests passed")
