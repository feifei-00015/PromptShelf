import AppKit
import Combine
import Foundation

UserDefaults.standard.removeObject(forKey: "PromptShelf.placeholderPalette")

func check(_ value: @autoclosure () -> Bool, _ message: String) {
    if !value() { fatalError("FAIL: " + message) }
    print("ok -", message)
}

let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PromptShelfVM-\(UUID())")
defer { try? FileManager.default.removeItem(at: dir) }

let store = try LibraryStore(databaseURL: dir.appendingPathComponent("prompts.sqlite"))
let folder = try store.addFolder(name: "科研", parentID: nil)
let id = try store.createDraftPrompt(folderID: folder)
try store.loadRevisions(for: id)
for n in 1...5 {
    try store.saveDraft(promptID: id, title: "论文润色", body: "第 \(n) 稿", tags: "科研")
    _ = try store.commit(promptID: id, versionName: "v\(n)", summary: "提交 \(n)", details: "")
}
let otherID = try store.createDraftPrompt(folderID: nil)
try store.loadRevisions(for: otherID)
try store.saveDraft(promptID: otherID, title: "代码审查", body: "审查这段代码", tags: "编程")
_ = try store.commit(promptID: otherID, versionName: "", note: "初始")

let model = LibraryViewModel(store: store)
var events = 0
let cancel = model.objectWillChange.sink { _ in events += 1 }

model.promptID = id
check(model.title == "论文润色", "选择提示词后载入草稿")
check(store.revisions.count == 5, "载入五个版本")
check(!model.hasChanges, "刚载入时无改动")

model.draftBody = "第六稿"
check(model.hasChanges && model.draftDiffersFromBase, "编辑后标记改动")
check(model.saveDraft() && !model.hasChanges, "保存草稿后改动清除")

events = 0
model.commitSummary = "模型层提交"
_ = model.commitVersion()
check(store.revisions.count == 6, "提交新增版本")
check(model.commitSummary.isEmpty, "提交后清空备注")

let mainRevisions = store.revisions
    .filter { $0.branchID == store.branches.first(where: { $0.originID == nil })?.id && !$0.archived }
    .sorted { $0.number < $1.number }
model.selectedFoldIDs = Set([mainRevisions[1].id, mainRevisions[2].id])
check(model.foldReason == nil, "可折叠两个连续版本")
model.foldSelectedNodes()
check(store.foldGroups.count == 1, "折叠写入数据库")
model.unfold(store.foldGroups[0])
check(store.foldGroups.isEmpty, "解除折叠")

let middle = store.revisions.first(where: { $0.id == mainRevisions[1].id })!
model.archive(middle)
check(store.revisions.first(where: { $0.id == middle.id })?.archived == true, "移至灰色节点")
model.unarchive(store.revisions.first(where: { $0.id == middle.id })!)
check(store.revisions.first(where: { $0.id == middle.id })?.archived == false, "恢复灰色节点")

let visibleBefore = model.visiblePrompts.count
events = 0
model.trashPrompt(otherID)
check(model.visiblePrompts.count == visibleBefore - 1, "垃圾桶移除列表项")
check(events > 0, "只改持久数据也会通知界面刷新")
model.restorePrompt(otherID)
check(model.visiblePrompts.contains(where: { $0.id == otherID }), "恢复提示词")

events = 0
var board = model.workbench
board.add()
model.changeWorkbench(board)
check(model.workbenchUndo.count == 1, "工作台结构撤销入栈")
model.saveWorkbenchNow()
check((try? store.loadWorkbench()) == model.workbench, "工作台立即保存")
check(events > 0, "工作台变化通知界面")

