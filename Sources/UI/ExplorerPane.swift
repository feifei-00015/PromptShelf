import SwiftUI

/// VSCode 风格的资源管理器：文件夹可以无限嵌套，提示词直接挂在文件夹下面。
struct ExplorerPane: View {
    @ObservedObject var model: LibraryViewModel

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader("资源管理器", systemImage: "folder") {
                Text("\(model.store.prompts.filter { $0.deletedAt == nil }.count)")
                    .font(.caption).foregroundStyle(.tertiary)
            }
            searchField
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    if model.search.isEmpty {
                        tree
                        trashSection
                    } else {
                        searchResults
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
            }
            Divider()
            bottomBar
        }
        .background(Color(nsColor: .controlBackgroundColor))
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
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var tree: some View {
        ForEach(model.rootFolders) { folder in
            ExplorerFolderRow(model: model, folder: folder, depth: 0)
        }
        ForEach(model.prompts(in: nil)) { prompt in
            ExplorerPromptRow(model: model, prompt: prompt, depth: 0)
        }
        if model.rootFolders.isEmpty && model.prompts(in: nil).isEmpty {
            Text("还没有内容，点击下方 + 新建")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.vertical, 10)
        }
    }

    @ViewBuilder
    private var searchResults: some View {
        if model.visiblePrompts.isEmpty {
            Text("没有搜索结果")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.vertical, 10)
        } else {
            ForEach(model.visiblePrompts) { prompt in
                ExplorerPromptRow(model: model, prompt: prompt, depth: 0)
            }
        }
    }

    private var trashSection: some View {
        VStack(alignment: .leading, spacing: 1) {
            Divider().padding(.vertical, 6)
            Button {
                model.trashExpanded.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: model.trashExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 10)
                    Image(systemName: "trash").font(.caption).foregroundStyle(.secondary)
                    Text("垃圾桶").font(.callout)
                    Spacer()
                    Text("\(model.trashedPrompts.count)").font(.caption2).foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 6).frame(height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if model.trashExpanded {
                if model.trashedPrompts.isEmpty {
                    Text("垃圾桶为空")
                        .font(.caption2).foregroundStyle(.tertiary)
                        .padding(.leading, 28).padding(.vertical, 4)
                } else {
                    ForEach(model.trashedPrompts) { prompt in
                        ExplorerPromptRow(model: model, prompt: prompt, depth: 1, trashed: true)
                    }
                }
            }
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 4) {
            Button { model.createPrompt() } label: {
                Image(systemName: "plus")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("在当前文件夹中新建提示词")
            Button { model.beginNewFolder() } label: {
                Image(systemName: "folder.badge.plus")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("在当前文件夹中新建子文件夹")
            Spacer()
            if let folderID = model.folderID {
                Text(model.store.folders.first { $0.id == folderID }?.name ?? "根目录")
                    .font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 32)
    }
}

struct ExplorerFolderRow: View {
    @ObservedObject var model: LibraryViewModel
    let folder: Folder
    let depth: Int
    @State private var hovering = false

    private var isExpanded: Bool { model.expandedFolders.contains(folder.id) }
    private var isSelected: Bool { model.promptID == nil && model.folderID == folder.id }
    private var hasChildren: Bool { model.hasChildren(folder) }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            row
            if isExpanded {
                ForEach(model.childFolders(of: folder.id)) { child in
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