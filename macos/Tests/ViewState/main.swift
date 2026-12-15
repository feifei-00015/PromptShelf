import AppKit
import Combine
import Foundation

UserDefaults.standard.removeObject(forKey: "PromptShelf.placeholderPalette")
UserDefaults.standard.removeObject(forKey: "PromptShelf.functionPanelCollapsed")
UserDefaults.standard.removeObject(forKey: "PromptShelf.functionPreferredWindows")
UserDefaults.standard.removeObject(forKey: "PromptShelf.historyWidth")
UserDefaults.standard.removeObject(forKey: "PromptShelf.workbenchPanelWidth")
let previousSyncPreference = UserDefaults.standard.object(forKey: "PromptShelf.syncEnabled")
UserDefaults.standard.removeObject(forKey: "PromptShelf.syncEnabled")
defer {
    if let previousSyncPreference {
        UserDefaults.standard.set(previousSyncPreference, forKey: "PromptShelf.syncEnabled")
    } else {
        UserDefaults.standard.removeObject(forKey: "PromptShelf.syncEnabled")
    }
}

func check(_ value: @autoclosure () -> Bool, _ message: String) {
    if !value() { fatalError("FAIL: " + message) }
    print("ok -", message)
}

func waitFor(_ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(5)
    while !condition() && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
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
try store.loadRevisions(for: id)
let rowParent = store.revisions[0]
let rowChild = store.revisions[1]
let rowSibling = Revision(id: -1, promptID: id, number: 99, title: rowChild.title,
                          body: rowChild.body, tags: rowChild.tags, createdAt: rowChild.createdAt,
                          parentID: rowParent.id, branchID: rowChild.branchID,
                          versionName: "另一个节点", note: "", summary: "", details: "",
                          archived: false, placeholderStyles: [], locked: false,
                          mergedFromID: nil, pending: false)
let siblingRows = VersionGraphView.rowPositions(revisions: [rowParent, rowChild, rowSibling],
                                                 visibleIDs: Set([rowParent.id, rowChild.id, rowSibling.id]))
check(siblingRows[rowChild.id] != siblingRows[rowSibling.id], "同分支同层级的两个节点不重叠")
check((siblingRows[rowSibling.id] ?? 0) > (siblingRows[rowParent.id] ?? 0), "分叉子节点排在父节点下方")
let otherID = try store.createDraftPrompt(folderID: nil)
try store.loadRevisions(for: otherID)
try store.saveDraft(promptID: otherID, title: "代码审查", body: "审查这段代码", tags: "编程")
_ = try store.commit(promptID: otherID, versionName: "", note: "初始")

let model = LibraryViewModel(store: store)
check(model.functionPage == nil, "启动时右侧显示工作区选择")
check(!model.functionPanelCollapsed, "右侧功能区默认展开")
check(model.historyWidth == FunctionPanelMetrics.defaultPanelWidth
        && model.workbenchPanelWidth == FunctionPanelMetrics.defaultPanelWidth,
      "版本树与工作台默认宽度一致")
check(FunctionPanelMetrics.defaultPanelWidth == FunctionPanelMetrics.minWorkbenchWidth,
      "功能区默认宽度等于工作台允许的最小宽度")
check(FunctionPanelMetrics.defaultPanelWidth >= FunctionPanelMetrics.minHistoryWidth,
      "默认宽度不小于版本树的最小宽度")

model.selectFunctionPage(.workbench)
check(model.functionPage == .workbench && model.workbenchMode, "选择工作台后右侧切到工作台")
check(model.functionPanelWidth == model.workbenchPanelWidth, "工作台使用自己的面板宽度")
model.updateWindowLayout(width: 1140, screenWidth: 2280)
check(model.functionPanelCollapsed && model.workspaceWidths(for: 1140).panel == 48, "大屏对半分屏只保留图标栏")
model.toggleFunctionPage(.workbench)
check(!model.functionPanelCollapsed && model.workbenchMode, "点击当前图标临时展开工作台")
model.updateWindowLayout(width: 560, screenWidth: 1470)
let smallLayout = model.workspaceWidths(for: 560)
check(!model.functionPanelCollapsed && smallLayout.panel + smallLayout.sidebar + 6 <= 560, "同一窄屏模式内拖动不反复收起")
model.collapseFunctionPanel()
check(!UserDefaults.standard.bool(forKey: "PromptShelf.functionPanelCollapsed"), "窄屏折叠不改写偏好")
model.updateWindowLayout(width: 1180, screenWidth: 1470)
check(!model.functionPanelCollapsed && model.workbenchMode, "恢复宽屏时还原工作台")
model.collapseFunctionPanel()
model.updateWindowLayout(width: 720, screenWidth: 1470)
model.expandFunctionPanel()
model.updateWindowLayout(width: 1180, screenWidth: 1470)
check(model.functionPanelCollapsed, "可以折叠右侧功能区")
check(model.workbenchMode, "折叠不会关闭当前工作台页面")
model.selectFunctionPage(.versionTree)
check(!model.functionPanelCollapsed, "从折叠栏选择页面会展开功能区")
check(model.functionPage == .versionTree && !model.workbenchMode, "切回版本树时关闭工作台模式")
model.selectFunctionPage(nil)
check(model.functionPage == nil && !model.workbenchMode, "可以回到工作区选择")

// 快捷球设置页
check(FunctionPanelPage.allCases.contains(.quickBall), "功能区提供快捷球页面")
model.selectFunctionPage(.quickBall)
check(model.functionPage == .quickBall && !model.workbenchMode, "快捷球设置页嵌在右侧功能区")
check(model.functionPanelWidth == model.historyWidth, "快捷球页面与版本树共用面板宽度")
check(model.quickBall.enabled && model.quickBall.assignedCount == 0, "快捷球默认启用且栏位为空")
model.setQuickBallSlot(0, promptID: id)
check(model.quickBall.promptID(at: 0) == id, "栏位可以指定提示词")
check(model.quickBallPrompt(at: 0)?.id == id, "按栏位取回提示词")
let quickBallBody = model.store.prompts.first(where: { $0.id == id })?.body ?? ""
check(model.copyQuickBallSlot(0), "点击栏位会复制提示词")
check(NSPasteboard.general.string(forType: .string) == PlaceholderSyntax.plainText(quickBallBody),
      "复制的是去掉占位符标记的正文")
model.clearQuickBallSlot(0)
check(model.quickBall.promptID(at: 0) == nil, "可以清空栏位")
model.setQuickBallHotkey(QuickBallHotkey(keyCode: 0, key: "A", modifiers: [.option, .command]))
check(model.quickBall.hotkey.displayString == "⌥⌘A", "可以改快捷键并显示组合")
model.resetQuickBallHotkey()
check(model.quickBall.hotkey == .default, "可以恢复默认快捷键")
model.setQuickBallEnabled(false)
check(!model.quickBall.enabled, "可以关闭快捷球")
model.setQuickBallEnabled(true)
check(model.quickBall.enabled, "可以重新启用快捷球")

// 资源管理器重命名提示词：标题同步到已打开的窗格，且不覆盖未保存正文。
let renameID = try store.createDraftPrompt(folderID: nil)
try store.saveDraft(promptID: renameID, title: "重命名前", body: "正文", tags: "标签")
model.openPrompt(renameID)
let renameSession = model.activeSession
model.beginRenamePrompt(renameID)
check(model.folderSheet == .renamePrompt && model.promptName == "重命名前", "侧栏打开提示词重命名")
model.promptName = "重命名后"
model.confirmFolderSheet()
check(store.prompts.first(where: { $0.id == renameID })?.title == "重命名后", "重命名写入草稿标题")
check(renameSession?.title == "重命名后", "打开的窗格同步新标题")
check(renameSession?.hasChanges == false, "重命名本身不产生未保存改动")
renameSession?.draftBody = "还没暂存的正文"
model.beginRenamePrompt(renameID)
model.promptName = "重命名第二次"
model.confirmFolderSheet()
check(store.prompts.first(where: { $0.id == renameID })?.body == "正文", "改名不会覆盖已保存正文")
check(renameSession?.draftBody == "还没暂存的正文", "改名保留窗格里未保存的正文")
check(renameSession?.hasChanges == true, "未保存正文仍标记为改动")
check(model.saveDraft() && !model.hasChanges, "改名后仍能正常暂存")
if let renameSession { model.closeSession(renameSession) }

// 删除提示词后快捷球栏位回到未设置，而不是显示“提示词已删除”。
let qbDeletedID = try store.createDraftPrompt(folderID: nil)
try store.saveDraft(promptID: qbDeletedID, title: "会被删除的提示词", body: "正文", tags: "")
model.setQuickBallSlot(7, promptID: qbDeletedID)
check(model.quickBallSlotState(at: 7) != .empty, "栏位先处于已设置状态")
model.trashPrompt(qbDeletedID)
check(model.quickBall.promptID(at: 7) == nil, "移入垃圾桶后清空快捷球栏位")
check(model.quickBallSlotState(at: 7) == .empty, "快捷球栏位显示未设置")
try store.deletePrompt(qbDeletedID)
model.quickBall.setPromptID(qbDeletedID, at: 9)
model.pruneQuickBallSlots()
check(model.quickBall.promptID(at: 9) == nil, "启动/兜底清理指向不存在提示词的栏位")

// 文件夹连同提示词进垃圾桶时，也要清空对应的快捷球栏位。
let qbFolder = try store.addFolder(name: "快捷球文件夹", parentID: nil)
let qbFolderPrompt = try store.createDraftPrompt(folderID: qbFolder)
try store.saveDraft(promptID: qbFolderPrompt, title: "文件夹里的提示词", body: "正文", tags: "")
model.setQuickBallSlot(8, promptID: qbFolderPrompt)
model.folderID = qbFolder
model.deleteSelectedFolder()
check(model.quickBall.promptID(at: 8) == nil, "删除文件夹后清空里面的快捷球栏位")
if let trashedFolder = store.trashedFolders.first(where: { $0.id == qbFolder }) {
    model.purgeTrashedFolder(trashedFolder)
}

// 扇形环布局：第一张在正上方，顺时针展开
check(QuickBallRingLayout.angle(index: 0, count: 10) == 0, "第一张卡在正上方")
check(QuickBallRingLayout.angle(index: 1, count: 10) == 36, "十张卡时每张相隔 36 度")
check(QuickBallRingLayout.angle(index: 9, count: 10) == 324
        && QuickBallRingLayout.anglePerCard(count: 10) * 10 == 360,
      "十张卡正好围成闭合圆环")
check(QuickBallRingLayout.angle(index: 5, count: 6) == 300
        && QuickBallRingLayout.anglePerCard(count: 6) * 6 == 360,
      "六张卡也围成整圈")
let ringSide = QuickBallRingLayout.windowSize(count: 10)
let ringSize = CGSize(width: ringSide, height: ringSide)
let firstCard = QuickBallRingLayout.cardCenter(index: 0, count: 10, in: ringSize)
check(abs(firstCard.x - ringSize.width / 2) < 0.5 && firstCard.y < ringSize.height / 2,
      "第一张卡在圆心正上方")
let fourthCard = QuickBallRingLayout.cardCenter(index: 4, count: 10, in: ringSize)
check(fourthCard.x > ringSize.width / 2, "后面的卡片顺时针排到右侧")
check(QuickBallRingLayout.hitTest(point: firstCard, count: 10, in: ringSize, selected: nil) == 0,
      "点中卡片中心能命中")
check(QuickBallRingLayout.hitTest(point: CGPoint(x: 4, y: 4), count: 10, in: ringSize, selected: nil) == nil,
      "空白处不命中任何卡片")

var ringSettings = QuickBallSettings()
ringSettings.setPromptID(id, at: 3)
ringSettings.setPromptID(99999, at: 4)
let ringItems = QuickBallRingLayout.items(settings: ringSettings, prompts: model.store.prompts)
check(ringItems.count == 1 && ringItems[0].slot == 3 && ringItems[0].displayNumber == 4,
      "环上只显示已设置且仍然存在的提示词")
check(ringItems[0].title == "论文润色", "环上卡片带标题")
check(DragPayload.promptID(from: "prompt:12") == 12, "能从拖拽载荷里取出提示词 ID")
check(DragPayload.promptID(from: "folder:3") == nil, "文件夹拖拽不当作提示词")
check(DragPayload.folderID(from: "folder:3") == 3, "能从拖拽载荷里取出文件夹 ID")
check(DragPayload.promptID(from: "prompt:") == nil, "空 ID 不当作提示词")
model.selectFunctionPage(nil)
check(model.functionPage == nil, "快捷球页面可以关闭")

// 同一个按钮负责开关：未窗口化时点击嵌入，再点一次关闭
model.toggleFunctionPage(.versionTree)
check(model.functionPage == .versionTree && model.isFunctionPageActive(.versionTree),
      "第一次点击页面按钮嵌入功能区")
model.toggleFunctionPage(.versionTree)
check(model.functionPage == nil && !model.isFunctionPageActive(.versionTree),
      "再次点击同一个按钮关闭页面")
model.toggleFunctionPage(.versionTree)
check(model.functionPage == .versionTree, "关闭后再次点击仍嵌入功能区")

// 记住窗口位置；显式嵌回右侧时会清除窗口偏好
let windowFrame = CGRect(x: 120, y: 160, width: 430, height: 620)
model.saveWindowFrame(windowFrame, for: .versionTree)
check(model.savedWindowFrame(for: .versionTree) == windowFrame, "记住独立窗口位置")
model.preferredWindowPages.insert(.versionTree)
check(model.isFunctionPageWindowed(.versionTree), "记住窗口打开偏好")
model.selectFunctionPage(.versionTree)
check(!model.preferredWindowPages.contains(.versionTree), "嵌回功能区会清除窗口偏好")
model.selectFunctionPage(nil)

model.preferredWindowPages.insert(.workbench)
model.forgetWindowPreference(.workbench)
check(!model.isFunctionPageWindowed(.workbench), "关闭独立窗口后恢复第一次打开方式")

var events = 0
let cancel = model.objectWillChange.sink { _ in events += 1 }

model.promptID = id
check(model.title == "论文润色", "选择提示词后载入草稿")
check(model.functionPage == .versionTree, "打开提示词自动嵌入版本树页面")
check(store.revisions.count == 5, "载入五个版本")
check(!model.hasChanges, "刚载入时无改动")
check(!model.commitButtonDisabled, "提交只要求标题，简要备注可留空")
model.title = "   "
check(model.commitButtonDisabled, "空白标题不能提交")
model.title = "论文润色"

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

let currentTip = store.revisions.first(where: { $0.id == model.revisionID })!
let previousTip = store.revisions.first(where: { $0.id == currentTip.parentID })!
model.draftBody = "未暂存的编辑"
check(model.activeSession?.draftNodeID == currentTip.id, "真实修改正文时标记当前节点")
model.archive(currentTip)
check(store.revisions.first(where: { $0.id == currentTip.id })?.archived == false,
      "有未暂存编辑时不允许变灰丢失内容")
model.draftBody = currentTip.body
model.archive(currentTip)
check(store.prompts.first(where: { $0.id == id })?.baseID == previousTip.id &&
      model.draftBody == previousTip.body && model.activeSession?.draftNodeID == nil,
      "当前节点变灰后回到上一节点且不误标为编辑")
model.unarchive(store.revisions.first(where: { $0.id == currentTip.id })!)
check(store.prompts.first(where: { $0.id == id })?.baseID == currentTip.id &&
      model.draftBody == currentTip.body && model.activeSession?.draftNodeID == nil,
      "恢复灰色节点后草稿与工作节点保持一致")

let visibleBefore = model.visiblePrompts.count
events = 0
model.trashPrompt(otherID)
check(model.visiblePrompts.count == visibleBefore - 1, "垃圾桶移除列表项")
check(events > 0, "只改持久数据也会通知界面刷新")
model.restorePrompt(otherID)
check(model.visiblePrompts.contains(where: { $0.id == otherID }), "恢复提示词")

events = 0
model.clearWorkbench()
let cardA = model.addWorkbenchCard()
check(model.selectedWorkbenchIDs == [cardA], "新增卡片后选中")
check(!model.editingWorkbenchIDs.contains(cardA), "新增空卡片默认只读")
model.endWorkbenchEditing(cardA)
let cardB = model.addWorkbenchCard()
model.endWorkbenchEditing(cardB)
model.selectWorkbenchCard(cardA, extending: false)
model.selectWorkbenchCard(cardB, extending: true)
check(model.selectedWorkbenchIDs == [cardA, cardB], "Command 多选卡片")
let undoBefore = model.workbenchUndo.count
model.groupSelectedWorkbenchCards()
check(model.workbenchUndo.count == undoBefore + 1, "工作台结构撤销入栈")
check(model.workbench.cards.allSatisfy { $0.groupID != nil }, "多选后可以编组")
let groupID = model.workbench.cards[0].groupID!
model.ungroupWorkbench(groupID)
check(model.workbench.cards.allSatisfy { $0.groupID == nil }, "可以解散编组")
model.toggleWorkbenchCollapse(cardA)
check(model.workbench.cards.first(where: { $0.id == cardA })?.collapsed == true, "卡片可以收起")
model.collapseAllWorkbenchCards(false)
check(model.workbench.cards.allSatisfy { !$0.collapsed }, "可以全部展开")
let cardC = model.addWorkbenchCard()
model.endWorkbenchEditing(cardC)
model.moveWorkbenchCard(cardC, relativeTo: cardA, after: false)
check(model.workbench.cards.first?.id == cardC, "卡片可以换序到最前")
model.deleteWorkbenchCard(cardC)
check(!model.workbench.cards.contains { $0.id == cardC }, "卡片可以删除")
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

// MARK: - 回到主线、合并与上锁

let navPrompt = try store.createDraftPrompt(folderID: nil)
try store.loadRevisions(for: navPrompt)
try store.saveDraft(promptID: navPrompt, title: "导航", body: "主线一", tags: "")
let navRoot = try store.commit(promptID: navPrompt, versionName: "", note: "根")
try store.saveDraft(promptID: navPrompt, title: "导航", body: "主线二", tags: "")
let navTip = try store.commit(promptID: navPrompt, versionName: "", note: "末端")
let navMainID = store.branches.first(where: { $0.originID == nil })!.id
_ = try store.newBranch(promptID: navPrompt, from: navRoot, name: "导航支线")
try store.saveDraft(promptID: navPrompt, title: "导航", body: "支线内容", tags: "")
let navSideTip = try store.commit(promptID: navPrompt, versionName: "", note: "支线末端")
model.promptID = navPrompt
check(model.revisionID == nil, "选择提示词后默认显示草稿")
model.selectMainLineTip()
check(model.revisionID == navTip, "回到主线选中主线最后一个节点")
check(store.prompts.first(where: { $0.id == navPrompt })?.baseID == navTip,
      "回到主线同时把工作起点切回主线末节点")
check(store.prompts.first(where: { $0.id == navPrompt })?.branchID == navMainID,
      "回到主线后当前分支也是主线")
check(model.draftBody == "主线二", "回到主线后草稿是主线末节点内容")
check(model.selectedRevision?.id == navTip, "主线末节点成为当前预览")

let sideNode = store.revisions.first(where: { $0.id == navSideTip })!
model.chooseRevision(sideNode)
check(model.revisionID == navSideTip, "点击正常节点会选中并预览")
check(store.prompts.first(where: { $0.id == navPrompt })?.baseID == navSideTip,
      "点击正常节点等于回到此版本")
check(model.draftBody == "支线内容", "点击节点后草稿切到该版本内容")
model.draftBody = "支线未提交"
let mainTipNode = store.revisions.first(where: { $0.id == navTip })!
model.chooseRevision(mainTipNode)
check(model.revisionID == navTip && !model.isEditingDraft, "未提交时可以只读查看另一分支末端")
check(store.prompts.first(where: { $0.id == navPrompt })?.baseID == navSideTip,
      "查看别的节点不替换草稿工作起点")
check(model.activeSession?.draftNodeID == navSideTip, "未提交草稿标记留在原节点")
check(!model.showRouteChoice, "查看另一分支末节点不弹出切换确认")
model.chooseRevision(sideNode)
check(model.isEditingDraft && model.draftBody == "支线未提交", "返回草稿节点恢复编辑内容")
model.draftBody = "支线内容"
check(model.saveDraft(), "恢复原内容后清除草稿差异")
model.showMerge(from: sideNode)
check(model.sheet == .mergeRevision, "合并打开目标分支弹窗")
check(model.mergeTargetBranchID == navMainID, "默认合并到主线")
check(model.mergeTargetBranches.allSatisfy { $0.id != sideNode.branchID }, "不能合并到来源分支")
model.mergeIntoSelectedBranch()
let mergedNode = model.selectedRevision
check(mergedNode?.mergedFromID == navSideTip, "合并后选中新节点并记录来源")
check(mergedNode?.branchID == navMainID, "合并节点落在主线")
check(store.branches.first(where: { $0.id == navMainID })?.tipID == mergedNode?.id, "主线末端推进")
check(model.mergeHighlightID == mergedNode?.id, "合并节点获得动画高亮")
check(model.draftBody == "支线内容" && !model.hasChanges, "合并后草稿切到新节点内容")
check(store.prompts.first(where: { $0.id == navPrompt })?.baseID == mergedNode?.id,
      "合并后工作起点切到新节点")
check(model.canMerge(mergedNode!) == true, "合并节点仍可继续并入其他分支")

model.showRenameRevision(mergedNode!)
check(model.sheet == .renameRevision && model.revisionName.isEmpty, "打开节点版本重命名")
model.revisionName = "并入主线"
model.confirmSheet()
check(store.revisions.first(where: { $0.id == mergedNode?.id })?.versionName == "并入主线", "节点版本名已保存")

model.lock(mergedNode!)
check(model.selectedRevision?.locked == true, "节点上锁")
check(model.canMerge(mergedNode!) == false, "锁定节点不能合并")
model.unlock(mergedNode!)
check(model.selectedRevision?.locked == false, "节点解锁")

// 锁定工作起点后只读：可以保存草稿，但提交被存储层拒绝。
model.revisionID = nil
model.lock(mergedNode!)
check(model.baseRevisionLocked == true, "工作起点上锁后标记只读")
model.draftBody = "锁后草稿"
check(model.saveDraft(), "上锁后仍可保存草稿")
check(model.activeSession?.draftNodeID == mergedNode?.id, "上锁节点的草稿仍标记未提交")
check(model.commitVersion() == false, "上锁的工作起点不能提交")
check(model.errorMessage != nil, "提交被拒绝时给出原因")
model.errorMessage = nil
model.unlock(mergedNode!)
check(model.baseRevisionLocked == false, "解锁后工作起点恢复可写")

// MARK: - 末节点直接编辑、过去节点只读、虚节点生成与变实

let tipPrompt = try store.createDraftPrompt(folderID: nil)
try store.loadRevisions(for: tipPrompt)
try store.saveDraft(promptID: tipPrompt, title: "末节点", body: "第一版", tags: "编辑")
let tipRoot = try store.commit(promptID: tipPrompt, versionName: "v1", note: "根")
try store.saveDraft(promptID: tipPrompt, title: "末节点", body: "第二版", tags: "编辑")
let tipTip = try store.commit(promptID: tipPrompt, versionName: "v2", note: "末")
let tipMainID = store.branches.first(where: { $0.originID == nil })!.id

model.promptID = tipPrompt
check(model.isEditingDraft, "选择提示词后草稿可编辑")
let tipRootRevision = store.revisions.first(where: { $0.id == tipRoot })!
model.chooseRevision(tipRootRevision)
check(model.selectedRevision?.id == tipRoot, "点击过去节点只做预览")
check(!model.isEditingDraft, "过去节点不是编辑态")
model.tagsEditorVisible = true
model.summaryEditorVisible = true
model.authorEditorVisible = true
check(model.tagsEditorVisible && model.summaryEditorVisible && model.authorEditorVisible,
      "旧节点仍可展开提示词级标签简介作者")
check(store.prompts.first(where: { $0.id == tipPrompt })?.baseID == tipTip,
      "预览过去节点不切换工作起点")

let tipRevision = store.revisions.first(where: { $0.id == tipTip })!
model.chooseRevision(tipRevision)
check(model.tagsEditorVisible && model.summaryEditorVisible && model.authorEditorVisible,
      "返回工作节点保留元数据展示状态")
check(model.isEditingDraft && model.selectedRevision?.id == tipTip, "分支末节点可以直接编辑")
check(store.prompts.first(where: { $0.id == tipPrompt })?.baseID == tipTip, "末节点成为工作起点")

model.chooseRevision(tipRootRevision)
model.showNewBranch(from: tipRoot)
model.branchName = "暂存分支"
model.confirmSheet()
let madePending = model.selectedRevision
check(madePending?.pending == true, "新建分支后立即显示并选中虚节点")
check(model.isEditingDraft, "虚节点处于编辑态")
check(model.activeSession?.draftNodeID == nil, "刚创建但未修改的虚节点不显示编辑标记")
check(store.prompts.first(where: { $0.id == tipPrompt })?.baseID == madePending?.id,
      "新建分支后工作起点在虚节点上")
check(store.branches.first(where: { $0.id == madePending?.branchID })?.tipID == madePending?.id,
      "虚节点是分支末端")

model.draftBody = "虚节点暂存内容"
check(model.saveDraft(), "虚节点可以暂存")
check(model.revisionID == madePending?.id, "暂存后仍选中虚节点")
check(store.revisions.first(where: { $0.id == madePending?.id })?.body == "虚节点暂存内容" &&
      store.revisions.first(where: { $0.id == madePending?.id })?.pending == true,
      "暂存写入虚节点且保持虚化")
check(model.activeSession?.draftNodeID == madePending?.id, "已暂存虚节点仍标记未提交")
model.chooseRevision(tipRevision)
check(model.selectedRevision?.id == tipTip && !model.isEditingDraft,
      "有暂存虚节点时可只读查看另一分支末节点")
check(store.prompts.first(where: { $0.id == tipPrompt })?.baseID == madePending?.id && !model.showRouteChoice,
      "查看其他末节点保留虚节点且不弹窗")
model.requestRoute(.revision(tipTip))
check(model.showRouteChoice && store.prompts.first(where: { $0.id == tipPrompt })?.baseID == madePending?.id,
      "明确切换工作起点才询问如何处理暂存虚节点")
model.cancelRoute()
check(model.revisionID == madePending?.id && model.isEditingDraft, "取消切换返回未提交节点")
model.chooseRevision(madePending!)
check(model.isEditingDraft && model.draftBody == "虚节点暂存内容", "返回虚节点继续编辑已暂存内容")

model.commitSummary = "虚转实"
check(model.commitVersion(), "虚节点可以正式提交")
check(model.selectedRevision?.id == madePending?.id, "提交后选中变实的节点")
check(model.selectedRevision?.pending == false, "提交后节点变实")
check(model.isEditingDraft, "变实后的末节点仍可继续编辑")
check(store.branches.first(where: { $0.id == madePending?.branchID })?.tipID == madePending?.id,
      "变实后分支末端不变")

model.selectMainLineTip()
check(model.selectedRevision?.id == tipTip, "回到主线选中主线末节点")
check(model.isEditingDraft, "回到主线后可以直接编辑")
check(store.prompts.first(where: { $0.id == tipPrompt })?.baseID == tipTip,
      "回到主线也切回主线工作起点")

model.chooseRevision(tipRootRevision)
model.showNewBranch(from: tipRoot)
model.branchName = "放弃分支"
model.confirmSheet()
let discardGhost = model.selectedRevision!
check(discardGhost.pending, "再次新建分支生成虚节点")
model.requestDiscardPending(discardGhost)
model.discardPending(discardGhost.id)
check(!store.revisions.contains { $0.id == discardGhost.id }, "放弃暂存删除虚节点")
check(model.selectedRevision?.id == tipTip, "放弃暂存回到来源分支当前末节点")
check(model.isEditingDraft, "放弃暂存后回到可编辑的末节点")
check(store.prompts.first(where: { $0.id == tipPrompt })?.baseID == tipTip,
      "放弃暂存后工作起点回到来源分支末节点")

model.chooseRevision(tipRootRevision)
model.showNewBranch(from: tipRoot)
model.branchName = "切换前放弃"
model.confirmSheet()
let routeGhost = model.selectedRevision!
model.draftBody = "将被放弃的暂存"
model.requestRoute(.revision(tipTip))
check(model.showRouteChoice, "有暂存节点时编辑其他末节点需先处理")
model.discardRouteChanges()
check(!store.revisions.contains { $0.id == routeGhost.id }, "放弃修改会删除暂存节点")
check(store.prompts.first(where: { $0.id == tipPrompt })?.baseID == tipTip &&
      model.draftBody == "第二版" && !model.showRouteChoice,
      "放弃后切到目标节点并恢复其内容")

model.draftBody = "普通未提交修改"
model.requestRoute(.revision(madePending!.id))
model.discardRouteChanges()
check(store.prompts.first(where: { $0.id == tipPrompt })?.baseID == madePending?.id &&
      model.draftBody == "虚节点暂存内容", "放弃普通草稿后切换并恢复目标版本")

model.draftBody = "提交前修改"
model.requestRoute(.revision(tipTip))
model.commitThenRoute = true
model.sheet = .commit
model.commitSummary = "提交后切换测试"
model.confirmSheet()
check(store.revisions.contains { $0.body == "提交前修改" && !$0.pending },
      "提交当前修改生成正式版本")
check(store.prompts.first(where: { $0.id == tipPrompt })?.baseID == tipTip &&
      model.draftBody == "第二版" && !model.showRouteChoice && model.pendingRoute == nil && !model.commitThenRoute,
      "提交成功后切换到目标节点")

// MARK: - 多窗格编辑

for session in model.sessions { model.closeSession(session) }
check(model.sessions.isEmpty, "多窗格测试前清空已有窗格")
let paneA = try store.createDraftPrompt(folderID: nil)
try store.loadRevisions(for: paneA)
try store.saveDraft(promptID: paneA, title: "窗格 A", body: "A 正文", tags: "A")
let paneB = try store.createDraftPrompt(folderID: nil)
try store.loadRevisions(for: paneB)
try store.saveDraft(promptID: paneB, title: "窗格 B", body: "B 正文", tags: "B")

model.promptID = paneA
check(model.activeSession?.promptID == paneA, "打开第一个提示词窗格")
model.promptID = paneB
check(model.sessions.count == 2, "并排打开两个提示词窗格")
check(model.activeSession?.promptID == paneB, "新打开的窗格成为活跃窗格")
check(model.title == "窗格 B" && model.draftBody == "B 正文", "活跃窗格显示自己的内容")

model.promptID = paneA
check(model.sessions.count == 2, "重新打开已存在的提示词不会重复建窗格")
check(model.activeSession?.promptID == paneA, "切回第一个窗格")
model.title = "窗格 A 修改"
model.draftBody = "A 修改后正文"
check(model.saveDraft(), "只保存活跃窗格")
check(store.prompts.first(where: { $0.id == paneA })?.title == "窗格 A 修改", "窗格 A 草稿已保存")
check(store.prompts.first(where: { $0.id == paneB })?.title == "窗格 B", "窗格 B 不受影响")

model.promptID = paneB
check(model.title == "窗格 B" && model.draftBody == "B 正文", "切换窗格后内容仍独立")
check(model.activeSession?.isEditingDraft == true, "窗格 B 仍是可编辑草稿")
model.title = "窗格 B 修改"
model.promptID = paneA
check(model.title == "窗格 A 修改", "切回窗格 A 保留自己的修改")
check(store.prompts.first(where: { $0.id == paneB })?.title == "窗格 B 修改", "切换时自动暂存离开的窗格")

let firstPaneSession = model.sessions.first(where: { $0.promptID == paneA })!
let secondPaneSession = model.sessions.first(where: { $0.promptID == paneB })!
model.closeSession(firstPaneSession)
check(model.sessions.count == 1, "关闭一个窗格")
check(model.sessions.first?.promptID == paneB, "关闭后保留另一个窗格")
check(secondPaneSession.promptID == paneB, "剩余窗格按钮状态独立存在")
model.flush()
check(store.prompts.first(where: { $0.id == paneB })?.title == "窗格 B 修改", "关闭页面时保存所有窗格草稿")

// 正常点击单开；拖动才多开
for session in model.sessions { model.closeSession(session) }
model.promptID = paneA
model.choosePrompt(paneB)
check(model.sessions.count == 1, "正常点击不会新增窗格")
check(model.activeSession?.promptID == paneB, "正常点击替换当前窗格内容")
model.choosePrompt(paneA)
check(model.sessions.count == 1 && model.activeSession?.promptID == paneA,
      "再次点击继续在当前窗格替换")

model.splitPrompt(paneB, at: 1)
check(model.sessions.count == 2, "拖到分隔条会拆出新窗格")
check(model.sessions.map(\.promptID) == [paneA, paneB], "新窗格落在拖动位置")
check(model.activeSession?.promptID == paneB, "新拆出的窗格成为活跃窗格")
let paneASession = model.sessions.first(where: { $0.promptID == paneA })!
let paneBSession = model.sessions.first(where: { $0.promptID == paneB })!
model.moveSession(paneASession.id, to: 2)
check(model.sessions.map(\.promptID) == [paneB, paneA], "拖动窗格手柄可以调整左右顺序")
model.moveSession(paneASession.id, to: 0)
check(model.sessions.map(\.promptID) == [paneA, paneB], "窗格可以再拖回左侧")
model.choosePrompt(paneB)
check(model.sessions.count == 2, "点击已打开的提示词只切换活跃窗格")
check(model.activeSession?.promptID == paneB, "已打开提示词不会重复开窗格")
let focusWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                           styleMask: [.titled], backing: .buffered, defer: false)
do {
    let view = TokenTextView()
    view.palette = ["#E85D5D", "#5DADE2"]
    view.string = "前【姓名（c2）】后【多\n行】"
    view.setSelectedRange(NSRange(location: 0, length: 0))
    view.applyAppearance()
    let tokens = PlaceholderSyntax.tokens(in: view.string)
    let first = tokens[0].range
    let suffix = tokens[0].suffixRange!
    func ink(_ index: Int) -> NSColor? {
        view.textStorage?.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor
    }
    let blue = NSColor(hex: "#5DADE2")
    check([first.location, first.location + 1, NSMaxRange(first) - 1].allSatisfy { ink($0) == blue },
          "占位符左右括号和文字均使用指定前景色")
    check(ink(0) == .labelColor && ink(NSMaxRange(first)) == .labelColor, "占位符不改变前后正文颜色")
    check(ink(suffix.location) == .clear, "未编辑时隐藏颜色后缀")
    check(ink(tokens[1].range.location + 3) == NSColor(hex: "#E85D5D"), "多行占位符使用默认前景色")
    view.setSelectedRange(NSRange(location: suffix.location, length: 0))
    view.applyAppearance()
    check(ink(suffix.location) == blue, "编辑时颜色后缀跟随占位符颜色")
    view.palette[1] = "#66BB88"
    view.applyAppearance()
    check(ink(first.location) == NSColor(hex: "#66BB88"), "调色板变化后更新括号颜色")
}