model.draftBody = "改了一半"
let baseBeforeRoute = store.prompts.first(where: { $0.id == id })?.baseID
model.requestRoute(.revision(mainRevisions[0].id))
check(model.showRouteChoice, "未提交修改时切换旧版需确认")
model.cancelRoute()
check(!model.showRouteChoice && model.pendingRoute == nil, "取消切换关闭确认并清空路由")
check(store.prompts.first(where: { $0.id == id })?.baseID == baseBeforeRoute, "取消切换不改变工作起点")
check(store.prompts.first(where: { $0.id == id })?.body == "改了一半", "取消前已按约定保存草稿")

let sub = try store.addFolder(name: "子文件夹", parentID: folder)
model.folderID = folder
model.createPrompt(in: sub)
let nested = model.selectedPrompt!
check(nested.folderID == sub, "在子文件夹内新建提示词")
check(model.childFolders(of: folder).contains { $0.id == sub }, "子文件夹挂在父文件夹下")
check(model.prompts(in: sub).contains { $0.id == nested.id }, "提示词挂在子文件夹下")
check(model.prompts(in: folder).allSatisfy { $0.folderID == folder }, "提示词不会串到父文件夹")
check(model.hasChildren(store.folders.first { $0.id == folder }!), "父文件夹有子项")
model.toggleFolder(sub)
check(!model.expandedFolders.contains(sub), "可以折叠子文件夹")
model.toggleFolder(sub)
check(model.expandedFolders.contains(sub), "可以展开子文件夹")

check(model.tagSummaries.contains { $0.name == "科研" }, "标签汇总包含已有标签")
let researchCount = model.visiblePrompts.filter { TagText.list($0.tags).contains("科研") }.count
model.toggleTag("科研")
check(model.selectedTags == ["科研"], "点击标签后选中")
check(model.isFiltering, "标签筛选进入过滤状态")
check(model.visiblePrompts.count == researchCount, "按标签筛选出对应提示词")
model.toggleTag("编程")
check(model.visiblePrompts.count >= researchCount, "多选标签取并集")
model.clearTagFilter()
check(model.selectedTags.isEmpty && !model.isFiltering, "清除标签筛选")
check(TagStyle.hex(for: "科研") == TagStyle.hex(for: "科研"), "标签颜色稳定")
check(TagStyle.palette.contains(TagStyle.hex(for: "科研")), "标签颜色来自调色板")

let archive = try store.addFolder(name: "归档", parentID: nil)
let inbox = try store.addFolder(name: "收件箱", parentID: nil)
model.moveFolder(inbox, to: archive)
check(store.folders.first { $0.id == inbox }?.parentID == archive, "文件夹可以拖入另一个文件夹")
do { try store.moveFolder(archive, to: inbox); fatalError("cycle must fail") }
catch StoreError.invalidInput { }
check(store.folders.first { $0.id == archive }?.parentID == nil, "循环移动被拒绝")
model.moveFolder(inbox, to: nil)
check(store.folders.first { $0.id == inbox }?.parentID == nil, "文件夹可以拖回根目录")

check(model.dropExplorerPayload(["prompt:\(otherID)"], into: archive), "提示词可以拖入文件夹")
check(store.prompts.first { $0.id == otherID }?.folderID == archive, "提示词父级已更新")
check(model.dropExplorerPayload(["prompt:\(otherID)"], into: nil), "提示词可以拖回根目录")
check(store.prompts.first { $0.id == otherID }?.folderID == nil, "提示词已回到根目录")
check(!model.dropExplorerPayload(["folder:\(archive)"], into: archive), "文件夹不能拖到自身")

