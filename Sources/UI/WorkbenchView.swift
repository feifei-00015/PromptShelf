import SwiftUI

struct WorkbenchEditorView: View {
    @ObservedObject var model: LibraryViewModel

    var body: some View {
        GeometryReader { geometry in
            let available = geometry.size.width
            let sourceWidth = min(max(260, model.workbenchSourceWidth), max(260, available - 260))
            HStack(spacing: 0) {
                sourceColumn
                    .frame(width: sourceWidth)
                    .frame(maxHeight: .infinity)
                ResizeHandle(width: $model.workbenchSourceWidth,
                             range: 260...max(280, available - 260),
                             direction: 1)
                resultColumn
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var sourceColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("来源提示词").font(.headline).padding(14)
            Divider()
            if let source = model.selectedPrompt, source.deletedAt == nil {
                Text(source.title).font(.title3).padding(14)
                if !source.tags.isEmpty {
                    Text(source.tags).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14)
                }
                PlaceholderEditor(identity: .prompt(source.id), editable: false,
                                  palette: model.placeholderPalette,
                                  text: .constant(source.body),
                                  styles: .constant(source.placeholderStyles),
                                  insertion: .constant(nil))
                    .padding(14)
            } else {
                ContentUnavailableView("选择来源提示词", systemImage: "doc.text")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var resultColumn: some View {
        VStack(spacing: 0) {
            HStack {
                Text("组合结果").font(.headline)
                Spacer()
                Button("复制全部") { model.copy(model.workbench.combined().body) }
                    .disabled(model.workbench.combined().body.isEmpty)
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                Button("另存为新提示词") { model.presentSaveWorkbench() }
                    .disabled(model.workbench.combined().body.isEmpty)
            }.padding(14)
            Divider()
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(model.workbench.modules) { module in
                            moduleEditor(module)
                        }
                    }.padding(12)
                }
                .onChange(of: model.selectedWorkbenchID) { _, id in
                    if let id { withAnimation { reader.scrollTo(id, anchor: .center) } }
                }
            }
        }
    }

    private func moduleEditor(_ module: WorkbenchModule) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Circle().fill(workbenchColor(module.color)).frame(width: 10, height: 10)
                Text(module.name).font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            PlaceholderEditor(identity: .module(module.id),
                              palette: model.placeholderPalette,
                              text: bodyBinding(module.id), styles: stylesBinding(module.id),
                              insertion: .constant(nil))
                .frame(minHeight: 100)
        }
        .padding(10)
        .background(workbenchColor(module.color).opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8)
            .stroke(model.selectedWorkbenchID == module.id ? workbenchColor(module.color) : .clear, lineWidth: 2))
        .id(module.id)
    }

    private func bodyBinding(_ id: UUID) -> Binding<String> {
        Binding(get: { model.workbench.modules.first(where: { $0.id == id })?.body ?? "" },
                set: { value in
                    let styles = model.workbench.modules.first(where: { $0.id == id })?.styles ?? []
                    model.workbench.edit(id, body: value, styles: styles)
                })
    }

    private func stylesBinding(_ id: UUID) -> Binding<[PlaceholderStyle]> {
        Binding(get: { model.workbench.modules.first(where: { $0.id == id })?.styles ?? [] },
                set: { value in
                    let body = model.workbench.modules.first(where: { $0.id == id })?.body ?? ""
                    model.workbench.edit(id, body: body, styles: value)
                })
    }
}

struct WorkbenchPanel: View {
    @ObservedObject var model: LibraryViewModel
    @State private var target: String?

