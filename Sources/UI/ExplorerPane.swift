import SwiftUI

/// VSCode 风格的资源管理器：顶部搜索与三个图标按钮，中间可拖拽的文件夹/提示词树，底部标签筛选。
struct ExplorerPane: View {
    @ObservedObject var model: LibraryViewModel

    var body: some View {
        GeometryReader { geometry in
            let paneHeight = geometry.size.height
            let tagHeight = model.tagsVisible
                ? ExplorerLayout.tagPanelHeight(stored: model.tagPanelHeight, paneHeight: paneHeight)
                : 0
            let trashHeight = ExplorerLayout.trashListHeight(
                itemCount: model.trashItemCount, paneHeight: paneHeight, tagHeight: tagHeight)

            VStack(spacing: 0) {
                topBar
                Divider()
                treeArea
                if model.trashExpanded {
                    Divider()
                    trashList.frame(height: trashHeight)
                }
                Divider()
                trashRow
                if model.tagsVisible {
                    VerticalResizeHandle(
                        height: Binding(get: { tagHeight }, set: { model.tagPanelHeight = $0 }),
                        range: 90...max(90, paneHeight - 300))
                    tagPanel.frame(height: tagHeight)
                }
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }

    // MARK: - 顶部

    private var topBar: some View {
        VStack(spacing: 6) {
            searchField
            HStack(spacing: 6) {
                iconButton("doc.badge.plus", help: "新建提示词") { model.createPrompt() }
                iconButton("folder.badge.plus", help: "新建文件夹") { model.beginNewFolder() }
                iconButton("tag", help: "标签筛选",
                           active: model.tagsVisible || !model.selectedTags.isEmpty) {
                    model.tagsVisible.toggle()
                }
                Spacer()
                SettingsLink {
                    Image(systemName: "gearshape")
                        .frame(width: 26, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ExplorerIconButtonStyle())
                .help("设置")
                .accessibilityLabel("设置")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
    }

    private func iconButton(_ systemImage: String, help: String, active: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(ExplorerIconButtonStyle(active: active))
        .help(LocalizedStringKey(help))
    }

    private var searchField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(.secondary)
            TextField("搜索", text: $model.search)
                .textFieldStyle(.plain)
                .font(.callout)
            if !model.search.isEmpty {
                Button { model.search = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 5))
    }

    // MARK: - 树

    private var treeArea: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                tree
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background {
            // 空白处的放置目标：把提示词或文件夹拖到根目录。
            Color.clear
                .contentShape(Rectangle())
                .dropDestination(for: String.self) { payloads, _ in
                    model.dropExplorerPayload(payloads, into: nil)
                }
        }
        .scrollIndicators(.hidden)
        .contextMenu {
            Button("新建文件夹…") {
                model.folderID = nil
                model.beginNewFolder()
            }
            Button("新建提示词") { model.createPrompt(in: nil) }
        }
    }

    @ViewBuilder
    private var tree: some View {
        if model.isFiltering && model.rootFolders.isEmpty && model.prompts(in: nil).isEmpty {
            Text("没有匹配的提示词")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.vertical, 10)
        } else {
            ForEach(model.rootFolders) { folder in
                ExplorerFolderRow(model: model, folder: folder, depth: 0)
            }
            ForEach(model.prompts(in: nil)) { prompt in
                ExplorerPromptRow(model: model, prompt: prompt, depth: 0)
            }
            if !model.isFiltering && model.rootFolders.isEmpty && model.prompts(in: nil).isEmpty {
                Text("还没有内容，用上方的按钮新建")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 8).padding(.vertical, 10)
            }
        }
    }

    // MARK: - 垃圾桶（作为树里的文件夹）

    /// 固定在左栏底部的垃圾桶。默认在最下方；标签筛选打开时会被顶到标签面板上方。
    private var trashRow: some View {
        Button { model.trashExpanded.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: model.trashExpanded ? "chevron.down" : "chevron.up")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 10)
                    .opacity(model.trashItemCount == 0 ? 0 : 1)
                Image(systemName: "trash").font(.caption).foregroundStyle(.secondary)
                Text("垃圾桶").font(.callout)
                Spacer()
                Text("\(model.trashRootCount)").font(.caption2).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("清空垃圾桶", role: .destructive) { model.confirmPurgeAllTrash = true }
                .disabled(model.trashItemCount == 0)
        }
    }

    @ViewBuilder
    private var trashList: some View {
        if model.trashItemCount == 0 {
            Text("垃圾桶为空")
                .font(.caption2).foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.vertical, 10)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(model.trashRootFolders) { folder in
                        TrashedFolderRow(model: model, folder: folder, depth: 1)
                    }
                    ForEach(model.trashRootPrompts) { prompt in
                        ExplorerPromptRow(model: model, prompt: prompt, depth: 1, trashed: true)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
            }
            .scrollIndicators(.hidden)
        }
    }

    // MARK: - 标签筛选

    private var tagPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("标签筛选").font(.caption).foregroundStyle(.secondary)
                if !model.selectedTags.isEmpty {
                    Text("已选 \(model.selectedTags.count) 个").font(.caption2).foregroundStyle(.tertiary)
                }
                Spacer()
                if !model.selectedTags.isEmpty {
                    Button("清除") { model.clearTagFilter() }
                        .buttonStyle(.plain).font(.caption)
                }
            }
            if model.tagSummaries.isEmpty {
                Text("还没有标签。在提示词的标签栏里添加后，会出现在这里。")
                    .font(.caption2).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    FlowLayout(spacing: 6) {
                        ForEach(model.tagSummaries) { item in
                            TagChip(model: model, tag: item.name, count: item.count)
                        }
                    }
                    .padding(2)
                }
                .scrollIndicators(.hidden)
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 2)
        .padding(.bottom, 8)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.6))
    }
}