let focusContainer = NSView(frame: focusWindow.contentView!.bounds)
let paneAText = TokenTextView(frame: NSRect(x: 0, y: 0, width: 140, height: 100))
let paneBText = TokenTextView(frame: NSRect(x: 150, y: 0, width: 140, height: 100))
paneAText.onFocus = { model.activateSession(paneASession) }
paneBText.onFocus = { model.activateSession(paneBSession) }
focusContainer.addSubview(paneAText)
focusContainer.addSubview(paneBText)
focusWindow.contentView = focusContainer
check(focusWindow.makeFirstResponder(paneAText) && model.activeSession?.promptID == paneA &&
      model.activeSession?.revisions.allSatisfy { $0.promptID == paneA } == true,
      "点入左侧正文时版本树跟随左窗格")
check(focusWindow.makeFirstResponder(paneBText) && model.activeSession?.promptID == paneB &&
      model.activeSession?.revisions.allSatisfy { $0.promptID == paneB } == true,
      "点入右侧正文时版本树跟随右窗格")
focusWindow.close()

// 关闭最后一个窗格后回到工作区选择
for session in model.sessions { model.closeSession(session) }
check(model.sessions.isEmpty, "关闭全部提示词窗格")
check(model.functionPage == nil, "没有打开的提示词时回到工作区选择")

