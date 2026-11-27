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
                    if model.isComparingRevision, let parent = model.revisionParent {
                        CompareView(old: parent, new: revision) {
                            model.isComparingRevision = false
                        }
                    } else {
                        revisionPreview(revision)
                    }
                } else {
                    draftEditor(prompt)
                }
                if prompt.deletedAt == nil { bottomBar(prompt) }
            } else {
                ContentUnavailableView("选择一个提示词", systemImage: "doc.text",
                                       description: Text("可以从左侧文件夹中查找，或点击底部的 + 新建"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - 顶部操作

    private func header(_ prompt: Prompt) -> some View {
        VStack(alignment: .trailing, spacing: 6) {
            HStack(spacing: 10) {
                Spacer()
                if model.selectedRevision != nil {
                    compareButton
                }
                actionButtons(prompt)
            }
            if prompt.deletedAt == nil && model.selectedRevision == nil {
                HStack(spacing: 6) {
                    Spacer()
                    metadataButton("tag", help: "标签：添加或移除这条提示词的标签",
                                   active: model.tagsEditorVisible) {
                        model.tagsEditorVisible.toggle()
                    }
                    metadataButton("quote.opening", help: "简介：写一段关于这条提示词的简短说明",
                                   active: model.summaryEditorVisible) {
                        model.summaryEditorVisible.toggle()
                    }
                    metadataButton("person", help: "作者：记录这条提示词的作者",
                                   active: model.authorEditorVisible) {
                        model.authorEditorVisible.toggle()
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
    }

    private var compareButton: some View {
        Button {
            model.isComparingRevision.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "rectangle.split.2x1")
                Text(model.isComparingRevision ? "对照中" : "对照")
            }
            .font(.callout)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(model.isComparingRevision ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .disabled(model.revisionParent == nil)
        .help(model.revisionParent == nil ? "首个版本没有上一版" : "与上一版对照")
    }

    @ViewBuilder
    private func actionButtons(_ prompt: Prompt) -> some View {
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

    private func metadataButton(_ systemImage: String, help: String, active: Bool,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(ExplorerIconButtonStyle(active: active))
        .help(help)
    }

    // MARK: - 草稿编辑

    private func draftEditor(_ prompt: Prompt) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("标题", text: $model.title)
                .font(.title2).textFieldStyle(.plain)
                .focused($titleFocused)

            if model.tagsEditorVisible { tagEditor }
            if model.summaryEditorVisible { summaryEditor }
            if model.authorEditorVisible { authorEditor }

            Divider()
            PlaceholderEditor(identity: .prompt(prompt.id), palette: model.placeholderPalette,
                              text: $model.draftBody,
                              styles: $model.placeholderStyles)
        }
        .padding(18)
        .task(id: prompt.id) {
            if prompt.version == 0 { titleFocused = true }
        }
    }

    private var tagEditor: some View {
        FlowLayout(spacing: 6) {
            ForEach(model.tagList, id: \.self) { tag in
                EditableTagBadge(tag: tag) { model.removeTag(tag) }
            }
            Button {
                model.newTag = ""
                model.showTagInput = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 26, height: 22)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("添加标签")
            .popover(isPresented: $model.showTagInput, arrowEdge: .bottom) { tagInputPopover }
        }
    }

    private var tagInputPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("添加标签").font(.headline)
            TextField("标签名称", text: $model.newTag)
                .textFieldStyle(.roundedBorder)
                .frame(width: 200)
                .onSubmit(addTag)
            HStack {
                Spacer()
                Button("取消") { model.showTagInput = false }
                Button("添加") { addTag() }
                    .disabled(model.newTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || model.tagList.contains(model.newTag.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
        }
        .padding(14)
    }

    private func addTag() {
        model.addTag(model.newTag)
        model.newTag = ""
        model.showTagInput = false
    }

    private var summaryEditor: some View {
        VStack(spacing: 0) {
            Divider()
            ZStack {
                TextEditor(text: $model.summary)
                    .font(.callout.italic())
                    .scrollContentBackground(.hidden)
                    .frame(height: 92)
                    .padding(.horizontal, 4)
                if model.summary.isEmpty {
                    Text("【简要介绍一下提示词】")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .allowsHitTesting(false)
                }
            }
            Divider()
        }
    }

    private var authorEditor: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "person").font(.caption).foregroundStyle(.secondary)
                TextField("作者", text: $model.author)
                    .textFieldStyle(.plain)
                    .font(.callout)
            }
            .padding(.vertical, 4)
            Divider()
        }
    }

    // MARK: - 预览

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
                        model.showPlaceholderPopover = true
                    } label: {
                        Label("占位符设置", systemImage: "tag")
                    }
                    .popover(isPresented: $model.showPlaceholderPopover, arrowEdge: .top) {
                        PlaceholderSettingsView(model: model)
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
            .font(.callout).padding(14)
        }
    }
}