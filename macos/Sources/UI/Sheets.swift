import SwiftUI

struct FormSheet: View {
    @ObservedObject var model: LibraryViewModel
    let kind: LibrarySheet
    @FocusState private var nameFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(LocalizedStringKey(kind.title)).font(.headline)
            switch kind {
            case .commit:
                TextField("简要备注（可选，显示在版本树中）", text: $model.commitSummary)
                Text("详细备注：按 1、2、3 等条目记录具体修改")
                    .font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $model.commitDetails)
                    .font(.body).frame(height: 150)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.gray.opacity(0.3)))
                TextField("版本名（可选，显示在节点旁）", text: $model.versionName)
                if model.selectedRevision?.pending == true {
                    Label("提交后这个虚节点会变为正式节点", systemImage: "circle.dashed")
                        .font(.caption)
                        .foregroundStyle(.blue)
                } else if model.selectedRevision != nil {
                    Label("提交后会新增一个正式节点", systemImage: "plus.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .newFolder, .renameFolder:
                TextField("文件夹名称", text: $model.folderName).focused($nameFieldFocused)
            case .renamePrompt:
                TextField("提示词名称", text: $model.promptName).focused($nameFieldFocused)
                Text("只修改名称，正文、标签、简介和版本历史都不会改变。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .newBranch:
                TextField("分支名称", text: $model.branchName)
                Text("创建后会立即生成一个虚化的暂存节点，可以直接暂存或提交；提交后节点变实。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .renameRevision:
                TextField("节点版本名（留空时显示 v#）", text: $model.revisionName)
            case .mergeRevision:
                mergeFields
            }
            if kind == .newFolder && model.folderID != nil {
                Text("将建在所选文件夹内").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("取消") { model.cancelFolderSheet() }
                    .keyboardShortcut(.cancelAction)
                Button(confirmLabel) { model.confirmFolderSheet() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.folderSheetConfirmDisabled(kind))
            }
        }
        .padding(20).frame(width: 440)
        .onAppear {
            if kind == .newFolder || kind == .renameFolder || kind == .renamePrompt {
                nameFieldFocused = true
            }
        }
    }

    private var confirmLabel: String {
        switch kind {
        case .commit: "确认提交"
        case .mergeRevision: "合并"
        default: "保存"
        }
    }

    @ViewBuilder
    private var mergeFields: some View {
        if let source = model.mergeSourceRevision {
            HStack(spacing: 6) {
                Text("来源")
                    .foregroundStyle(.secondary)
                Text("\(model.branchName(for: source.branchID)) · \(model.versionLabel(source))")
                    .fontWeight(.medium)
            }
            .font(.caption)
        }
        if model.mergeTargetBranches.isEmpty {
            Text("没有可合并的目标分支")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Picker("合并到", selection: $model.mergeTargetBranchID) {
                ForEach(model.mergeTargetBranches) { branch in
                    Text("\(model.branchDisplayName(branch)) · \(model.branchTipLabel(branch))")
                        .tag(Optional(branch.id))
                }
            }
            .pickerStyle(.menu)
        }
        Text("合并会在目标分支末端新建一个节点，复制来源节点的标题、正文、占位符与备注，并用虚线连接来源节点。新节点会按目标分支与来源分支各占一半颜色。")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        if model.draftDiffersFromBase {
            Label("当前草稿有未提交修改，合并后工作起点会切到新节点，当前草稿会被替换。",
                  systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct EditorFormSheet: View {
    @ObservedObject var session: EditorSession
    let kind: LibrarySheet

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(LocalizedStringKey(kind.title)).font(.headline)
            switch kind {
            case .commit:
                TextField("简要备注（可选，显示在版本树中）", text: $session.commitSummary)
                Text("详细备注：按 1、2、3 等条目记录具体修改")
                    .font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $session.commitDetails)
                    .font(.body).frame(height: 150)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.gray.opacity(0.3)))
                TextField("版本名（可选，显示在节点旁）", text: $session.versionName)
                if session.selectedRevision?.pending == true {
                    Label("提交后这个虚节点会变为正式节点", systemImage: "circle.dashed")
                        .font(.caption)
                        .foregroundStyle(.blue)
                } else if session.selectedRevision != nil {
                    Label("提交后会新增一个正式节点", systemImage: "plus.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .newBranch:
                TextField("分支名称", text: $session.branchName)
                Text("创建后会立即生成一个虚化的暂存节点，可以直接暂存或提交；提交后节点变实。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .renameRevision:
                TextField("节点版本名（留空时显示 v#）", text: $session.revisionName)
            case .mergeRevision:
                mergeFields
            default:
                EmptyView()
            }
            HStack {
                Spacer()
                Button("取消") { session.cancelSheet() }
                    .keyboardShortcut(.cancelAction)
                Button(confirmLabel) { session.confirmSheet() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(session.sheetConfirmDisabled(kind))
            }
        }
        .padding(20).frame(width: 440)
    }

    private var confirmLabel: String {
        switch kind {
        case .commit: "确认提交"
        case .mergeRevision: "合并"
        default: "保存"
        }
    }

    @ViewBuilder
    private var mergeFields: some View {
        if let source = session.mergeSourceRevision {
            HStack(spacing: 6) {
                Text("来源")
                    .foregroundStyle(.secondary)
                Text("\(session.branchName(for: source.branchID)) · \(session.versionLabel(source))")
                    .fontWeight(.medium)
            }
            .font(.caption)
        }
        if session.mergeTargetBranches.isEmpty {
            Text("没有可合并的目标分支")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Picker("合并到", selection: $session.mergeTargetBranchID) {
                ForEach(session.mergeTargetBranches) { branch in
                    Text("\(session.branchDisplayName(branch)) · \(session.branchTipLabel(branch))")
                        .tag(Optional(branch.id))
                }
            }
            .pickerStyle(.menu)
        }
        Text("合并会在目标分支末端新建一个节点，复制来源节点的标题、正文、占位符与备注，并用虚线连接来源节点。新节点会按目标分支与来源分支各占一半颜色。")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        if session.draftDiffersFromBase {
            Label("当前草稿有未提交修改，合并后工作起点会切到新节点，当前草稿会被替换。",
                  systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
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
                    .keyboardShortcut(.cancelAction)
                Button("保存草稿") { model.saveWorkbenchAsPrompt() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.workbenchTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(20).frame(width: 380)
    }
}