// 拖动落点规则：功能区嵌入、窗口内取消、窗口外独立
let dropWindow = CGRect(x: 0, y: 0, width: 1200, height: 700)
let dropPanel = CGRect(x: 900, y: 0, width: 300, height: 700)
check(FunctionPanelDropRules.action(at: CGPoint(x: 1000, y: 200),
                                    panelRect: dropPanel,
                                    windowRect: dropWindow) == .embed,
      "拖到功能区时嵌入")
check(FunctionPanelDropRules.action(at: CGPoint(x: 200, y: 200),
                                    panelRect: dropPanel,
                                    windowRect: dropWindow) == .cancel,
      "拖到窗口内其他位置时取消")
check(FunctionPanelDropRules.action(at: CGPoint(x: 1300, y: 200),
                                    panelRect: dropPanel,
                                    windowRect: dropWindow) == .detach,
      "拖到窗口外时独立打开")

var branchHexes = Set<String>()
for id in 2...80 {
    let hex = BranchPalette.hex(forBranchID: id, isMain: false)
    check(branchHexes.insert(hex).inserted, "分支颜色不重复：\(id)")
    check(hex != BranchPalette.mainlineHex, "分支颜色不与主线重复：\(id)")
}
check(BranchPalette.hex(forBranchID: 1, isMain: true) == "#5DADE2", "主线颜色固定")
check(branchHexes.count == 79, "分支颜色覆盖足够多且互不重复")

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
model.selectPlaceholderColor(index: 2)
check(model.placeholderActiveIndex == 2, "选中第二个颜色用于预览")

