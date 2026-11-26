import SwiftUI

struct EditorPane: View {
    @ObservedObject var model: LibraryViewModel
    @FocusState private var titleFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let prompt = model.selectedPrompt {
                header(prompt)
                Divider()
                if prompt.deletedAt != nil {
                    trashPreview(prompt)
                } else if let revision = model.selectedRevision {
                    revisionPreview(revision)
                } else {
                    draftEditor(prompt)
                }
                if prompt.deletedAt == nil { bottomBar(prompt) }
            } else {
                HStack {
                    SidebarControls(model: model)
                    if !model.historyVisible { ModePicker(model: model) }
                    Spacer()
                }
                .padding(.horizontal, 18).frame(height: 54)
                Divider()
                ContentUnavailableView("选择一个提示词", systemImage: "doc.text",
                                       description: Text("可以从左侧文件夹中查找，或点击 + 新建"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func header(_ prompt: Prompt) -> some View {
        HStack {
            SidebarControls(model: model)
            if !model.historyVisible { ModePicker(model: model) }
            Spacer()
            if prompt.deletedAt != nil {
                if prompt.trashFolderID == nil {
                    Button("恢复提示词") { model.restorePrompt(prompt.id) }
                } else {
                    Button("恢复提示词") {}
                        .disabled(true)
                        .help("请先在垃圾桶中恢复它所在的文件夹")
                }
                Button("永久删除", role: .destructive) { model.confirmPurgePromptID = prompt.id }
            } else if model.selectedRevision == nil {
                Button("复制") { model.copy(model.draftBody) }
                    .disabled(model.draftBody.isEmpty)
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                Button("保存草稿") { _ = model.saveDraft() }
                    .disabled(!model.hasChanges)
                    .keyboardShortcut("s", modifiers: .command)
                Button("提交版本") {
                    model.commitThenRoute = false
                    model.sheet = .commit
                }
            } else if let revision = model.selectedRevision {
                Button("复制此版本") { model.copy(revision.body) }
                if revision.archived {
                    Button("恢复灰色节点") { model.unarchive(revision) }
                } else {
                    Button("回到此版本") { model.requestRoute(.revision(revision.id)) }
                    Button("从这里新建分支") { model.showNewBranch(from: revision.id) }
                }
            }
        }
        .padding(.horizontal, 18).frame(height: 54)
    }

    private func draftEditor(_ prompt: Prompt) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("标题", text: $model.title)
                .font(.title2).textFieldStyle(.plain)
                .focused($titleFocused)
            HStack {
                Image(systemName: "tag").foregroundStyle(.secondary)
                TextField("标签，用英文逗号分隔", text: $model.tags).textFieldStyle(.plain)
            }
            .font(.subheadline)
            Divider()
            PlaceholderEditor(identity: .prompt(prompt.id), text: $model.draftBody,
                              styles: $model.placeholderStyles, insertion: $model.placeholderInsertion)
        }
        .padding(18)
        .task(id: prompt.id) {
            if prompt.version == 0 { titleFocused = true }
        }
    }

    private func trashPreview(_ prompt: Prompt) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(prompt.title).font(.title2)
            if !prompt.tags.isEmpty { Text(prompt.tags).foregroundStyle(.secondary) }
            Divider()
            ScrollView {
                Text(prompt.body).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func revisionPreview(_ revision: Revision) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(revision.title).font(.title2)
            Text("#\(revision.number)\(revision.versionName.isEmpty ? "" : " · \(revision.versionName)") · \(revision.createdAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption).foregroundStyle(.secondary)
            if !revision.summary.isEmpty { Text("简要备注：\(revision.summary)").font(.subheadline) }
            if !revision.details.isEmpty { Text(revision.details).font(.subheadline).textSelection(.enabled) }
            if !revision.tags.isEmpty { Text(revision.tags).font(.caption).foregroundStyle(.secondary) }
            Divider()
            ScrollView {
                Text(revision.body).font(.body.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func bottomBar(_ prompt: Prompt) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                if model.selectedRevision == nil {
                    Button {
                        model.placeholderLabel = ""
                        model.showPlaceholderPopover = true
                    } label: {
                        Label("插入占位符", systemImage: "tag")
                    }
                    .popover(isPresented: $model.showPlaceholderPopover, arrowEdge: .top) {
                        PlaceholderComposer(model: model)
                    }
                }
                Spacer()
                Button(role: .destructive) {
                    if let id = model.selectedRevision?.id ?? prompt.baseID {
                        model.requestRoute(.removeVersion(id))
                    }
                } label: {
                    Label("删除当前版本", systemImage: "trash")
                }
                .disabled(model.removeVersionReason != nil)
                .help(model.removeVersionReason ?? "移到灰色节点并回到上一版")
            }
            .font(.caption).padding(12)
        }
    }
}