    private var state: WorkbenchState { model.workbench }
    private var fillablePrompts: [Prompt] { model.store.prompts.filter { $0.deletedAt == nil } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("工作台").font(.headline)
                Spacer()
                Button { var next = state; next.add(); model.changeWorkbench(next) } label: { Image(systemName: "plus") }
                    .help("新增空模块")
                Button { model.undoWorkbench() } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(model.workbenchUndo.isEmpty).help("撤销结构操作")
                Button { model.changeWorkbench(WorkbenchState()) } label: { Image(systemName: "trash") }
                    .disabled(state.entries.isEmpty).help("清空工作台")
            }.buttonStyle(.plain).padding(12).frame(height: 54)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    gap(before: state.entries.first?.id)
                    ForEach(state.entries) { entry in
                        entryCard(entry)
                        gap(before: nextID(after: entry.id))
                    }
                }.padding(10)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func nextID(after id: UUID) -> UUID? {
        guard let index = state.entries.firstIndex(where: { $0.id == id }), index + 1 < state.entries.count else { return nil }
        return state.entries[index + 1].id
    }

    private func gap(before id: UUID?) -> some View {
        Rectangle().fill(target == "gap:\(id?.uuidString ?? "end")" ? Color.accentColor : Color.clear)
            .frame(height: 12).contentShape(Rectangle())
            .dropDestination(for: String.self) { payloads, _ in
                guard let payload = payloads.first, payload.hasPrefix("entry:") || payload.hasPrefix("module:"),
                      let source = UUID(uuidString: String(payload.split(separator: ":").last ?? "")) else { return false }
                var next = state
                guard next.move(source, before: id) else { return false }
                model.changeWorkbench(next)
                return true
            } isTargeted: { target = $0 ? "gap:\(id?.uuidString ?? "end")" : nil }
    }

    private func entryCard(_ entry: WorkbenchEntry) -> some View {
        VStack(spacing: 5) {
            if entry.grouped {
                HStack {
                    Image(systemName: "line.3.horizontal").draggable("entry:\(entry.id)")
                    Text("模块组").font(.caption)
                    Spacer()
                    Button("解除分组") { var next = state; next.ungroup(entry.id); model.changeWorkbench(next) }
                    Button(role: .destructive) { var next = state; next.deleteEntry(entry.id); model.changeWorkbench(next) } label: { Image(systemName: "trash") }
                }.font(.caption).buttonStyle(.plain)
            }
            ForEach(entry.modules) { module in moduleCard(module, entry: entry) }
        }
        .padding(8)
        .background(entry.grouped ? Color.gray.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(entry.grouped ? Color.gray.opacity(0.4) : .clear))
    }

    private func moduleCard(_ module: WorkbenchModule, entry: WorkbenchEntry) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                    .draggable("module:\(module.id)")
                Circle().fill(workbenchColor(module.color)).frame(width: 11, height: 11)
                Text(module.name).lineLimit(1)
                Spacer()
                Button(role: .destructive) { var next = state; next.delete(module.id); model.changeWorkbench(next) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).help("删除模块")
            }.padding(9)
                .background(target == "top:\(module.id)" ? Color.accentColor.opacity(0.35) : .clear)
                .dropDestination(for: String.self) { payloads, _ in
                    handleDrop(payloads.first, on: module.id, upper: true)
                } isTargeted: { target = $0 ? "top:\(module.id)" : nil }
            Text(module.body.isEmpty ? "拖入提示词" : module.body)
                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 9).padding(.bottom, 8)
                .frame(minHeight: 36)
                .background(target == "bottom:\(module.id)" ? Color.accentColor.opacity(0.35) : .clear)
                .contentShape(Rectangle())
                .dropDestination(for: String.self) { payloads, _ in
                    handleDrop(payloads.first, on: module.id, upper: false)
                } isTargeted: { target = $0 ? "bottom:\(module.id)" : nil }
        }
        .background(workbenchColor(module.color).opacity(model.selectedWorkbenchID == module.id ? 0.28 : 0.13),
                    in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture { model.selectedWorkbenchID = module.id }
        .help(target == "top:\(module.id)" ? "放在前面并分组" : target == "bottom:\(module.id)" ? "放在后面并分组" : "拖入提示词或模块")
    }

    private func handleDrop(_ payload: String?, on id: UUID, upper: Bool) -> Bool {
        guard let payload else { return false }
        if payload.hasPrefix("prompt:"), let promptID = Int(payload.dropFirst(7)),
           let prompt = fillablePrompts.first(where: { $0.id == promptID }) {
            var next = state
            if next.fill(id, from: prompt) { model.changeWorkbench(next); return true }
            model.errorMessage = "该模块已有内容，请先新增空模块"
            return false
        }
        guard payload.hasPrefix("module:") || payload.hasPrefix("entry:"),
              let source = UUID(uuidString: String(payload.split(separator: ":").last ?? "")) else { return false }
        var next = state
        guard next.move(source, before: nil, groupWith: id, after: !upper) else { return false }
        model.changeWorkbench(next)
        return true
    }
}