// 外观设置：只测偏好保存和输入校验，不初始化 NSApplication。
let settingsSuite = "PromptShelf.ViewState.Settings"
UserDefaults.standard.removePersistentDomain(forName: settingsSuite)
let settingsDefaults = UserDefaults(suiteName: settingsSuite)!
let settings = AppSettings(defaults: settingsDefaults)
settings.language = .korean
check(settingsDefaults.string(forKey: "PromptShelf.language") == "ko", "语言偏好写入 UserDefaults")
settings.accentHex = "#1A2B3C"
check(settingsDefaults.string(forKey: "PromptShelf.accentHex") == "#1A2B3C", "高亮色写入 UserDefaults")
check(settings.accentHex == "#1A2B3C", "高亮色回读")
check(AppSettings.normalizedHex("e8a23a") == "#E8A23A", "高亮色补 # 并大写")
check(AppSettings.normalizedHex("#GGGGGG") == nil, "非法高亮色被拒绝")

let storageRoot = FileManager.default.temporaryDirectory
    .appendingPathComponent("PromptShelf-Storage-\(UUID().uuidString)", isDirectory: true)
try FileManager.default.createDirectory(at: storageRoot, withIntermediateDirectories: true)
let storageDatabase = storageRoot.appendingPathComponent("prompts.sqlite")
try model.store.snapshotDatabase(to: storageDatabase)
settings.storageFolderPath = storageRoot.path
check(settingsDefaults.string(forKey: "PromptShelf.storageFolder") == storageRoot.path,
      "存储文件夹写入 UserDefaults")
