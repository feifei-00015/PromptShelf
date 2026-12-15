import SwiftUI

struct EditorPane: View {
    @ObservedObject var model: LibraryViewModel
    @ObservedObject var session: EditorSession
    let shortWindow: Bool
    let onActivate: () -> Void
    let onClose: () -> Void
    @FocusState private var titleFocused: Bool
    @FocusState private var summaryFocused: Bool
    @FocusState private var authorFocused: Bool
    @State private var showDiscardConfirmation = false

    var body: some View {
        VStack(spacing: 0) {
            if let prompt = session.selectedPrompt {
                header(prompt)
                Divider()
                if prompt.deletedAt != nil {
                    trashPreview(prompt)
                } else if let revision = session.selectedRevision, session.isComparingRevision,
                          let parent = session.revisionParent {
                    VStack(spacing: 0) {
                        if session.tagsEditorVisible || session.summaryEditorVisible || session.authorEditorVisible {
                            previewMetadata.padding(18)
                        }
                        CompareView(old: parent, new: revision,
                                    title: session.selectedPrompt?.title ?? "") {
                            session.isComparingRevision = false
                        }
                    }
                } else if let revision = session.selectedRevision, !session.isEditingDraft {
                    revisionPreview(revision)
                } else {
                    draftEditor(prompt)
                }
                if prompt.deletedAt == nil && session.isEditingDraft { bottomBar() }
            } else {
                ContentUnavailableView("提示词已不存在", systemImage: "doc.text",
                                       description: Text("这个窗格对应的提示词已被删除"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .simultaneousGesture(TapGesture().onEnded { onActivate() })
        .sheet(item: $session.sheet) { kind in
            EditorFormSheet(session: session, kind: kind)
        }
        .confirmationDialog("当前节点尚未提交", isPresented: $session.showRouteChoice) {
            Button(session.baseRevision?.pending == true ? "提交暂存节点" : "提交当前修改") {
                session.commitThenRoute = true
                session.sheet = .commit
            }
            Button("放弃修改", role: .destructive) { session.discardRouteChanges() }
            Button("取消", role: .cancel) { session.cancelRoute() }
        } message: {
            Text(Image(systemName: "pencil.circle.fill"))
                + Text(" 当前节点有未提交修改。请先处理，再编辑其他节点。")
        }
        .confirmationDialog("放弃修改", isPresented: $showDiscardConfirmation) {
            Button("放弃修改", role: .destructive) { session.discardCurrentChanges() }
            Button("取消", role: .cancel) {}
        } message: {
            Text(LocalizedStringKey(session.baseRevision == nil
                ? "放弃修改会清空当前尚未提交的草稿，是否继续？"
                : session.baseRevision?.pending == true
                ? "放弃修改会删除当前虚节点并回到来源提交，是否继续？"
                : "放弃修改会回到当前节点最后一次提交的状态，是否继续？"))
        }
    }

    // MARK: - 顶部操作

    private func header(_ prompt: Prompt) -> some View {
        VStack(alignment: .trailing, spacing: 6) {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .frame(width: 18, height: 18)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("关闭此提示词窗格")
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                        .draggable("pane:\(session.id.uuidString)") {
                            ExplorerDragPreview(systemImage: "rectangle.split.2x1",
                                                title: session.selectedPrompt?.title ?? AppLocalization.string("提示词"))
                        }
                        .help("拖动调整左右顺序")
                }
                Spacer(minLength: 6)
                ViewThatFits(in: .horizontal) {
                    headerActions(prompt)
                    headerActions(prompt).labelStyle(.iconOnly)
                }
                .layoutPriority(1)
            }
            if prompt.deletedAt == nil {
                HStack(spacing: 6) {
                    Spacer()
                    metadataButton("tag", help: "标签：添加或移除这条提示词的标签",
                                   active: session.tagsEditorVisible) {
                        session.tagsEditorVisible.toggle()
                    }
                    metadataButton("quote.opening", help: "简介：写一段关于这条提示词的简短说明",
                                   active: session.summaryEditorVisible) {
                        session.summaryEditorVisible.toggle()
                        if session.summaryEditorVisible && session.isEditingDraft
                            && session.baseRevisionEditable && !session.baseRevisionLocked {
                            DispatchQueue.main.async { summaryFocused = true }
                        }
                    }
                    metadataButton("person", help: "作者：记录这条提示词的作者",
                                   active: session.authorEditorVisible) {
                        session.authorEditorVisible.toggle()
                        if session.authorEditorVisible && session.isEditingDraft
                            && session.baseRevisionEditable && !session.baseRevisionLocked {
                            DispatchQueue.main.async { authorFocused = true }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, shortWindow ? 4 : 8)
    }

    private func headerActions(_ prompt: Prompt) -> some View {
        HStack(spacing: 6) {
            if session.selectedRevision != nil { compareButton }
            actionButtons(prompt)
        }
    }

    private var compareButton: some View {
        Button(action: activateThen { session.isComparingRevision.toggle() }) {
            Label(LocalizedStringKey(session.isComparingRevision ? "对照中" : "对照"), systemImage: "rectangle.split.2x1")
        }
        .buttonStyle(EditorActionButtonStyle(active: session.isComparingRevision))
        .disabled(session.revisionParent == nil)
        .help(Text(LocalizedStringKey(session.revisionParent == nil ? "首个版本没有上一版" : "与上一版对照")))
    }

    @ViewBuilder
    private func actionButtons(_ prompt: Prompt) -> some View {
        if prompt.deletedAt != nil {
            if prompt.trashFolderID == nil {
                Button(action: activateThen { model.restorePrompt(prompt.id) }) {
                    Label("恢复提示词", systemImage: "arrow.uturn.backward")
                }
                .buttonStyle(EditorActionButtonStyle())
            } else {
                Button {} label: {
                    Label("恢复提示词", systemImage: "arrow.uturn.backward")
                }
                .buttonStyle(EditorActionButtonStyle())
                .disabled(true)
                .help("请先在垃圾桶中恢复它所在的文件夹")
            }
            Button(role: .destructive, action: activateThen { model.confirmPurgePromptID = prompt.id }) {
                Label("永久删除", systemImage: "trash")
            }
            .buttonStyle(EditorActionButtonStyle(tint: .red))
        } else if session.isEditingDraft {
            Button(action: activateThen { model.copy(session.draftBody) }) {
                Label("复制", systemImage: "doc.on.doc")
            }
            .buttonStyle(EditorActionButtonStyle())
            .disabled(session.draftBody.isEmpty)
            .keyboardShortcut("c", modifiers: [.command, .shift])
            Button(action: activateThen { _ = session.saveDraft() }) {
                Label("暂存", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(EditorActionButtonStyle())
            .disabled(!session.hasChanges)
            .keyboardShortcut("s", modifiers: .command)
            .help(Text(LocalizedStringKey(session.selectedRevision?.pending == true
                  ? "把修改暂存到这个虚节点" : "暂存当前草稿，不生成正式版本")))
            if session.canDiscardCurrentChanges {
                Button(action: activateThen { showDiscardConfirmation = true }) {
                    Label("放弃修改", systemImage: "arrow.uturn.backward")
                }
                .buttonStyle(EditorActionButtonStyle(destructive: true))
            }
            Button(action: activateThen {
                session.commitThenRoute = false
                session.sheet = .commit
            }) {
                Label("提交", systemImage: "checkmark.circle")
            }
            .buttonStyle(EditorActionButtonStyle())
            .disabled(session.baseRevisionLocked || !session.baseRevisionEditable)
            .help(Text(LocalizedStringKey(session.baseRevisionLocked
                  ? "当前工作起点已上锁，请先解锁或从其他节点新建分支"
                  : !session.baseRevisionEditable
                  ? "当前工作起点不是分支末端，请先选择末节点或新建分支"
                  : session.selectedRevision?.pending == true
                  ? "提交后这个虚节点会变为正式节点"
                  : "提交后会新增一个正式节点")))
        } else if let revision = session.selectedRevision {
            Button(action: activateThen { model.copy(revision.body) }) {
                Label("复制", systemImage: "doc.on.doc")
            }
            .buttonStyle(EditorActionButtonStyle())
            .help("复制此版本正文")
            if session.canEditRevision(revision), revision.id != session.selectedPrompt?.baseID {
                Button(action: activateThen { session.requestRoute(.revision(revision.id)) }) {
                    Label("切换到此节点编辑", systemImage: "pencil")
                }
                .buttonStyle(EditorActionButtonStyle())
            }
            if revision.archived {
                Button(action: activateThen { session.unarchive(revision) }) {
                    Label("恢复灰色节点", systemImage: "arrow.uturn.backward")
                }
                .buttonStyle(EditorActionButtonStyle())
            } else if revision.locked {
                HStack(spacing: 4) {
                    Image(systemName: "lock.fill")
                    Text("已上锁")
                }
                .font(.caption)
                .foregroundStyle(.orange)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                Button(action: activateThen { session.unlock(revision) }) {
                    Label("解锁节点", systemImage: "lock.open")
                }
                .buttonStyle(EditorActionButtonStyle(tint: .orange))
            } else {
                Button(action: activateThen { session.showNewBranch(from: revision.id) }) {
                    Label("新建分支", systemImage: "arrow.triangle.branch")
                }
                .buttonStyle(EditorActionButtonStyle())
                Button(action: activateThen { session.showMerge(from: revision) }) {
                    Label("合并分支", systemImage: "arrow.triangle.merge")
                }
                .buttonStyle(EditorActionButtonStyle())
                .disabled(!session.canMerge(revision))
                .help(Text(LocalizedStringKey(session.canMerge(revision) ? "把这个节点的内容并入其他分支"
                      : "没有可合并的目标分支")))
            }
        }
    }

    private func metadataButton(_ systemImage: String, help: String, active: Bool,
                                action: @escaping () -> Void) -> some View {
        Button(action: activateThen(action)) {
            Image(systemName: systemImage)
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(ExplorerIconButtonStyle(active: active))
        .help(LocalizedStringKey(help))
    }

    // MARK: - 草稿编辑

    private func draftEditor(_ prompt: Prompt) -> some View {
        VStack(alignment: .leading, spacing: shortWindow ? 6 : 12) {
            if let editing = session.selectedRevision ?? session.baseRevision {
                if editing.pending {
                    Label("虚节点 · 暂存中；提交后才会变为正式节点",
                          systemImage: "circle.dashed")
                        .font(.caption)
                        .foregroundStyle(.blue)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                } else if session.isBranchTip(editing) {
                    Label("正在编辑「\(session.branchName(for: editing.branchID))」的末节点；提交后会新增一个正式节点",
                          systemImage: "pencil")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 6))
                }
            }
            if !session.baseRevisionEditable {
                Label("当前工作起点不是分支末端。过去节点只能只读查看，请点击末节点或新建分支再修改。",
                      systemImage: "lock.doc")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
            }
            if session.baseRevisionLocked {
                Label("当前工作起点已上锁，草稿可以查看和保存，但不能提交新版本。",
                      systemImage: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
            }
            TextField("标题", text: $session.title)
                .font(.title2).textFieldStyle(.plain)
                .focused($titleFocused)
                .onChange(of: titleFocused) { _, focused in
                    if focused { onActivate() }
                }

            if session.tagsEditorVisible || session.summaryEditorVisible || session.authorEditorVisible {
                ScrollView {
                    VStack(alignment: .leading, spacing: shortWindow ? 6 : 12) {
                        if session.baseRevisionEditable && !session.baseRevisionLocked {
                            if session.tagsEditorVisible { tagEditor }
                            if session.summaryEditorVisible { summaryEditor }
                            if session.authorEditorVisible { authorEditor }
                        } else {
                            previewMetadata
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: shortWindow ? 62 : 220)
                .fixedSize(horizontal: false, vertical: true)
            }

            Divider()
            PlaceholderEditor(identity: .prompt(prompt.id), palette: model.placeholderPalette,
                              onFocus: onActivate,
                              text: $session.draftBody,
                              styles: $session.placeholderStyles)
        }
        .padding(.horizontal, shortWindow ? 10 : 18)
        .padding(.vertical, shortWindow ? 6 : 18)
        .task(id: prompt.id) {
            if prompt.version == 0 { titleFocused = true }
        }
    }

    private var tagEditor: some View {
        FlowLayout(spacing: 6) {
            ForEach(session.tagList, id: \.self) { tag in
                EditableTagBadge(tag: tag) { onActivate(); session.removeTag(tag) }
            }
            Button(action: activateThen {
                session.newTag = ""
                session.showTagInput = true
            }) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 26, height: 22)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("添加标签")
            .popover(isPresented: $session.showTagInput, arrowEdge: .bottom) { tagInputPopover }
        }
    }

    private var tagInputPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("添加标签").font(.headline)
            TextField("标签名称", text: $session.newTag)
                .textFieldStyle(.roundedBorder)
                .frame(width: 200)
                .onSubmit(addTag)
            HStack {
                Spacer()
                Button("取消") { session.showTagInput = false }
                Button("添加") { addTag() }
                    .disabled(session.newTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || session.tagList.contains(session.newTag.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
        }
        .padding(14)
    }

    private func addTag() {
        session.addTag(session.newTag)
        session.newTag = ""
        session.showTagInput = false
    }

    private var summaryEditor: some View {
        VStack(spacing: 0) {
            Divider()
            ZStack {
                TextEditor(text: $session.summary)
                    .font(.callout.italic())
                    .scrollContentBackground(.hidden)
                    .frame(height: shortWindow ? 52 : 92)
                    .padding(.horizontal, 4)
                    .focused($summaryFocused)
                    .onChange(of: summaryFocused) { _, focused in
                        if focused { onActivate() }
                    }
                if session.summary.isEmpty {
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
                TextField("作者", text: $session.author)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .focused($authorFocused)
                    .onChange(of: authorFocused) { _, focused in
                        if focused { onActivate() }
                    }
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
                Text(PlaceholderPreviewText.attributed(prompt.body,
                                                       styles: prompt.placeholderStyles,
                                                       palette: model.placeholderPalette))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func revisionPreview(_ revision: Revision) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: shortWindow ? 6 : 12) {
                Text(revision.title).font(.title2)
                previewMetadata
                Text("#\(revision.number)\(revision.versionName.isEmpty ? "" : " · \(revision.versionName)") · \(revision.createdAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
                if revision.locked {
                    Label("已上锁 · 只读", systemImage: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else if !revision.archived, !session.isBranchTip(revision) {
                    Label("过去节点只读；要修改请先新建分支", systemImage: "lock.doc")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let sourceID = revision.mergedFromID,
                   let source = session.revisions.first(where: { $0.id == sourceID }) {
                    Label("并入自 \(session.branchName(for: source.branchID)) · v\(source.number)",
                          systemImage: "arrow.triangle.merge")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !revision.summary.isEmpty { Text("简要备注：\(revision.summary)").font(.subheadline) }
                if !revision.details.isEmpty { Text(revision.details).font(.subheadline).textSelection(.enabled) }
                Divider()
                Text(PlaceholderPreviewText.attributed(revision.body,
                                                       styles: revision.placeholderStyles,
                                                       palette: model.placeholderPalette))
                    .font(.body.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(shortWindow ? 10 : 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var previewMetadata: some View {
        VStack(alignment: .leading, spacing: 12) {
            if session.tagsEditorVisible {
                FlowLayout(spacing: 6) {
                    ForEach(session.tagList, id: \.self) { tag in
                        Text(tag)
                            .font(.caption)
                            .foregroundStyle(contrastColor(for: TagStyle.hex(for: tag)))
                            .padding(.leading, 8)
                            .padding(.trailing, 14)
                            .padding(.vertical, 4)
                            .background(TagStyle.color(for: tag), in: TagBadgeShape())
                    }
                }
            }
            if session.summaryEditorVisible {
                Text(session.selectedPrompt?.summary ?? "")
                    .font(.callout.italic())
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if session.authorEditorVisible {
                Label(session.selectedPrompt?.author ?? "", systemImage: "person")
                    .font(.callout)
            }
        }
    }

    private func bottomBar() -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                Button(action: activateThen { session.showPlaceholderPopover = true }) {
                    Label("占位符设置", systemImage: "tag")
                }
                .buttonStyle(EditorActionButtonStyle())
                .sheet(isPresented: $session.showPlaceholderPopover) {
                    PlaceholderSettingsView(model: model)
                }
                Spacer()
                Text(session.selectedRevision?.pending == true
                     ? (session.hasChanges ? "虚节点有未暂存修改" : "虚节点已暂存")
                     : (session.hasChanges ? "有未暂存修改" : "已暂存"))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, shortWindow ? 5 : 10)
            .padding(.bottom, shortWindow ? 0 : 20)
        }
    }

    private func activateThen(_ action: @escaping () -> Void) -> () -> Void {
        { onActivate(); action() }
    }
}
