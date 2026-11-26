import SwiftUI

private let workbenchColors = ["#5DADE2", "#66BB88", "#BF85D5", "#E8A23A", "#E87686"]

struct WorkbenchEditorView: View {
    @Binding var state: WorkbenchState
    let source: Prompt?
    @Binding var selectedID: UUID?
    let copy: () -> Void
    let saveAs: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text("来源提示词").font(.headline).padding(14)
                Divider()
                if let source, source.deletedAt == nil {
                    Text(source.title).font(.title3).padding(14)
                    if !source.tags.isEmpty { Text(source.tags).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14) }
                    PlaceholderEditor(promptID: source.id, editable: false, text: .constant(source.body),
                                      styles: .constant(source.placeholderStyles), insertion: .constant(nil))
                        .padding(14)
                } else { ContentUnavailableView("选择来源提示词", systemImage: "doc.text").frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            VStack(spacing: 0) {
                HStack {
                    Text("组合结果").font(.headline)
                    Spacer()
                    Button("复制全部", action: copy).disabled(state.combined().body.isEmpty)
                        .keyboardShortcut("c", modifiers: [.command, .shift])
                    Button("另存为新提示词", action: saveAs).disabled(state.combined().body.isEmpty)
                }.padding(14)
                Divider()
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(state.modules) { module in
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Circle().fill(workbenchColor(module.color)).frame(width: 10, height: 10)
                                        Text(module.name).font(.caption).foregroundStyle(.secondary)
                                        Spacer()
                                    }
                                    PlaceholderEditor(promptID: module.id.hashValue,
                                                      text: bodyBinding(module.id), styles: stylesBinding(module.id),
                                                      insertion: .constant(nil))
                                        .frame(minHeight: 100)
                                }
                                .padding(10)
                                .background(workbenchColor(module.color).opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(selectedID == module.id ? workbenchColor(module.color) : .clear, lineWidth: 2))
                                .id(module.id)
                            }
                        }.padding(12)
                    }
                    .onChange(of: selectedID) { _, id in if let id { withAnimation { reader.scrollTo(id, anchor: .center) } } }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func bodyBinding(_ id: UUID) -> Binding<String> {
        Binding(get: { state.modules.first(where: { $0.id == id })?.body ?? "" },
                set: { state.edit(id, body: $0, styles: state.modules.first(where: { $0.id == id })?.styles ?? []) })
    }

    private func stylesBinding(_ id: UUID) -> Binding<[PlaceholderStyle]> {
        Binding(get: { state.modules.first(where: { $0.id == id })?.styles ?? [] },
                set: { state.edit(id, body: state.modules.first(where: { $0.id == id })?.body ?? "", styles: $0) })
    }
}

func workbenchColor(_ hex: String) -> Color {
    let n = Int(hex.dropFirst(), radix: 16) ?? 0x5DADE2
    return Color(red: Double((n >> 16) & 255) / 255, green: Double((n >> 8) & 255) / 255, blue: Double(n & 255) / 255)
}

struct WorkbenchPanel: View {
    let state: WorkbenchState
    @Binding var selectedID: UUID?
    let prompts: [Prompt]
    let change: (WorkbenchState) -> Void
    let undo: () -> Void
    let canUndo: Bool
    let invalidDrop: (String) -> Void
    @State private var target: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("工作台").font(.headline)
                Spacer()
                Button { var next = state; next.add(); change(next) } label: { Image(systemName: "plus") }
                    .help("新增空模块")
                Button(action: undo) { Image(systemName: "arrow.uturn.backward") }
                    .disabled(!canUndo).help("撤销结构操作")
                Button { change(WorkbenchState()) } label: { Image(systemName: "trash") }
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
                change(next)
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
                    Button("解除分组") { var next = state; next.ungroup(entry.id); change(next) }
                    Button(role: .destructive) { var next = state; next.deleteEntry(entry.id); change(next) } label: { Image(systemName: "trash") }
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
                Button(role: .destructive) { var next = state; next.delete(module.id); change(next) } label: { Image(systemName: "xmark") }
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
        .background(workbenchColor(module.color).opacity(selectedID == module.id ? 0.28 : 0.13), in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture { selectedID = module.id }
        .help(target == "top:\(module.id)" ? "放在前面并分组" : target == "bottom:\(module.id)" ? "放在后面并分组" : "拖入提示词或模块")
    }

    private func handleDrop(_ payload: String?, on id: UUID, upper: Bool) -> Bool {
        guard let payload else { return false }
        if payload.hasPrefix("prompt:"), let promptID = Int(payload.dropFirst(7)),
           let prompt = prompts.first(where: { $0.id == promptID }) {
            var next = state
            if next.fill(id, from: prompt) { change(next); return true }
            invalidDrop("该模块已有内容，请先新增空模块")
            return false
        }
        guard payload.hasPrefix("module:") || payload.hasPrefix("entry:"),
              let source = UUID(uuidString: String(payload.split(separator: ":").last ?? "")) else { return false }
        var next = state
        guard next.move(source, before: nil, groupWith: id, after: !upper) else { return false }
        change(next)
        return true
    }
}