let resolvedStorage = try settings.resolvedDatabaseURL(override: nil)
check(resolvedStorage.standardizedFileURL == storageDatabase.standardizedFileURL,
      "自定义存储位置解析到 prompts.sqlite")
let emptyStorage = storageRoot.appendingPathComponent("empty", isDirectory: true)
try FileManager.default.createDirectory(at: emptyStorage, withIntermediateDirectories: true)
settings.storageFolderPath = emptyStorage.path
do {
    _ = try settings.resolvedDatabaseURL(override: nil)
    check(false, "缺少数据库的自定义存储位置应报错")
} catch {}
settings.storageFolderPath = nil
let defaultStorage = try settings.resolvedDatabaseURL(override: nil)
check(defaultStorage == AppSettings.defaultStorageDirectory.appendingPathComponent("prompts.sqlite"),
      "清除自定义位置后回到默认目录")

let migrationRoot = storageRoot.appendingPathComponent("migration", isDirectory: true)
try FileManager.default.createDirectory(at: migrationRoot, withIntermediateDirectories: true)
settings.storageFolderPath = migrationRoot.path
settings.pendingStorageSourcePath = model.store.database.url.path
try settings.performPendingStorageMigrationIfNeeded()
let migratedStorage = migrationRoot.appendingPathComponent("prompts.sqlite")
check(FileManager.default.fileExists(atPath: migratedStorage.path), "启动迁移生成目标数据库")
let migratedCustom = try LibraryStore(databaseURL: migratedStorage)
check(migratedCustom.prompts.count == model.store.prompts.count, "启动迁移保留提示词")
check(settings.pendingStorageSourcePath == nil, "启动迁移完成后清除标记")
settings.storageFolderPath = nil
try? FileManager.default.removeItem(at: storageRoot)
UserDefaults.standard.removePersistentDomain(forName: settingsSuite)

