import SwiftUI

private struct GraphItem: Identifiable {
    let revision: Revision
    let group: FoldGroup?
    let inExpandedGroup: Bool
    let x: CGFloat
    let y: CGFloat
    var id: Int { revision.id }
}

struct VersionGraphView: View {
    let revisions: [Revision]
    let branches: [PromptBranch]
    let foldGroups: [FoldGroup]
    let baseID: Int?
    let selectedID: Int?
    @Binding var expandedGroups: Set<Int>
    @Binding var selectedFoldIDs: Set<Int>
    let onSelect: (Revision) -> Void
    let onCheckout: (Revision) -> Void
    let onNewBranch: (Revision) -> Void
    let onSwitchBranch: (PromptBranch) -> Void
    let onRenameBranch: (PromptBranch) -> Void
    let onArchive: (Revision) -> Void
    let onUnarchive: (Revision) -> Void
    let onUnfold: (FoldGroup) -> Void
    @State private var hoveredID: Int?
    @State private var hoveringCardID: Int?
    @State private var dragStart: CGPoint?
    @State private var dragCurrent: CGPoint?

    private let laneWidth: CGFloat = 150
    private let rowHeight: CGFloat = 32
    private let hitWidth: CGFloat = 32
    private let labelWidth: CGFloat = 106
    private let laneColors: [Color] = [.blue, .teal, .purple, .green, .pink, .indigo, .mint, .brown]

    private var orderedBranches: [PromptBranch] {
        branches.sorted { a, b in
            if a.originID == nil { return true }
            if b.originID == nil { return false }
            return a.id < b.id
        }
    }

    private func color(for branchID: Int?) -> Color {
        guard let index = orderedBranches.firstIndex(where: { $0.id == branchID }) else { return .blue }
        return laneColors[index % laneColors.count]
    }

    private func group(for revision: Revision) -> FoldGroup? {
        foldGroups.first { group in
            guard group.branchID == revision.branchID,
                  let first = revisions.first(where: { $0.id == group.firstID }),
                  let last = revisions.first(where: { $0.id == group.lastID }) else { return false }
            return first.number <= revision.number && revision.number <= last.number
        }
    }

    private func positions(mainX: CGFloat) -> [Int: CGPoint] {
        var result: [Int: CGPoint] = [:]
        for (index, branch) in orderedBranches.enumerated() {
            let originY = branch.originID.flatMap { result[$0]?.y }
            var y = originY.map { $0 + rowHeight } ?? 49
            for revision in revisions.filter({ $0.branchID == branch.id }).sorted(by: { $0.number < $1.number }) {
                if let group = group(for: revision), !expandedGroups.contains(group.id), revision.id != group.firstID {
                    result[revision.id] = result[group.firstID]
                    continue
                }
                if revision.archived {
                    result[revision.id] = CGPoint(x: mainX + CGFloat(index) * laneWidth + 30, y: y - rowHeight / 2)
                    continue
                }
                result[revision.id] = CGPoint(x: mainX + CGFloat(index) * laneWidth, y: y)
                y += rowHeight
            }
        }
        return result
    }

