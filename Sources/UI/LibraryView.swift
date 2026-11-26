import SwiftUI

struct LibraryView: View {
    @ObservedObject var model: LibraryViewModel
    @State private var resizeStart: CGFloat?

    var body: some View {
        HStack(spacing: 0) {
            if model.libraryVisible {
                FolderPane(model: model).frame(width: 180)
                Divider()
                PromptPane(model: model).frame(width: 205)
                Divider()
            }
            Group {
                if model.workbenchMode {
                    VStack(spacing: 0) {
                        HStack {
                            SidebarControls(model: model)
                            if !model.historyVisible { ModePicker(model: model) }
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
            if model.historyVisible {
                Rectangle().fill(Color.gray.opacity(0.3)).frame(width: 5)
                    .gesture(DragGesture().onChanged { value in
                        if resizeStart == nil { resizeStart = model.historyWidth }
                        model.historyWidth = min(700, max(240, (resizeStart ?? model.historyWidth) - value.translation.width))
                    }.onEnded { _ in resizeStart = nil })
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
        }
        .background(Color(nsColor: .windowBackgroundColor))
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
        .confirmationDialog("删除文件夹？", isPresented: $model.confirmDeleteFolder) {
            Button("删除文件夹", role: .destructive) { model.deleteSelectedFolder() }
        } message: { Text("其中的提示词和子文件夹会移到「全部提示词」下，不会删除。") }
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