// 同步接收新版本后，已打开的草稿窗格要跟随新的工作节点。
let refreshSyncRoot = dir.appendingPathComponent("editor-sync", isDirectory: true)
try FileManager.default.createDirectory(at: refreshSyncRoot, withIntermediateDirectories: true)
let refreshSender = try LibraryStore(databaseURL: dir.appendingPathComponent("editor-sync-a.sqlite"))
let refreshReceiver = try LibraryStore(databaseURL: dir.appendingPathComponent("editor-sync-b.sqlite"))
let refreshSenderEngine = SyncEngine(store: refreshSender)
_ = try refreshSenderEngine.configure(kind: "cloud", path: refreshSyncRoot.path)
_ = try SyncEngine(store: refreshReceiver).configure(kind: "cloud", path: refreshSyncRoot.path)
let refreshPromptID = try refreshSender.createDraftPrompt(folderID: nil)
try refreshSender.saveDraft(promptID: refreshPromptID, title: "同步编辑器", body: "旧正文", tags: "")
_ = try refreshSender.commit(promptID: refreshPromptID, versionName: "", summary: "初版", details: "")
_ = try refreshSenderEngine.scanV2()
let refreshModel = LibraryViewModel(store: refreshReceiver)
check(!refreshModel.syncEnabled, "同步默认关闭")
refreshModel.autoSyncTick()
check(refreshReceiver.prompts.isEmpty && refreshModel.syncStatus == nil, "关闭同步不扫描共享目录")
refreshModel.setSyncEnabled(true)
refreshModel.autoSyncTick()
waitFor { !refreshReceiver.prompts.isEmpty }
let refreshLocalID = refreshReceiver.prompts.first!.id
refreshModel.openPrompt(refreshLocalID)
let refreshSession = refreshModel.activeSession!
refreshSession.revisionID = refreshReceiver.prompts.first!.baseID
check(refreshSession.isEditingDraft, "同步前窗格正在编辑工作草稿")
try refreshSender.saveDraft(promptID: refreshPromptID, title: "同步编辑器", body: "新正文", tags: "")
_ = try refreshSender.commit(promptID: refreshPromptID, versionName: "", summary: "新版", details: "")
_ = try refreshSenderEngine.scanV2()
refreshModel.autoSyncTick()
waitFor { refreshSession.draftBody == "新正文" }
check(refreshSession.draftBody == "新正文", "同步后当前编辑器正文自动刷新")
check(refreshSession.revisionID == refreshReceiver.prompts.first!.baseID && refreshSession.isEditingDraft,
      "同步后当前编辑器跟随新的工作节点")