    private func items(mainX: CGFloat) -> [GraphItem] {
        let places = positions(mainX: mainX)
        return revisions.compactMap { revision in
            guard let point = places[revision.id] else { return nil }
            let group = group(for: revision)
            if let group, !expandedGroups.contains(group.id), group.firstID != revision.id { return nil }
            return GraphItem(revision: revision, group: group?.firstID == revision.id ? group : nil,
                             inExpandedGroup: group.map { expandedGroups.contains($0.id) } ?? false,
                             x: point.x, y: point.y)
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let mainX = geometry.size.width / 2
            let graphItems = items(mainX: mainX)
            ScrollView([.horizontal, .vertical]) {
                ZStack(alignment: .topLeading) {
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .local)
                            .onChanged { value in
                                if dragStart == nil { dragStart = value.startLocation }
                                dragCurrent = value.location
                            }
                            .onEnded { value in
                                let rect = selectionRect(from: dragStart ?? value.startLocation, to: value.location)
                                selectedFoldIDs = Set(graphItems.filter { rect.contains(CGPoint(x: $0.x, y: $0.y)) }.map(\.id))
                                dragStart = nil; dragCurrent = nil
                            })
                    Canvas { context, _ in drawConnections(in: &context, items: graphItems) }.allowsHitTesting(false)
                    ForEach(Array(orderedBranches.enumerated()), id: \.element.id) { index, branch in
                        Text(branch.originID == nil ? "主线" : branch.name)
                            .font(.caption).fontWeight(.semibold).foregroundStyle(color(for: branch.id))
                            .frame(width: laneWidth - 14, alignment: .leading)
                            .position(x: mainX + CGFloat(index) * laneWidth + (laneWidth - 14) / 2 - 12, y: 19)
                            .contextMenu {
                                Button("切换到此分支") { onSwitchBranch(branch) }
                                Button("重命名分支") { onRenameBranch(branch) }
                            }
                    }
                    ForEach(graphItems) { item in
                        nodeButton(item)
                    }
                    if let dragStart, let dragCurrent {
                        let rect = selectionRect(from: dragStart, to: dragCurrent)
                        Rectangle().fill(Color.accentColor.opacity(0.12))
                            .overlay(Rectangle().stroke(Color.accentColor.opacity(0.65)))
                            .frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX, y: rect.midY)
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: max(geometry.size.width, mainX + CGFloat(orderedBranches.count) * laneWidth),
                       height: max(geometry.size.height, (graphItems.map(\.y).max() ?? 49) + 65), alignment: .topLeading)
            }
        }
    }

    private func selectionRect(from start: CGPoint, to end: CGPoint) -> CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
               width: abs(end.x - start.x), height: abs(end.y - start.y))
    }

    private func visibleParent(of revision: Revision, in visible: [Int: GraphItem]) -> GraphItem? {
        var parentID = revision.parentID
        while let id = parentID {
            if let item = visible[id], !item.revision.archived { return item }
            parentID = revisions.first(where: { $0.id == id })?.parentID
        }
        return nil
    }

    private func drawConnections(in context: inout GraphicsContext, items: [GraphItem]) {
        let visible = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        let sameLane = items.filter { item in
            guard let parent = visibleParent(of: item.revision, in: visible) else { return false }
            return parent.x == item.x
        }
        for item in sameLane + items.filter({ item in
            guard let parent = visibleParent(of: item.revision, in: visible) else { return false }
            return parent.x != item.x
        }) {
            guard let parent = visibleParent(of: item.revision, in: visible) else { continue }
            var path = Path()
            path.move(to: CGPoint(x: parent.x, y: parent.y))
            if item.revision.archived {
                path.addLine(to: CGPoint(x: item.x, y: item.y))
                context.stroke(path, with: .color(.gray.opacity(0.65)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            } else {
                if parent.x != item.x {
                    let turnY = parent.y + rowHeight / 2
                    path.addQuadCurve(to: CGPoint(x: parent.x + 18, y: turnY),
                                      control: CGPoint(x: parent.x + 18, y: parent.y + 3))
                    path.addLine(to: CGPoint(x: item.x, y: turnY))
                }
                path.addLine(to: CGPoint(x: item.x, y: item.y))
                context.stroke(path, with: .color(color(for: item.revision.branchID).opacity(0.85)), lineWidth: 1.8)
            }
        }
        for group in foldGroups where expandedGroups.contains(group.id) {
            guard let first = visible[group.firstID], let last = visible[group.lastID] else { continue }
            let x = first.x - 15
            var bracket = Path()
            bracket.move(to: CGPoint(x: x + 5, y: first.y - 13))
            bracket.addLine(to: CGPoint(x: x, y: first.y - 13))
            bracket.addLine(to: CGPoint(x: x, y: last.y + 13))
            bracket.addLine(to: CGPoint(x: x + 5, y: last.y + 13))
            context.stroke(bracket, with: .color(color(for: group.branchID).opacity(0.4)), lineWidth: 1.2)
        }
    }

    private func nodeButton(_ item: GraphItem) -> some View {
        let revision = item.revision
        let branchColor = color(for: revision.branchID)
        let selected = revision.id == selectedID
        let circleColor: Color = selected ? .orange : revision.archived ? .gray :
            (item.group != nil && !item.inExpandedGroup) || item.inExpandedGroup ? branchColor.opacity(0.4) : branchColor
        return HStack(spacing: 4) {
            Button {
                selectedFoldIDs.removeAll()
                if let group = item.group {
                    if expandedGroups.contains(group.id) { expandedGroups.remove(group.id) }
                    else { expandedGroups.insert(group.id) }
                }
                else { onSelect(revision) }
            } label: {
                ZStack {
                    Rectangle().fill(Color.white.opacity(0.001))
                        .frame(width: hitWidth, height: hitWidth)
                    if revision.id == baseID && !selected {
                        Circle().stroke(branchColor.opacity(0.8), lineWidth: 1.5).frame(width: 25, height: 25)
                    }
                    if selectedFoldIDs.contains(revision.id) && !selected {
                        Circle().stroke(Color.white.opacity(0.9), lineWidth: 3).frame(width: 26, height: 26)
                    }
                    Circle().fill(circleColor).frame(width: selected ? 23 : item.group == nil ? 14 : 18,
                                                      height: selected ? 23 : item.group == nil ? 14 : 18)
                    if item.group != nil { Image(systemName: "square.stack.3d.up.fill").font(.system(size: 8)).foregroundStyle(.white) }
                }
                .frame(width: hitWidth, height: hitWidth)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .accessibilityLabel("\(revision.summary.isEmpty ? "无备注" : revision.summary)，\(revision.createdAt.formatted(date: .abbreviated, time: .shortened))")
            .help(item.group.map { "\(expandedGroups.contains($0.id) ? "收起" : "展开") \($0.count) 个版本" } ?? "单击预览版本")
            .onHover { hovering in
                if hovering { hoveredID = revision.id }
                else { endHover(for: revision.id) }
            }
            .popover(isPresented: Binding(get: { hoveredID == revision.id }, set: { if !$0 { hoveredID = nil; hoveringCardID = nil } }), arrowEdge: .trailing) {
                hoverCard(item).padding(14).frame(width: 270, alignment: .leading)
                    .onHover { hovering in
                        hoveringCardID = hovering ? revision.id : nil
                        if !hovering { endHover(for: revision.id) }
                    }
            }
            .contextMenu { nodeMenu(item) }
            Text(item.group != nil && !item.inExpandedGroup ? "折叠 \(item.group!.count) 个版本" :
                 (revision.summary.isEmpty ? "无备注" : revision.summary))
                .lineLimit(2)
                .font(.caption2)
                .foregroundStyle(revision.archived ? .gray : .primary)
                .frame(width: labelWidth, alignment: .leading)
                .allowsHitTesting(false)
        }
        .frame(width: hitWidth + 4 + labelWidth, alignment: .leading)
        .position(x: item.x + (hitWidth + 4 + labelWidth) / 2 - hitWidth / 2, y: item.y)
    }

    @ViewBuilder private func hoverCard(_ item: GraphItem) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if let group = item.group, !item.inExpandedGroup {
                let members = revisions.filter { $0.branchID == group.branchID && $0.number >= number(group.firstID) && $0.number <= number(group.lastID) }.sorted { $0.number < $1.number }
                Text("折叠了 \(group.count) 个版本").fontWeight(.semibold)
                if let first = members.first, let last = members.last {
                    Text("\(first.createdAt.formatted(date: .abbreviated, time: .shortened)) — \(last.createdAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(members) { node in
                            Text(node.summary.isEmpty ? "无备注" : node.summary).font(.caption).fontWeight(.semibold)
                            if !node.details.isEmpty { Text(node.details).font(.caption2).textSelection(.enabled) }
                        }
                    }
                }
                .frame(maxHeight: 280)
            } else {
                Text(item.revision.createdAt, format: .dateTime.year().month().day().hour().minute())
                    .font(.caption).foregroundStyle(.secondary)
                Text(item.revision.summary.isEmpty ? "无简要备注" : item.revision.summary).fontWeight(.semibold)
                if !item.revision.details.isEmpty {
                    Divider()
                    Text(item.revision.details).font(.caption).textSelection(.enabled)
                }
            }
        }
    }

    private func endHover(for id: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            if hoveredID == id && hoveringCardID != id { hoveredID = nil }
        }
    }

    @ViewBuilder private func nodeMenu(_ item: GraphItem) -> some View {
        let node = item.revision
        if let group = item.group {
            Button(expandedGroups.contains(group.id) ? "收起版本组" : "展开版本组") {
                if expandedGroups.contains(group.id) { expandedGroups.remove(group.id) }
                else { expandedGroups.insert(group.id) }
            }
            Button("解除折叠") { onUnfold(group) }
            Button("预览此版本") { onSelect(node) }
        } else if node.archived {
            Button("预览灰色节点") { onSelect(node) }
            Button("恢复灰色节点") { onUnarchive(node) }
        } else {
            Button("预览") { onSelect(node) }
            Button("回到此版本") { onCheckout(node) }
            Button("从这里新建分支") { onNewBranch(node) }
            Divider()
            Button("移至灰色节点") { onArchive(node) }
        }
    }

    private func number(_ id: Int) -> Int { revisions.first(where: { $0.id == id })?.number ?? 0 }
}
