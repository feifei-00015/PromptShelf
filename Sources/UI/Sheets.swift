import SwiftUI

struct FormSheet: View {
    @ObservedObject var model: LibraryViewModel
    let kind: LibrarySheet

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(kind.title).font(.headline)
            switch kind {
            case .commit:
                TextField("简要备注（显示在版本树中）", text: $model.commitSummary)
                Text("详细备注：按 1、2、3 等条目记录具体修改")
                    .font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $model.commitDetails)
                    .font(.body).frame(height: 150)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.gray.opacity(0.3)))
                TextField("版本名（可选，不显示在树上）", text: $model.versionName)
            case .newFolder, .renameFolder:
                TextField("文件夹名称", text: $model.folderName)
            case .newBranch, .renameBranch:
                TextField("分支名称", text: $model.branchName)
            }
            if kind == .newFolder && model.folderID != nil {
                Text("将建在所选文件夹内").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("取消") { model.cancelSheet() }
                Button(kind == .commit ? "确认提交" : "保存") { model.confirmSheet() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.sheetConfirmDisabled(kind))
            }
        }
        .padding(20).frame(width: 440)
    }
}

struct SaveWorkbenchSheet: View {
    @ObservedObject var model: LibraryViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("另存为新提示词").font(.headline)
            TextField("标题", text: $model.workbenchTitle)
            TextField("标签，用英文逗号分隔", text: $model.workbenchTags)
            Picker("文件夹", selection: $model.workbenchFolderID) {
                Text("未分类").tag(Int?.none)
                ForEach(model.store.folders) { folder in
                    Text(folder.name).tag(Optional(folder.id))
                }
            }
            HStack {
                Spacer()
                Button("取消") { model.showSaveWorkbench = false }
                Button("保存草稿") { model.saveWorkbenchAsPrompt() }
                    .disabled(model.workbenchTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(20).frame(width: 380)
    }
}