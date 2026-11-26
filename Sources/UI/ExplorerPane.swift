import SwiftUI

/// VSCode 风格的资源管理器：顶部搜索与新建入口，中间多级文件夹与提示词，底部标签筛选与垃圾桶。
struct ExplorerPane: View {
    @ObservedObject var model: LibraryViewModel
    @State private var showTrash = false

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            treeArea
            if model.tagsVisible {
                VerticalResizeHandle(height: $model.tagPanelHeight, range: 90...400)
                tagPanel
            }
            Divider()
            trashBar
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    // MARK: - 顶部

    private var topBar: some View {
        VStack(spacing: 6) {
            searchField
            HStack(spacing: 6) {
                Button { model.createPrompt() } label: {
                    Label("提示词", systemImage: "doc.badge.plus")
                        .lineLimit(1)
                }
                .buttonStyle(ExplorerActionStyle())
                .help("在当前文件夹中新建提示词")

                Button { model.beginNewFolder() } label: {
                    Label("文件夹", systemImage: "folder.badge.plus")
                        .lineLimit(1)
                }
                .buttonStyle(ExplorerActionStyle())
                .help("在当前文件夹中新建子文件夹")

                Button { model.tagsVisible.toggle() } label: {
                    Image(systemName: "tag")
                        .frame(width: 26, height: 24)
                        .background(model.tagsVisible || !model.selectedTags.isEmpty
                                    ? Color.accentColor.opacity(0.2)
                                    : Color.primary.opacity(0.06),
                                    in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("标签筛选")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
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
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 2)
        .padding(.bottom, 8)
        .frame(height: model.tagPanelHeight, alignment: .top)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.6))
    }

    // MARK: - 垃圾桶

    private var trashBar: some View {
        Button { showTrash.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "trash")
                Text("垃圾桶")
                Spacer()
                Text("\(model.trashedPrompts.count)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .font(.callout)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showTrash, arrowEdge: .top) { trashPopover }
    }

    private var trashPopover: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("垃圾桶").font(.headline).padding(12)
            Divider()
            if model.trashedPrompts.isEmpty {
                Text("垃圾桶为空")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView {
                    VStack(spacing: 1) {
                        ForEach(model.trashedPrompts) { prompt in
                            Button {
                                model.choosePrompt(prompt.id)
                                showTrash = false
                            } label: {
                                HStack {
                                    Text(prompt.title).lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .font(.callout)
                                .padding(.horizontal, 10)
                                .frame(height: 26)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("恢复提示词") { model.restorePrompt(prompt.id) }
                                Button("永久删除", role: .destructive) { model.confirmPurgePromptID = prompt.id }
                            }
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 260)
            }
        }
        .frame(width: 260)
    }
}

struct ExplorerFolderRow: View {
    @ObservedObject var model: LibraryViewModel
    let folder: Folder
    let depth: Int
    @State private var hovering = false

    private var isExpanded: Bool { model.isFiltering || model.expandedFolders.contains(folder.id) }
    private var isSelected: Bool { model.promptID == nil && model.folderID == folder.id }
    private var hasChildren: Bool { model.hasChildren(folder) }

    private var visibleChildren: [Folder] {
        let children = model.childFolders(of: folder.id)
        return model.isFiltering ? children.filter(model.folderMatches) : children
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            row
            if isExpanded {
                ForEach(visibleChildren) { child in
                    ExplorerFolderRow(model: model, folder: child, depth: depth + 1)
                }
                ForEach(model.prompts(in: folder.id)) { prompt in
                    ExplorerPromptRow(model: model, prompt: prompt, depth: depth + 1)
                }
            }
        }
    }

    private var row: some View {
        HStack(spacing: 5) {
            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 10)
                .opacity(hasChildren ? 1 : 0)
            Image(systemName: "folder")
                .font(.caption)
                .foregroundStyle(isSelected ? Color.white : Color.accentColor)
            Text(folder.name).font(.callout).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.leading, 6 + CGFloat(depth) * 14)
        .padding(.trailing, 6)
        .frame(height: 24)
        .foregroundStyle(isSelected ? Color.white : Color.primary)
        .background(isSelected ? Color.accentColor
                    : hovering ? Color.primary.opacity(0.06) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .onTapGesture { model.selectFolder(folder.id) }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("新建提示词") { model.createPrompt(in: folder.id) }
            Button("新建子文件夹…") {
                model.folderID = folder.id
                model.beginNewFolder()
            }
            Divider()
            Button("重命名…") { model.beginRenameFolder(folder.id) }
            Button("删除文件夹", role: .destructive) { model.requestDeleteFolder(folder.id) }
        }
    }
}

struct ExplorerPromptRow: View {
    @ObservedObject var model: LibraryViewModel
    let prompt: Prompt
    let depth: Int
    var trashed = false
    @State private var hovering = false

    private var isSelected: Bool { model.promptID == prompt.id }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "doc.text")
                .font(.system(size: 10))
                .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
            Text(prompt.title).font(.callout).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.leading, 6 + CGFloat(depth) * 14 + 15)
        .padding(.trailing, 6)
        .frame(height: 24)
        .foregroundStyle(isSelected ? Color.white : Color.primary)
        .background(isSelected ? Color.accentColor
                    : hovering ? Color.primary.opacity(0.06) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .onTapGesture { model.choosePrompt(prompt.id) }
        .onHover { hovering = $0 }
        .draggable("prompt:\(prompt.id)")
        .contextMenu {
            if trashed {
                Button("恢复提示词") { model.restorePrompt(prompt.id) }
                Button("永久删除", role: .destructive) { model.confirmPurgePromptID = prompt.id }
            } else {
                Button("复制提示词") { model.copy(prompt.body) }
                if model.workbenchMode {
                    Button("加入第一个空模块") { model.fillFirstEmptyModule(with: prompt) }
                }
                Menu("移动到文件夹") {
                    Button("未分类") { model.movePrompt(prompt.id, to: nil) }
                    ForEach(model.store.folders) { folder in
                        Button(folder.name) { model.movePrompt(prompt.id, to: folder.id) }
                    }
                }
                Divider()
                Button("删除整个提示词", role: .destructive) { model.trashPrompt(prompt.id) }
            }
        }
    }
}

struct TagChip: View {
    @ObservedObject var model: LibraryViewModel
    let tag: String
    let count: Int

    private var selected: Bool { model.selectedTags.contains(tag) }

    var body: some View {
        Button { model.toggleTag(tag) } label: {
            HStack(spacing: 4) {
                Text(tag).font(.caption)
                Text("\(count)").font(.caption2).opacity(0.75)
            }
            .padding(.horizontal, 8).padding(.vertical, 3)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(TagStyle.color(for: tag).opacity(selected ? 1 : 0.28), in: Capsule())
            .overlay(Capsule().stroke(TagStyle.color(for: tag).opacity(selected ? 1 : 0.45), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .help(selected ? "取消筛选：\(tag)" : "筛选标签：\(tag)")
    }
}