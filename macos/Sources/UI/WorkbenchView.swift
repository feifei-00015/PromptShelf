import AppKit
import SwiftUI

/// 工作台的一行：一张独立卡片，或一个连续编组。
private enum WorkbenchRow: Identifiable {
    case card(WorkbenchModule)
    case group(id: UUID, cards: [WorkbenchModule])

    var id: String {
        switch self {
        case .card(let card):
            return "card-\(card.id.uuidString)"
        case .group(let id, let cards):
            return "group-\(id.uuidString)-\(cards.first?.id.uuidString ?? "")"
        }
    }
}

/// 右侧功能区里的工作台。所有拼接操作都在这一栏完成，中间编辑区保持原样。
struct WorkbenchPanel: View {
    @ObservedObject var model: LibraryViewModel
    @Environment(\.appAccent) private var accent

    @State private var confirmClear = false
    @State private var panelTargeted = false
    /// 自绘拖拽状态。用 @State 持有引用，避免每次拖动都重绘整个面板；
    /// 只有 WorkbenchDragOverlay 订阅它的变化。
    @State private var drag = WorkbenchDragController()

    private var state: WorkbenchState { model.workbench }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                header(scrollTo: { id in scroll(proxy, to: id) })
                Divider()
                content(scrollTo: { id in scroll(proxy, to: id) })
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .confirmationDialog("清空工作台？", isPresented: $confirmClear) {
            Button("清空", role: .destructive) { model.clearWorkbench() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("所有模块和编组都会被清空，提示词本身不会受影响。")
        }
        .onDisappear { drag.reset() }
    }

    // MARK: - 顶部