let previewID = refreshSession.revisions.first { $0.id != refreshSession.revisionID }!.id
refreshSession.revisionID = previewID
try refreshSender.saveDraft(promptID: refreshPromptID, title: "同步编辑器", body: "第三版正文", tags: "")
_ = try refreshSender.commit(promptID: refreshPromptID, versionName: "", summary: "第三版", details: "")
_ = try refreshSenderEngine.scanV2()
refreshModel.autoSyncTick()
waitFor { refreshSession.draftBody == "第三版正文" }
check(refreshSession.revisionID == previewID && refreshSession.draftBody == "第三版正文",
      "同步刷新保留用户主动查看的旧版本")

let mailboxRefreshRoot = dir.appendingPathComponent("editor-mailbox", isDirectory: true)
try FileManager.default.createDirectory(at: mailboxRefreshRoot, withIntermediateDirectories: true)
let mailboxSender = try LibraryStore(databaseURL: dir.appendingPathComponent("editor-mailbox-a.sqlite"))
let mailboxReceiver = try LibraryStore(databaseURL: dir.appendingPathComponent("editor-mailbox-b.sqlite"))
let mailboxSenderEngine = SyncEngine(store: mailboxSender)
_ = try mailboxSenderEngine.configure(kind: "cloud", path: mailboxRefreshRoot.path)
_ = try SyncEngine(store: mailboxReceiver).configure(kind: "cloud", path: mailboxRefreshRoot.path)
let mailboxRefreshID = try mailboxSender.createDraftPrompt(folderID: nil, defaultTitle: "邮箱编辑器")
try mailboxSender.saveDraft(promptID: mailboxRefreshID, title: "邮箱编辑器", body: "初始", tags: "")
_ = try mailboxSender.commit(promptID: mailboxRefreshID, versionName: "v1", note: "")
_ = try mailboxSenderEngine.scanV2()
let mailboxRefreshModel = LibraryViewModel(store: mailboxReceiver)
mailboxRefreshModel.setSyncEnabled(true)
mailboxRefreshModel.autoSyncTick()
waitFor { mailboxReceiver.prompts.count == 1 }
mailboxRefreshModel.openPrompt(mailboxReceiver.prompts[0].id)
let mailboxRefreshSession = mailboxRefreshModel.activeSession!
try mailboxSender.saveDraft(promptID: mailboxRefreshID, title: "邮箱编辑器", body: "远端新正文", tags: "")
_ = try mailboxSender.commit(promptID: mailboxRefreshID, versionName: "v2", note: "")
_ = try mailboxSenderEngine.scanV2()
mailboxRefreshModel.retrySyncNow()
waitFor { mailboxRefreshSession.draftBody == "远端新正文" }
check(mailboxRefreshSession.draftBody == "远端新正文", "邮箱快照接收后当前编辑器原位刷新")
mailboxRefreshModel.setSyncEnabled(false)
check(mailboxRefreshModel.syncStatus == nil && !mailboxRefreshModel.syncHasAttention,
      "关闭同步立即恢复中性状态")

