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
            .background(Color(nsColor: .controlBackgroundColor))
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
        .help(help)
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

/// 垃圾桶里的文件夹：恢复时连同子文件夹和提示词一起还原。
struct TrashedFolderRow: View {
    @ObservedObject var model: LibraryViewModel
    let folder: Folder
    let depth: Int
    @State private var expanded = true
    @State private var hovering = false

    private var children: [Folder] { model.trashChildFolders(of: folder.id) }
    private var prompts: [Prompt] { model.trashedPrompts(in: folder.id) }
    private var hasChildren: Bool { !children.isEmpty || !prompts.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 10)
                    .opacity(hasChildren ? 1 : 0)
                Image(systemName: "folder").font(.caption).foregroundStyle(.secondary)
                Text(folder.name).font(.callout).lineLimit(1)
                Spacer()
            }
            .padding(.leading, 6 + CGFloat(depth) * 14)
            .padding(.trailing, 6)
            .frame(height: 24)
            .background(hovering ? Color.primary.opacity(0.06) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
            .onTapGesture { expanded.toggle() }
            .onHover { hovering = $0 }
            .contextMenu {
                if folder.trashRootID == folder.id {
                    Button("恢复文件夹") { model.restoreTrashedFolder(folder) }
                    Button("永久删除文件夹", role: .destructive) { model.confirmPurgeFolderID = folder.id }
                } else {
                    Button("随顶层文件夹一起恢复或删除") {}.disabled(true)
                }
            }

            if expanded {
                ForEach(children) { child in
                    TrashedFolderRow(model: model, folder: child, depth: depth + 1)
                }
                ForEach(prompts) { prompt in
                    ExplorerPromptRow(model: model, prompt: prompt, depth: depth + 1,
                                      trashed: true, restorable: false)
                }
            }
        }
    }
}

struct ExplorerFolderRow: View {
    @ObservedObject var model: LibraryViewModel
    let folder: Folder
    let depth: Int

    private var isExpanded: Bool { model.isFiltering || model.expandedFolders.contains(folder.id) }

    private var visibleChildren: [Folder] {
        let children = model.childFolders(of: folder.id)
        return model.isFiltering ? children.filter(model.folderMatches) : children
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ExplorerFolderRowChrome(model: model, folder: folder, depth: depth)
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
}

/// 行的悬停与放置状态只影响这一行，拖动时不会重绘整个子树。
private struct ExplorerFolderRowChrome: View {
    @ObservedObject var model: LibraryViewModel
    let folder: Folder
    let depth: Int
    @State private var hovering = false
    @State private var dropTargeted = false

    private var isExpanded: Bool { model.isFiltering || model.expandedFolders.contains(folder.id) }
    private var isSelected: Bool { model.promptID == nil && model.folderID == folder.id }
    private var hasChildren: Bool { model.hasChildren(folder) }

    var body: some View {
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
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 5)
                    .stroke(Color.accentColor, lineWidth: 1.5)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.selectFolder(folder.id) }
        .onHover { hovering = $0 }
        .draggable("folder:\(folder.id)") {
            ExplorerDragPreview(systemImage: "folder", title: folder.name)
        }
        .dropDestination(for: String.self) { payloads, _ in
            model.dropExplorerPayload(payloads, into: folder.id)
        } isTargeted: { dropTargeted = $0 }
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
    var restorable = true
    @State private var hovering = false
    @State private var dropTargeted = false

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
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 5)
                    .stroke(Color.accentColor, lineWidth: 1.5)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.choosePrompt(prompt.id) }
        .onHover { hovering = $0 }
        .modifier(ExplorerPromptDrag(prompt: prompt, enabled: !trashed))
        .dropDestination(for: String.self) { payloads, _ in
            guard !trashed else { return false }
            return model.dropExplorerPayload(payloads, into: prompt.folderID)
        } isTargeted: { dropTargeted = $0 && !trashed }
        .contextMenu {
            if trashed {
                if restorable {
                    Button("恢复提示词") { model.restorePrompt(prompt.id) }
                } else {
                    Button("恢复需还原所属文件夹") {}.disabled(true)
                }
                Button("永久删除", role: .destructive) { model.confirmPurgePromptID = prompt.id }
            } else {
                Button("复制提示词") { model.copy(prompt.body) }
                if model.workbenchMode {
                    Button("加入第一个空模块") { model.fillFirstEmptyModule(with: prompt) }
                }
                Divider()
                Button("删除整个提示词", role: .destructive) { model.trashPrompt(prompt.id) }
            }
        }
    }
}

/// 只在非垃圾桶条目上启用拖动，并使用统一的圆角预览。
private struct ExplorerPromptDrag: ViewModifier {
    let prompt: Prompt
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.draggable("prompt:\(prompt.id)") {
                ExplorerDragPreview(systemImage: "doc.text", title: prompt.title)
            }
        } else {
            content
        }
    }
}

/// 拖动时跟随光标的圆角矩形预览。
struct ExplorerDragPreview: View {
    let systemImage: String
    let title: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage).font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text(title).font(.callout).lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: 220, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.primary.opacity(0.15), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.18), radius: 6, x: 0, y: 2)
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
            .padding(.leading, 8).padding(.trailing, 14).padding(.vertical, 3)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(TagStyle.color(for: tag).opacity(selected ? 1 : 0.28), in: TagBadgeShape())
            .overlay(TagBadgeShape().stroke(TagStyle.color(for: tag).opacity(selected ? 1 : 0.45), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .help(selected ? "取消筛选：\(tag)" : "筛选标签：\(tag)")
    }
}