    private func header(scrollTo: @escaping (UUID) -> Void) -> some View {
        HStack(spacing: 8) {
            Button { model.openWorkbenchPreview() } label: {
                Label("生成预览", systemImage: "eye")
            }
            .buttonStyle(EditorActionButtonStyle(active: model.workbenchPreviewOpen))
            .disabled(model.workbench.combined().body.isEmpty)
            .help("打开拼接后的成品预览")

            Spacer(minLength: 2)

            if !state.cards.isEmpty {
                Text("\(state.cards.count) 张")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Button {
                let id = model.addWorkbenchCard()
                scrollTo(id)
            } label: {
                Image(systemName: "plus").frame(width: 26, height: 24)
            }
            .buttonStyle(ExplorerIconButtonStyle())
            .help("新建空模块")

            Button { model.undoWorkbench() } label: {
                Image(systemName: "arrow.uturn.backward").frame(width: 26, height: 24)
            }
            .buttonStyle(ExplorerIconButtonStyle())
            .disabled(model.workbenchUndo.isEmpty)
            .help("撤销换序、编组或删除")

            Menu {
                Button("复制纯文本") {
                    model.copy(model.workbench.combined().body)
                }
                .disabled(model.workbench.combined().body.isEmpty)
                .help("复制拼接结果，去掉占位符的【】和（cN）")
                Button("另存为新提示词…") { model.presentSaveWorkbench() }
                    .disabled(model.workbench.combined().body.isEmpty)
                Divider()
                Button("全部展开") { model.collapseAllWorkbenchCards(false) }
                Button("全部收起") { model.collapseAllWorkbenchCards(true) }
            } label: {
                Image(systemName: "ellipsis.circle").frame(width: 26, height: 24)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("更多操作")

            Button { confirmClear = true } label: {
                Image(systemName: "trash").frame(width: 26, height: 24)
            }
            .buttonStyle(ExplorerIconButtonStyle())
            .disabled(state.cards.isEmpty)
            .help("清空工作台")
        }
        .padding(.horizontal, 10)
        .frame(height: 48)
    }

    // MARK: - 内容

    /// 等新卡片进入视图树后再滚动，否则同一轮更新里 scrollTo 找不到目标。
    private func scroll(_ proxy: ScrollViewProxy, to id: UUID) {
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) }
        }
    }

    @ViewBuilder
    private func content(scrollTo: @escaping (UUID) -> Void) -> some View {
        if state.cards.isEmpty {
            emptyState(scrollTo: scrollTo)
        } else {
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(rows) { row in
                        rowView(row)
                    }
                }
                .padding(10)
                .coordinateSpace(name: WorkbenchCoordinateSpace.name)
                .onPreferenceChange(WorkbenchCardFrameKey.self) { frames in
                    drag.frames = frames
                }
                .onPreferenceChange(WorkbenchGroupFrameKey.self) { frames in
                    drag.groupFrames = frames
                }
                .overlay {
                    WorkbenchDragOverlay(drag: drag, model: model)
                }
            }
            .dropDestination(for: String.self) { payloads, _ in
                handlePanelDrop(payloads.first, scrollTo: scrollTo)
            } isTargeted: { panelTargeted = $0 }
            .overlay {
                if panelTargeted {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(accent.opacity(0.65), lineWidth: 1.5)
                        .padding(4)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func emptyState(scrollTo: @escaping (UUID) -> Void) -> some View {
        VStack(spacing: 12) {
            ContentUnavailableView("工作台是空的", systemImage: "square.stack.3d.up",
                                   description: Text("点击右上角 + 新建模块，或把左侧提示词直接拖到这里。"))
            Button("新建空模块") {
                _ = model.addWorkbenchCard()
            }
            .buttonStyle(EditorActionButtonStyle())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { payloads, _ in
            handlePanelDrop(payloads.first, scrollTo: scrollTo)
        } isTargeted: { panelTargeted = $0 }
        .overlay {
            if panelTargeted {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(accent.opacity(0.65), lineWidth: 1.5)
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private func rowView(_ row: WorkbenchRow) -> some View {
        switch row {
        case .card(let card):
            WorkbenchCardView(model: model, card: card, isGrouped: false, drag: drag)
        case .group(let id, let cards):
            WorkbenchGroupView(model: model, groupID: id, cards: cards, drag: drag)
        }
    }

    private var rows: [WorkbenchRow] {
        var result: [WorkbenchRow] = []
        var index = 0
        let cards = state.cards
        while index < cards.count {
            let card = cards[index]
            if let groupID = card.groupID {
                var members = [card]
                var next = index + 1
                while next < cards.count, cards[next].groupID == groupID {
                    members.append(cards[next])
                    next += 1
                }
                result.append(.group(id: groupID, cards: members))
                index = next
            } else {
                result.append(.card(card))
                index += 1
            }
        }
        return result
    }

    private func handlePanelDrop(_ payload: String?, scrollTo: @escaping (UUID) -> Void) -> Bool {
        guard let payload, let promptID = DragPayload.promptID(from: payload),
              let prompt = model.store.prompts.first(where: { $0.id == promptID && $0.deletedAt == nil })
        else { return false }
        let id = model.addWorkbenchCard(from: prompt)
        scrollTo(id)
        return true
    }
}

// MARK: - 编组

private struct WorkbenchGroupView: View {
    @ObservedObject var model: LibraryViewModel
    let groupID: UUID
    let cards: [WorkbenchModule]
    let drag: WorkbenchDragController

    private var isSelected: Bool {
        !cards.isEmpty && cards.allSatisfy { model.selectedWorkbenchIDs.contains($0.id) }
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Image(systemName: "square.stack.3d.up.fill")
                        .foregroundStyle(.secondary)
                    Text("编组 · \(cards.count) 张")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.10), in: Capsule())
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
                .highPriorityGesture(groupDragGesture)
                .onTapGesture { selectGroup() }
                .help("单击选中整组，拖动整组换位")

                Button("解散") { model.ungroupWorkbench(groupID) }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button { model.deleteWorkbenchGroup(groupID) } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .help("删除整组")
            }
            .buttonStyle(.plain)

            ForEach(cards) { card in
                WorkbenchCardView(model: model, card: card, isGrouped: true, drag: drag)
            }
        }
        .padding(7)
        .background(Color.primary.opacity(isSelected ? 0.13 : 0.08),
                    in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.primary.opacity(isSelected ? 0.65 : 0.18),
                              lineWidth: isSelected ? 2 : 1.2)
        }
        .overlay(alignment: .leading) {
            Capsule()
                .fill(Color.black.opacity(isSelected ? 0.48 : 0.30))
                .frame(width: 3)
                .padding(.vertical, 10)
                .padding(.leading, 2)
                .allowsHitTesting(false)
        }
        .background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: WorkbenchGroupFrameKey.self,
                    value: [groupID: proxy.frame(in: .named(WorkbenchCoordinateSpace.name))]
                )
            }
        }
        .contextMenu {
            if !isSelected {
                Button("选中整组") { selectGroup() }
            }
            Button("复制整组") {
                model.copy(cards.map(\.body).joined(separator: "\n\n"))
            }
            Divider()
            Button("解散编组") { model.ungroupWorkbench(groupID) }
            Button("删除整组", role: .destructive) { model.deleteWorkbenchGroup(groupID) }
        }
        .dropDestination(for: String.self) { payloads, _ in
            handlePromptDrop(payloads.first)
        }
    }

    private func selectGroup() {
        model.selectWorkbenchCards(Set(cards.map(\.id)),
                                   extending: NSEvent.modifierFlags.contains(.command))
    }

    private var groupDragGesture: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(WorkbenchCoordinateSpace.name))
            .onChanged { value in
                if drag.source == nil {
                    if !isSelected {
                        model.selectWorkbenchCards(Set(cards.map(\.id)), extending: false)
                    }
                    drag.begin(.group(groupID), at: value.location, model: model)
                } else {
                    drag.update(at: value.location)
                }
            }
            .onEnded { _ in drag.end() }
    }

    private func handlePromptDrop(_ payload: String?) -> Bool {
        guard let payload, let promptID = DragPayload.promptID(from: payload),
              let prompt = model.store.prompts.first(where: { $0.id == promptID && $0.deletedAt == nil })
        else { return false }
        let index = model.workbench.cards.lastIndex { $0.groupID == groupID }.map { $0 + 1 }
        _ = model.addWorkbenchCard(from: prompt, at: index)
        return true
    }
}

