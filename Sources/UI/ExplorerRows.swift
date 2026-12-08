import SwiftUI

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
    @Environment(\.appAccent) private var accent
    @Environment(\.appAccentContrast) private var accentContrast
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
                .foregroundStyle(isSelected ? accentContrast : accent)
            Text(folder.name).font(.callout).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.leading, 6 + CGFloat(depth) * 14)
        .padding(.trailing, 6)
        .frame(height: 24)
        .foregroundStyle(isSelected ? accentContrast : Color.primary)
        .background(isSelected ? accent
                    : hovering ? Color.primary.opacity(0.06) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5))
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 5)
                    .stroke(accent, lineWidth: 1.5)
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
    @Environment(\.appAccent) private var accent
    @Environment(\.appAccentContrast) private var accentContrast
    var restorable = true
    @State private var hovering = false
    @State private var dropTargeted = false
    @State private var showPreview = false
    @State private var previewTask: Task<Void, Never>?

    private var isSelected: Bool { model.promptID == prompt.id }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "doc.text")
                .font(.system(size: 10))
                .foregroundStyle(isSelected ? accentContrast.opacity(0.85) : Color.secondary)
            if !trashed, let session = model.sessions.first(where: {
                $0.promptID == prompt.id && $0.isEditingDraft
            }) {
                ExplorerDraftTitle(session: session)
            } else {
                Text(prompt.title).font(.callout).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 6 + CGFloat(depth) * 14 + 15)
        .padding(.trailing, 6)
        .frame(height: 24)
        .foregroundStyle(isSelected ? accentContrast : Color.primary)
        .background(isSelected ? accent
                    : hovering ? Color.primary.opacity(0.06) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5))
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 5)
                    .stroke(accent, lineWidth: 1.5)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.choosePrompt(prompt.id) }
        .onHover { inside in
            hovering = inside
            schedulePreview(inside)
        }
        .popover(isPresented: $showPreview, arrowEdge: .leading) {
            PromptPreviewCard(prompt: prompt)
        }
        .onDisappear {
            previewTask?.cancel()
            showPreview = false
        }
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
                if model.workbenchAvailable {
                    Button("加入第一个空模块") { model.fillFirstEmptyModule(with: prompt) }
                }
                Divider()
                Button("重命名…") { model.beginRenamePrompt(prompt.id) }
                Button("删除整个提示词", role: .destructive) { model.trashPrompt(prompt.id) }
            }
        }
    }
}

private struct ExplorerDraftTitle: View {
    @ObservedObject var session: EditorSession

    var body: some View {
        Text(session.title).font(.callout).lineLimit(1)
    }
}

extension ExplorerPromptRow {
    /// 悬停一小段时间后显示右侧预览，移开立即收起。
    private func schedulePreview(_ inside: Bool) {
        previewTask?.cancel()
        guard inside, !trashed else {
            showPreview = false
            return
        }
        previewTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(420))
            guard !Task.isCancelled else { return }
            showPreview = true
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
            .foregroundStyle(selected ? contrastColor(for: TagStyle.hex(for: tag)) : Color.primary)
            .background(TagStyle.color(for: tag).opacity(selected ? 1 : 0.28), in: TagBadgeShape())
            .overlay(TagBadgeShape().stroke(TagStyle.color(for: tag).opacity(selected ? 1 : 0.45), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .help(Text(selected ? "取消筛选：\(tag)" : "筛选标签：\(tag)"))
    }
}