let trashParent = try store.addFolder(name: "项目", parentID: nil)
let trashChild = try store.addFolder(name: "论文", parentID: trashParent)
let nestedTrashPrompt = try store.createDraftPrompt(folderID: trashChild)
try store.loadRevisions(for: nestedTrashPrompt)
try store.saveDraft(promptID: nestedTrashPrompt, title: "嵌套提示词", body: "x", tags: "")
_ = try store.commit(promptID: nestedTrashPrompt, versionName: "", note: "")
model.folderID = trashParent
model.deleteSelectedFolder()
check(!store.folders.contains { $0.id == trashParent }, "删除文件夹后从树中移除")
check(model.trashRootFolders.contains { $0.id == trashParent }, "垃圾桶列出根文件夹")
check(model.trashChildFolders(of: trashParent).contains { $0.id == trashChild }, "垃圾桶保留子文件夹")
check(model.trashedPrompts(in: trashChild).count == 1, "垃圾桶保留文件夹内提示词")
check(model.trashItemCount >= 2, "垃圾桶统计包含文件夹与提示词")
let trashedParent = store.trashedFolders.first { $0.id == trashParent }!
model.restoreTrashedFolder(trashedParent)
check(store.folders.contains { $0.id == trashChild }, "恢复文件夹时子文件夹一起回来")
check(model.trashedPrompts(in: trashChild).isEmpty, "恢复后提示词离开垃圾桶")

let tagHeight = ExplorerLayout.tagPanelHeight(stored: 400, paneHeight: 620)
let manyTrashHeight = ExplorerLayout.trashListHeight(itemCount: 80, paneHeight: 620, tagHeight: tagHeight)
check(manyTrashHeight <= 180, "垃圾桶列表高度有上限")
check(ExplorerLayout.treeHeight(paneHeight: 620, tagHeight: tagHeight, trashHeight: manyTrashHeight) >= 120,
      "垃圾桶展开后仍给提示词树留出空间")
let fullTrashHeight = ExplorerLayout.trashListHeight(itemCount: 80, paneHeight: 620, tagHeight: 0)
check(fullTrashHeight == 180, "没有标签面板时垃圾桶列表最多 180")
check(ExplorerLayout.treeHeight(paneHeight: 620, tagHeight: 0, trashHeight: fullTrashHeight) >= 120,
      "无标签时垃圾桶也不会遮挡提示词")

model.trashPrompt(nestedTrashPrompt)
model.purgeAllTrash()
check(model.trashItemCount == 0, "清空垃圾桶")

model.promptID = id
check(model.selectedPrompt != nil, "重新选择提示词")
model.addTag("临时标签")
check(model.tagList.contains("临时标签"), "添加标签")
check(store.prompts.first(where: { $0.id == id })?.tags.contains("临时标签") == true, "标签已保存")
model.addTag("临时标签")
check(model.tagList.filter { $0 == "临时标签" }.count == 1, "重复标签被忽略")
model.removeTag("临时标签")
check(!model.tagList.contains("临时标签"), "移除标签")
model.summary = "这是一段简介"
model.author = "测试作者"
model.saveMetadataNow()
check(store.prompts.first(where: { $0.id == id })?.summary == "这是一段简介", "简介已保存")
check(store.prompts.first(where: { $0.id == id })?.author == "测试作者", "作者已保存")

check(model.placeholderPalette.count == 7, "占位符默认七色")
model.selectPlaceholderColor(index: 1)
check(model.placeholderActiveIndex == 1 && model.placeholderEditingIndex == 1, "选中颜色序号")
model.setPlaceholderColor(index: 0, hex: "#123456")
check(model.paletteHex(at: 1) == "#123456", "单色修改不影响其他颜色")
check(model.paletteHex(at: 2) == PlaceholderPalette.defaults[1], "其他颜色保持默认")
while model.placeholderPalette.count < 20 { model.addPlaceholderColor() }
check(model.placeholderPalette.count == 20, "最多加到 20 色")
model.addPlaceholderColor()
check(model.placeholderPalette.count == 20, "超过 20 色不再添加")
model.placeholderLabel = "网址"
model.selectPlaceholderColor(index: 2)
model.insertPlaceholder()
check(model.placeholderInsertion?.label == "网址", "插入占位符使用当前名称")
check(model.placeholderInsertion?.index == 2, "插入占位符携带颜色序号")
check(model.placeholderInsertion?.color == model.paletteHex(at: 2), "插入占位符使用当前颜色")
model.placeholderInsertion = nil

print("View model tests passed")