// Mac 与 Go 在 macOS 上可直接打开同一个数据库；另一进程的写入没有同步事件。
let sharedURL = dir.appendingPathComponent("shared-process.sqlite")
let sharedWriter = try LibraryStore(databaseURL: sharedURL)
let sharedID = try sharedWriter.createDraftPrompt(folderID: nil)
try sharedWriter.saveDraft(promptID: sharedID, title: "跨进程刷新", body: "初始内容", tags: "")
_ = try sharedWriter.commit(promptID: sharedID, versionName: "", summary: "", details: "")
let sharedReader = try LibraryStore(databaseURL: sharedURL)
let sharedModel = LibraryViewModel(store: sharedReader)
sharedModel.openPrompt(sharedID)
let sharedSession = sharedModel.activeSession!
try sharedWriter.saveDraft(promptID: sharedID, title: "跨进程刷新", body: "另一进程更新", tags: "")
_ = try sharedWriter.commit(promptID: sharedID, versionName: "", summary: "", details: "")
sharedModel.autoSyncTick()
check(sharedSession.draftBody == "另一进程更新", "共享数据库变化后无需切换提示词即刷新")
check(sharedSession.revisions.count == 2 && sharedSession.revisionID == sharedReader.prompts.first?.baseID,
      "共享数据库的新版本自动显示在当前编辑窗格")
sharedSession.draftBody = "本机未保存输入"
try sharedWriter.saveDraft(promptID: sharedID, title: "跨进程刷新", body: "再次更新", tags: "")
sharedModel.autoSyncTick()
check(sharedSession.draftBody == "本机未保存输入", "共享数据库刷新不覆盖未保存输入")
sharedSession.draftBody = "另一进程更新"
sharedModel.autoSyncTick()
check(sharedSession.draftBody == "再次更新", "结束编辑后接收待刷新的数据库变化")

let missingSyncRoot = dir.appendingPathComponent("missing-sync-root")
try FileManager.default.createDirectory(at: missingSyncRoot, withIntermediateDirectories: true)
let failureStore = try LibraryStore(databaseURL: dir.appendingPathComponent("failed-sync.sqlite"))
_ = try SyncEngine(store: failureStore).configure(kind: "cloud", path: missingSyncRoot.path)
try FileManager.default.removeItem(at: missingSyncRoot)
let failureModel = LibraryViewModel(store: failureStore)
failureModel.setSyncEnabled(true)
let tickStarted = Date()
failureModel.autoSyncTick()
check(Date().timeIntervalSince(tickStarted) < 0.5, "同步目录失效时主线程不等待扫描")
waitFor { failureModel.syncMessage != nil }
check(failureModel.syncMessage != nil && failureModel.syncStatus == .red,
      "后台同步失败会显示状态而不阻断编辑")

// 放弃修改必须同时清除窗格输入和已暂存到数据库的误改。
let discardID = try store.createDraftPrompt(folderID: nil)
try store.loadRevisions(for: discardID)
try store.saveDraft(promptID: discardID, title: "已提交标题", body: "已提交正文", tags: "保留标签")
let discardRoot = try store.commit(promptID: discardID, versionName: "", summary: "", details: "")
let discardSession = EditorSession(store: store, promptID: discardID) { error in fatalError(error) }
check(!discardSession.canDiscardCurrentChanges, "未修改的末节点不显示放弃修改")
discardSession.title = "误改标题"
discardSession.draftBody = "误改正文"
check(discardSession.canDiscardCurrentChanges, "未暂存的误改可放弃")
discardSession.discardCurrentChanges()
check(discardSession.title == "已提交标题" && discardSession.draftBody == "已提交正文",
      "放弃后恢复当前提交内容")
discardSession.draftBody = "已经暂存的误改"
check(discardSession.saveDraft(), "误改可以暂存")
check(discardSession.canDiscardCurrentChanges, "已暂存的误改仍可放弃")
discardSession.discardCurrentChanges()
check(discardSession.draftBody == "已提交正文" &&
      store.prompts.first(where: { $0.id == discardID })?.body == "已提交正文" &&
      discardSession.revisionID == discardRoot, "放弃后数据库和当前窗格都回到提交快照")
check(store.prompts.first(where: { $0.id == discardID })?.tags == "保留标签",
      "放弃版本正文不清除提示词级标签")
check(!discardSession.canDiscardCurrentChanges, "放弃后按钮再次隐藏")
_ = try store.newBranch(promptID: discardID, from: discardRoot, name: "待放弃分支")
discardSession.refreshDraftFields()
try discardSession.loadGraph()
discardSession.revisionID = store.prompts.first(where: { $0.id == discardID })?.baseID
let discardPendingID = discardSession.revisionID!
check(!discardSession.canDiscardCurrentChanges, "未修改的虚节点不显示放弃修改")
discardSession.draftBody = "虚节点误改"
check(discardSession.saveDraft(), "虚节点误改可以暂存")
check(discardSession.canDiscardCurrentChanges, "已暂存的虚节点误改可放弃")
discardSession.discardCurrentChanges()
check(!store.revisions.contains(where: { $0.id == discardPendingID }) &&
      discardSession.revisionID == discardRoot && discardSession.draftBody == "已提交正文",
      "放弃虚节点后回到来源提交")
let firstDraftID = try store.createDraftPrompt(folderID: nil)
let firstDraftSession = EditorSession(store: store, promptID: firstDraftID) { error in fatalError(error) }
firstDraftSession.draftBody = "尚未提交的正文"
check(firstDraftSession.saveDraft(), "首次草稿可暂存")
firstDraftSession.discardCurrentChanges()
check(firstDraftSession.draftBody.isEmpty && firstDraftSession.title == AppLocalization.string("未命名提示词") &&
      store.prompts.first(where: { $0.id == firstDraftID })?.body.isEmpty == true,
      "放弃首次草稿后清空已暂存内容")

print("View model tests passed")
