import SwiftUI

struct PromptPane: View {
    @ObservedObject var model: LibraryViewModel

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(model.showingTrash ? "垃圾桶" : "提示词",
                       systemImage: model.showingTrash ? "trash" : "text.alignleft") {
                if !model.showingTrash {
                    Button { model.createPrompt() } label: { Image(systemName: "plus") }
                        .help("新建提示词")
                }
            }
            TextField("搜索标题、内容、标签", text: $model.search)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            Divider()
            if model.visiblePrompts.isEmpty {
                ContentUnavailableView(
                    model.search.isEmpty ? (model.showingTrash ? "垃圾桶为空" : "这里还没有提示词") : "没有搜索结果",
                    systemImage: model.search.isEmpty ? (model.showingTrash ? "trash" : "text.badge.plus") : "magnifyingglass",
                    description: Text(model.search.isEmpty
                        ? (model.showingTrash ? "删除的提示词会出现在这里" : "点击右上角的 + 添加")
                        : "试试其他关键词"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(model.visiblePrompts) { prompt in
                            promptRow(prompt)
                        }
                    }.padding(7)
                }
            }
        }
    }

    private func promptRow(_ prompt: Prompt) -> some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 5) {
                Text(prompt.title).fontWeight(.medium).lineLimit(1)
                Text(prompt.body.isEmpty ? "空内容" : prompt.body)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                HStack {
                    Text(prompt.version == 0 ? "未提交" : "基于 #\(prompt.version)")
                    Spacer()
                    if prompt.version > 0 { Text(prompt.updatedAt, style: .date) }
                }
                .font(.caption2).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { model.choosePrompt(prompt.id) }
            .draggable("prompt:\(prompt.id)")

            if !model.showingTrash {
                if model.workbenchMode {
                    Image(systemName: "line.3.horizontal")
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 28)
                        .contentShape(Rectangle())
                        .draggable("prompt:\(prompt.id)")
                        .help("拖入工作台空模块")
                }
                if model.workbenchMode {
                    Button { fillFirstEmptyModule(with: prompt) } label: {
                        Image(systemName: "plus.square.on.square")
                    }
                    .buttonStyle(.plain).help("加入第一个空模块")
                }
                Button { model.copy(prompt.body) } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.plain)
                    .help("复制提示词")
            }
        }
        .padding(9)
        .background(model.promptID == prompt.id ? Color.accentColor.opacity(0.18) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 7))
        .contextMenu {
            if model.showingTrash {
                Button("恢复提示词") { model.restorePrompt(prompt.id) }
                Button("永久删除", role: .destructive) { model.confirmPurgePromptID = prompt.id }
            } else {
                Menu("移动到文件夹") {
                    Button("未分类") { model.movePrompt(prompt.id, to: nil) }
                    ForEach(model.store.folders) { folder in
                        Button(folder.name) { model.movePrompt(prompt.id, to: folder.id) }
                    }
                }
                Button("删除整个提示词", role: .destructive) { model.trashPrompt(prompt.id) }
            }
        }
    }

    private func fillFirstEmptyModule(with prompt: Prompt) {
        guard let empty = model.workbench.modules.first(where: { $0.body.isEmpty && $0.sourceID == nil }) else {
            model.errorMessage = "请先在工作台新增空模块"
            return
        }
        var next = model.workbench
        if next.fill(empty.id, from: prompt) {
            model.changeWorkbench(next)
            model.selectedWorkbenchID = empty.id
        }
    }
}