// MARK: - 卡片

private struct WorkbenchCardView: View {
    @ObservedObject var model: LibraryViewModel
    @Environment(\.appAccent) private var accent
    let card: WorkbenchModule
    let isGrouped: Bool
    let drag: WorkbenchDragController

    @State private var promptTargeted = false

    private var isSelected: Bool { model.selectedWorkbenchIDs.contains(card.id) }
    private var isEditing: Bool { model.editingWorkbenchIDs.contains(card.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            cardHeader
            if isEditing {
                editor
            } else if card.collapsed {
                collapsedPreview
            } else {
                expandedPreview
            }
        }
        .padding(9)
        .background(background, in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .stroke(border, lineWidth: isSelected ? 2 : 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: 9))
        .background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: WorkbenchCardFrameKey.self,
                    value: [card.id: proxy.frame(in: .named(WorkbenchCoordinateSpace.name))]
                )
            }
        }
        .onTapGesture { select() }
        .contextMenu { contextMenu }
        .dropDestination(for: String.self) { payloads, location in
            handlePromptDrop(payloads.first, at: location)
        } isTargeted: { promptTargeted = $0 }
        .modifier(WorkbenchCardDragGesture(enabled: !isEditing,
                                           cardID: card.id,
                                           drag: drag,
                                           model: model))
        .help("拖动整张卡片调整顺序；在另一张卡片中间停留 1 秒可编组")
        .id(card.id)
    }

    // MARK: 卡片头

    private var cardHeader: some View {
        HStack(spacing: 6) {
            Circle().fill(color(hex: card.color)).frame(width: 9, height: 9)
            Text(card.name)
                .font(.callout.weight(.medium))
                .lineLimit(1)
            if card.sourceID != nil {
                Image(systemName: "doc.on.doc")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .help("来源提示词的副本，编辑不会改原提示词")
            }
            Spacer(minLength: 4)
            if !isEditing {
                Button { model.toggleWorkbenchCollapse(card.id) } label: {
                    Image(systemName: card.collapsed ? "chevron.down" : "chevron.up")
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(ExplorerIconButtonStyle())
                .help(Text(LocalizedStringKey(card.collapsed ? "展开完整内容" : "收起")))
            }

            Button { model.toggleWorkbenchEditing(card.id) } label: {
                Image(systemName: isEditing ? "checkmark" : "pencil")
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(ExplorerIconButtonStyle())
            .help(Text(LocalizedStringKey(isEditing ? "完成编辑" : "编辑这份副本")))
        }
        .padding(.bottom, 6)
    }

    // MARK: 正文

    private var collapsedPreview: some View {
        Group {
            if card.body.isEmpty {
                Text("空模块，点右上角铅笔写入内容。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(PlaceholderPreviewText.attributed(card.body,
                                                       styles: card.styles,
                                                       palette: model.placeholderPalette))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 1)
    }

    private var expandedPreview: some View {
        Group {
            if card.body.isEmpty {
                Text("空模块，点右上角铅笔写入内容。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                PlaceholderReadView(identity: .module(card.id),
                                    palette: model.placeholderPalette,
                                    text: card.body,
                                    styles: card.styles)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .allowsHitTesting(false)
            }
        }
        .padding(.top, 1)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 6) {
            PlaceholderEditor(identity: .module(card.id),
                              palette: model.placeholderPalette,
                              focusOnMount: true,
                              text: bodyBinding,
                              styles: stylesBinding)
                .frame(height: 230)
            Text("只修改这个模块的副本，原提示词不会被改动。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 1)
    }

    private var bodyBinding: Binding<String> {
        Binding(
            get: { model.workbench.cards.first(where: { $0.id == card.id })?.body ?? "" },
            set: { value in
                guard let current = model.workbench.cards.first(where: { $0.id == card.id }) else { return }
                model.workbench.edit(card.id, body: value, styles: current.styles)
            }
        )
    }

    private var stylesBinding: Binding<[PlaceholderStyle]> {
        Binding(
            get: { model.workbench.cards.first(where: { $0.id == card.id })?.styles ?? [] },
            set: { value in
                guard let current = model.workbench.cards.first(where: { $0.id == card.id }) else { return }
                model.workbench.edit(card.id, body: current.body, styles: value)
            }
        )
    }

    // MARK: 外观

    private var background: Color {
        if isSelected { return color(hex: card.color).opacity(0.15) }
        return color(hex: card.color).opacity(isGrouped ? 0.065 : 0.05)
    }

    private var border: Color {
        if isSelected { return color(hex: card.color) }
        if promptTargeted { return accent.opacity(0.8) }
        return color(hex: card.color).opacity(0.18)
    }

    // MARK: 选择

    private func select() {
        let command = NSEvent.modifierFlags.contains(.command)
        model.selectWorkbenchCard(card.id, extending: command)
    }

    @ViewBuilder
    private var contextMenu: some View {
        if isSelected && model.selectedWorkbenchIDs.count >= 2 {
            Button("编组所选 \(model.selectedWorkbenchIDs.count) 张") {
                model.groupSelectedWorkbenchCards()
            }
            Divider()
        }
        Button(isEditing ? LocalizedStringKey("完成编辑") : LocalizedStringKey("编辑")) { model.toggleWorkbenchEditing(card.id) }
        if !isEditing {
            Button(card.collapsed ? LocalizedStringKey("展开") : LocalizedStringKey("收起")) { model.toggleWorkbenchCollapse(card.id) }
        }
        Button("复制正文") { model.copy(card.body) }
        Button("复制一张卡片") { model.duplicateWorkbenchCard(card.id) }
        if card.groupID != nil {
            Button("移出编组") { model.ungroupWorkbenchCard(card.id) }
        }
        Divider()
        Button("删除", role: .destructive) { model.deleteWorkbenchCard(card.id) }
    }

    // MARK: 拖入提示词

    private func handlePromptDrop(_ payload: String?, at location: CGPoint) -> Bool {
        guard let payload, let promptID = DragPayload.promptID(from: payload),
              let prompt = model.store.prompts.first(where: { $0.id == promptID && $0.deletedAt == nil })
        else { return false }
        if card.body.isEmpty && card.sourceID == nil {
            var next = model.workbench
            guard next.fill(card.id, from: prompt) else { return false }
            model.changeWorkbench(next)
            model.selectedWorkbenchIDs = [card.id]
            return true
        }
        // 拖到卡片顶部就在前面新建，否则在后面新建。
        let before = location.y < 36
        let insertAt = model.workbench.index(of: card.id).map { $0 + (before ? 0 : 1) }
        _ = model.addWorkbenchCard(from: prompt, at: insertAt)
        return true
    }
}

// MARK: - 自绘拖拽手势

private struct WorkbenchCardDragGesture: ViewModifier {
    let enabled: Bool
    let cardID: UUID
    let drag: WorkbenchDragController
    let model: LibraryViewModel

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.highPriorityGesture(
                DragGesture(minimumDistance: 6,
                            coordinateSpace: .named(WorkbenchCoordinateSpace.name))
                    .onChanged { value in
                        if drag.source == nil {
                            drag.begin(.card(cardID), at: value.location, model: model)
                        } else {
                            drag.update(at: value.location)
                        }
                    }
                    .onEnded { _ in drag.end() }
            )
        } else {
            content
        }
    }
}
