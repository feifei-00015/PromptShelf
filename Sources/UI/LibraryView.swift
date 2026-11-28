import SwiftUI

struct LibraryView: View {
    @ObservedObject var model: LibraryViewModel

    var body: some View {
        HStack(spacing: 0) {
            ExplorerPane(model: model).frame(width: model.sidebarWidth)
            ResizeHandle(width: $model.sidebarWidth, range: 170...460, direction: 1)
            Group {
                if model.workbenchMode {
                    VStack(spacing: 0) {
                        HStack {
                            Text("工作台编辑").font(.headline)
                            Spacer()
                            Button("保存工作台") { model.saveWorkbenchNow() }
                                .keyboardShortcut("s", modifiers: .command)
                        }
                        .padding(.horizontal, 18).frame(height: 54)
                        Divider()
                        WorkbenchEditorView(model: model)
                    }.frame(maxWidth: .infinity)
                } else {
                    EditorPane(model: model).frame(maxWidth: .infinity)
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
            ResizeHandle(width: $model.historyWidth, range: 240...700, direction: -1)
            VStack(spacing: 0) {
                HStack { ModePicker(model: model); Spacer() }
                    .padding(.horizontal, 12).frame(height: 44)
                Divider()
                if model.workbenchMode {
                    WorkbenchPanel(model: model)
                } else {
                    HistoryPane(model: model)
                }
            }.frame(width: model.historyWidth)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .bottomTrailing) {
            if !model.workbenchMode,
               let prompt = model.selectedPrompt,
               prompt.deletedAt == nil {
                let mainTipID = model.store.branches.first(where: { $0.originID == nil })?.tipID
                Button { model.checkoutMainLine() } label: {
                    Label("回到主线", systemImage: "arrow.down.to.line")
                        .font(.caption)
                        .padding(.horizontal, 11)
                        .frame(height: 30)
                        .background(.regularMaterial, in: Capsule())
                        .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
                        .shadow(color: Color.black.opacity(0.10), radius: 6, y: 2)
                }
                .buttonStyle(.plain)
                .disabled(mainTipID == nil)
                .opacity(mainTipID == nil ? 0.45 : 1)
                .help("回到主线最新版本")
                .padding(.trailing, 14)
                .padding(.bottom, 12)
            }
        }
        .sheet(item: $model.sheet) { kind in FormSheet(model: model, kind: kind) }
        .sheet(isPresented: $model.showSaveWorkbench) { SaveWorkbenchSheet(model: model) }
        .alert("已保存为新提示词草稿", isPresented: Binding(
            get: { model.workbenchSavedID != nil },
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
        } message: { Text(model.errorMessage ?? "") }
        .confirmationDialog("永久删除这个提示词及全部版本？", isPresented: Binding(
            get: { model.confirmPurgePromptID != nil },
            set: { if !$0 { model.confirmPurgePromptID = nil } })) {
            Button("永久删除", role: .destructive) {
                if let id = model.confirmPurgePromptID { model.purgePrompt(id) }
            }
            Button("取消", role: .cancel) { model.confirmPurgePromptID = nil }
        } message: { Text("此操作无法恢复。") }
        .confirmationDialog("彻底删除这个灰色节点？", isPresented: Binding(
            get: { model.confirmPurgeRevisionID != nil },
            set: { if !$0 { model.confirmPurgeRevisionID = nil } })) {
            Button("彻底删除", role: .destructive) {
                if let id = model.confirmPurgeRevisionID { model.purgeArchivedRevision(id) }
            }
            Button("取消", role: .cancel) { model.confirmPurgeRevisionID = nil }
        } message: { Text("前后版本会直接连接，删除后无法恢复。") }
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
        .confirmationDialog("草稿尚未正式提交", isPresented: $model.showRouteChoice) {
            Button("提交后切换") {
                model.commitThenRoute = true
                model.sheet = .commit
            }
            Button("放弃修改并切换", role: .destructive) { model.discardRouteChanges() }
            Button("取消", role: .cancel) { model.cancelRoute() }
        } message: { Text("切换工作起点会替换当前草稿。") }
        .onReceive(Timer.publish(every: 300, on: .main, in: .common).autoconnect()) { _ in
            model.autoSaveTick()
        }
        .onDisappear { model.flush() }
    }
}