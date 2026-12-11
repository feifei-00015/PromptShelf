import Combine
import SwiftUI

struct LibraryView: View {
    @ObservedObject var model: LibraryViewModel

    var body: some View {
        GeometryReader { geometry in
            let minPanel = model.functionPage == .workbench
                ? FunctionPanelMetrics.minWorkbenchWidth
                : FunctionPanelMetrics.minHistoryWidth
            let maxPanel = max(minPanel + 40,
                               min(FunctionPanelMetrics.maxWidth, geometry.size.width - 360))
            let panelWidth = min(model.functionPanelWidth, maxPanel)

            HStack(spacing: 0) {
                ExplorerPane(model: model).frame(width: model.sidebarWidth)
                ResizeHandle(width: $model.sidebarWidth, range: 170...460, direction: 1)
                MultiEditorView(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .textBackgroundColor))
                if !model.functionPanelCollapsed {
                    ResizeHandle(width: panelWidthBinding(limit: maxPanel),
                                 range: minPanel...maxPanel,
                                 direction: -1)
                }
                FunctionPanelView(model: model, width: panelWidth)
            }
            .background(Color(nsColor: .windowBackgroundColor))
            .overlay(alignment: .bottomTrailing) {
                if model.functionPage == .versionTree,
                   !model.functionPanelCollapsed,
                   let session = model.activeSession,
                   let prompt = session.selectedPrompt,
                   prompt.deletedAt == nil,
                   session.branches.first(where: { $0.originID == nil })?.tipID != nil {
                    Button { session.selectMainLineTip() } label: {
                        Label("回到主线", systemImage: "arrow.down.to.line")
                            .font(.caption)
                            .padding(.horizontal, 11)
                            .frame(height: 30)
                            .background(.regularMaterial, in: Capsule())
                            .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
                            .shadow(color: Color.black.opacity(0.10), radius: 6, y: 2)
                    }
                    .buttonStyle(.plain)
                    .help("选中并回到主线最后一个节点")
                    .padding(.trailing, 14)
                    .padding(.bottom, 12)
                }
            }
        }
        .sheet(item: $model.folderSheet) { kind in FormSheet(model: model, kind: kind) }
        .sheet(isPresented: Binding(
            get: { model.showSaveWorkbench && !model.detachedFunctionPages.contains(.workbench) },
            set: { if !$0 { model.showSaveWorkbench = false } })) {
            SaveWorkbenchSheet(model: model)
        }
        .alert("已保存为新提示词草稿", isPresented: Binding(
            get: { model.workbenchSavedID != nil && !model.detachedFunctionPages.contains(.workbench) },
            set: { if !$0 { model.workbenchSavedID = nil } })) {
            Button("查看新提示词") {
                if let id = model.workbenchSavedID { model.choosePrompt(id) }
                model.workbenchSavedID = nil
            }
            Button("继续编辑工作台") { model.workbenchSavedID = nil }
        }
        .alert("操作失败", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } })) {
            Button("好") { model.errorMessage = nil }
        } message: { Text(LocalizedStringKey(model.errorMessage ?? "")) }
        .confirmationDialog("永久删除这个提示词及全部版本？", isPresented: Binding(
            get: { model.confirmPurgePromptID != nil },
            set: { if !$0 { model.confirmPurgePromptID = nil } })) {
            Button("永久删除", role: .destructive) {
                if let id = model.confirmPurgePromptID { model.purgePrompt(id) }
            }
            Button("取消", role: .cancel) { model.confirmPurgePromptID = nil }
        } message: { Text("此操作无法恢复。") }
        .confirmationDialog("将文件夹移入垃圾桶？", isPresented: $model.confirmDeleteFolder) {
            Button("移入垃圾桶", role: .destructive) { model.deleteSelectedFolder() }
        } message: { Text("文件夹、子文件夹和其中的提示词会一起进入垃圾桶，可从垃圾桶整体恢复。") }
        .confirmationDialog("清空垃圾桶？", isPresented: $model.confirmPurgeAllTrash) {
            Button("全部永久删除", role: .destructive) { model.purgeAllTrash() }
            Button("取消", role: .cancel) { model.confirmPurgeAllTrash = false }
        } message: { Text("垃圾桶中的 \(model.trashItemCount) 个条目会被永久删除，无法恢复。") }
        .confirmationDialog("永久删除这个文件夹？", isPresented: Binding(
            get: { model.confirmPurgeFolderID != nil },
            set: { if !$0 { model.confirmPurgeFolderID = nil } })) {
            Button("永久删除", role: .destructive) {
                if let id = model.confirmPurgeFolderID,
                   let folder = model.store.trashedFolders.first(where: { $0.id == id }) {
                    model.purgeTrashedFolder(folder)
                }
            }
            Button("取消", role: .cancel) { model.confirmPurgeFolderID = nil }
        } message: { Text("文件夹及其中的提示词会被永久删除，无法恢复。") }
        .onReceive(Timer.publish(every: 300, on: .main, in: .common).autoconnect()) { _ in
            model.autoSaveTick()
        }
        .onReceive(model.store.objectWillChange.debounce(for: .milliseconds(250), scheduler: RunLoop.main)) { _ in
            model.autoSyncTick()
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            model.autoSyncTick()
        }
        .onAppear { model.autoSyncTick() }
        .onDisappear { model.flush() }
    }

    private func panelWidthBinding(limit: CGFloat) -> Binding<CGFloat> {
        Binding(
            get: { min(model.functionPanelWidth, limit) },
            set: { value in
                if model.functionPage == .workbench {
                    model.workbenchPanelWidth = value
                } else {
                    model.historyWidth = value
                }
            }
        )
    }
}
