import SwiftUI

private struct GraphItem: Identifiable {
    let revision: Revision
    let group: FoldGroup?
    let inExpandedGroup: Bool
    let x: CGFloat
    let y: CGFloat
    let showsVersionLabel: Bool
    var id: Int { revision.id }
}

/// 版本树只画节点，所有文字都放进悬停卡片。
/// 一条提交占一行，分支决定节点的 x 轨道；不再有横向滚动，也不再在节点旁排备注。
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

    private let rowHeight: CGFloat = 36
    private let topInset: CGFloat = 26
    private let sideInset: CGFloat = 18
    private let hitSize: CGFloat = 30
    private let nodeSize: CGFloat = 11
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

    private func branchName(for branchID: Int?) -> String {
        guard let branch = orderedBranches.first(where: { $0.id == branchID }) else { return "分支" }
        return branch.originID == nil ? "主线" : branch.name
    }

    private func branch(for branchID: Int?) -> PromptBranch? {
        orderedBranches.first { $0.id == branchID }
    }

    private func group(for revision: Revision) -> FoldGroup? {
        foldGroups.first { group in
            guard group.branchID == revision.branchID,
                  let first = revisions.first(where: { $0.id == group.firstID }),
                  let last = revisions.first(where: { $0.id == group.lastID }) else { return false }
            return first.number <= revision.number && revision.number <= last.number
        }
    }

    /// 从旧到新、从上到下排成一行一个提交。折叠组只保留最早的那个节点，
    /// 其余成员的连线会沿 parentID 走到这个代表节点上。
    private func layout(width: CGFloat) -> [GraphItem] {
        let ordered = revisions.sorted { a, b in
            if a.number != b.number { return a.number < b.number }
            return a.id < b.id
        }
        let laneBranches = orderedBranches.filter { branch in
            revisions.contains { $0.branchID == branch.id }
        }
        let effectiveBranches = laneBranches.isEmpty ? orderedBranches : laneBranches
        let branchCount = max(effectiveBranches.count, 1)
        // 主线贴左；右侧给每条分支和版本号留出空间。
        let startX = sideInset
        let versionLabelWidth: CGFloat = 22
        let gap: CGFloat
        if branchCount == 1 {
            gap = 0
        } else {
            let available = max(1, width - startX - versionLabelWidth - 10)
            gap = min(56, max(12, available / CGFloat(branchCount - 1)))
        }
        let showsVersionLabel = branchCount == 1 || gap >= 34

        var result: [GraphItem] = []
        var row = 0
        for revision in ordered {
            if let group = group(for: revision), !expandedGroups.contains(group.id), revision.id != group.firstID {
                continue
            }
            let lane = effectiveBranches.firstIndex(where: { $0.id == revision.branchID }) ?? 0
            let isRepresentative = group(for: revision).map { $0.firstID == revision.id } ?? false
            let itemGroup = isRepresentative ? group(for: revision) : nil
            result.append(GraphItem(
                revision: revision,
                group: itemGroup,
                inExpandedGroup: group(for: revision).map { expandedGroups.contains($0.id) } ?? false,
                x: startX + CGFloat(lane) * gap,
                y: topInset + CGFloat(row) * rowHeight,
                showsVersionLabel: showsVersionLabel
            ))
            row += 1
        }
        return result
    }

    var body: some View {
        GeometryReader { geometry in
            let graphItems = layout(width: geometry.size.width)
            let contentHeight = max(geometry.size.height, (graphItems.last?.y ?? topInset) + topInset + 20)
            ScrollView(.vertical, showsIndicators: false) {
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
                                dragStart = nil
                                dragCurrent = nil
                            })
                    Canvas { context, _ in drawConnections(in: &context, items: graphItems) }
                        .allowsHitTesting(false)
                    ForEach(graphItems) { item in
                        nodeView(item)
                    }
                    ForEach(graphItems) { item in
                        if item.showsVersionLabel {
                            versionLabel(item)
                        }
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
                .frame(width: geometry.size.width, height: contentHeight, alignment: .topLeading)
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
            if let item = visible[id] { return item }
            parentID = revisions.first(where: { $0.id == id })?.parentID
        }
        return nil
    }

    private func drawConnections(in context: inout GraphicsContext, items: [GraphItem]) {
        let visible = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        for item in items {
            guard let parent = visibleParent(of: item.revision, in: visible) else { continue }
            let dashed = item.revision.archived || parent.revision.archived
            let branchColor = color(for: item.revision.branchID)
            var path = Path()
            if abs(item.x - parent.x) < 0.5 {
                path.move(to: CGPoint(x: item.x, y: item.y))
                path.addLine(to: CGPoint(x: parent.x, y: parent.y))
            } else {
                // 分支线先在自己的轨道上走到分叉点附近，再弯进父节点所在轨道，
                // 避免从子节点处提前并线、穿过中间版本。
                let bendY = parent.y + rowHeight * 0.5
                path.move(to: CGPoint(x: item.x, y: item.y))
                path.addLine(to: CGPoint(x: item.x, y: bendY))
                path.addQuadCurve(to: CGPoint(x: parent.x, y: bendY - 8),
                                  control: CGPoint(x: parent.x, y: bendY))
                path.addLine(to: CGPoint(x: parent.x, y: parent.y))
            }
            context.stroke(
                path,
                with: .color(dashed ? .gray.opacity(0.55) : branchColor.opacity(0.8)),
                style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: dashed ? [3, 3] : [])
            )
        }
    }

    private func nodeView(_ item: GraphItem) -> some View {
        let revision = item.revision
        let selected = revision.id == selectedID
        let isBase = revision.id == baseID
        let isGroup = item.group != nil || item.inExpandedGroup
        let branchColor = color(for: revision.branchID)
        let fill: Color = selected ? .orange : (revision.archived ? .gray : (isGroup ? branchColor.opacity(0.55) : branchColor))
        let diameter: CGFloat = selected ? 17 : (isGroup ? 15 : nodeSize)

        return Button {
            selectedFoldIDs.removeAll()
            if let group = item.group {
                if expandedGroups.contains(group.id) {
                    expandedGroups.remove(group.id)
                } else {
                    expandedGroups.insert(group.id)
                }
            } else {
                onSelect(revision)
            }
        } label: {
            ZStack {
                Circle().fill(Color.white.opacity(0.001))
                    .frame(width: hitSize, height: hitSize)
                if isBase && !selected {
                    Circle().stroke(branchColor.opacity(0.9), lineWidth: 1.5)
                        .frame(width: 20, height: 20)
                }
                if selectedFoldIDs.contains(revision.id) && !selected {
                    Circle().stroke(Color.white.opacity(0.9), lineWidth: 2.5)
                        .frame(width: 22, height: 22)
                }
                Circle().fill(fill)
                    .frame(width: diameter, height: diameter)
                if isGroup {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.system(size: 7))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: hitSize, height: hitSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .accessibilityLabel(accessibilityText(for: item))
        .onHover { hovering in
            if hovering {
                hoveredID = revision.id
            } else {
                endHover(for: revision.id)
            }
        }
        .popover(isPresented: Binding(
            get: { hoveredID == revision.id },
            set: { if !$0 { hoveredID = nil; hoveringCardID = nil } }
        ), arrowEdge: .trailing) {
            detailCard(item)
                .padding(14)
                .frame(width: 280, alignment: .leading)
                .onHover { hovering in
                    hoveringCardID = hovering ? revision.id : nil
                    if !hovering { endHover(for: revision.id) }
                }
        }
        .contextMenu { nodeMenu(item) }
        .position(x: item.x, y: item.y)
    }

    private func versionLabel(_ item: GraphItem) -> some View {
        Text("#\(item.revision.number)")
            .font(.system(size: 9, weight: .medium, design: .rounded))
            .foregroundStyle(item.revision.id == selectedID ? Color.orange : .secondary)
            .frame(width: 22, alignment: .leading)
            .position(x: item.x + 21, y: item.y)
            .allowsHitTesting(false)
    }

    private func accessibilityText(for item: GraphItem) -> String {
        let revision = item.revision
        let summary = revision.summary.isEmpty ? "无备注" : revision.summary
        let time = revision.createdAt.formatted(date: .abbreviated, time: .shortened)
        let group = item.group.map { "，折叠 \($0.count) 个版本" } ?? ""
        return "#\(revision.number)，\(branchName(for: revision.branchID))，\(summary)，\(time)\(group)"
    }

    @ViewBuilder
    private func detailCard(_ item: GraphItem) -> some View {
        if let group = item.group, !item.inExpandedGroup {
            groupCard(group)
        } else {
            revisionCard(item.revision)
        }
    }

    private func revisionCard(_ revision: Revision) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(revision.summary.isEmpty ? "无备注" : revision.summary)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(4)
                .textSelection(.enabled)

            HStack(spacing: 4) {
                Text(revision.createdAt, format: .dateTime.year().month().day().hour().minute())
                Text("· #\(revision.number)")
                Text("· \(branchName(for: revision.branchID))")
                    .foregroundStyle(color(for: revision.branchID))
                if revision.id == baseID {
                    Text("· 当前")
                        .foregroundStyle(.orange)
                }
                if revision.archived {
                    Text("· 灰色")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)

            Divider()

            Text("简介")
                .font(.caption2)
                .foregroundStyle(.secondary)
            if revision.details.isEmpty {
                Text("暂无简介")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else {
                Text(revision.details)
                    .font(.caption)
                    .textSelection(.enabled)
            }

            if !revision.versionName.isEmpty {
                Text("版本名：\(revision.versionName)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    private func groupCard(_ group: FoldGroup) -> some View {
        let members = groupMembers(group)
        return VStack(alignment: .leading, spacing: 8) {
            Text("折叠了 \(group.count) 个版本")
                .font(.system(size: 15, weight: .semibold))
            if let first = members.first, let last = members.last {
                Text("\(first.createdAt.formatted(date: .abbreviated, time: .shortened)) — \(last.createdAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(members) { node in
                        VStack(alignment: .leading, spacing: 3) {
                            Text("#\(node.number)  \(node.summary.isEmpty ? "无备注" : node.summary)")
                                .font(.caption)
                                .fontWeight(.semibold)
                            if !node.details.isEmpty {
                                Text(node.details)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 260)
        }
    }

    private func groupMembers(_ group: FoldGroup) -> [Revision] {
        revisions
            .filter { $0.branchID == group.branchID && $0.number >= number(of: group.firstID) && $0.number <= number(of: group.lastID) }
            .sorted { $0.number < $1.number }
    }

    private func endHover(for id: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            if hoveredID == id && hoveringCardID != id { hoveredID = nil }
        }
    }

    @ViewBuilder
    private func nodeMenu(_ item: GraphItem) -> some View {
        let node = item.revision
        if let group = item.group {
            Button(expandedGroups.contains(group.id) ? "收起版本组" : "展开版本组") {
                if expandedGroups.contains(group.id) {
                    expandedGroups.remove(group.id)
                } else {
                    expandedGroups.insert(group.id)
                }
            }
            Button("解除折叠") { onUnfold(group) }
            Button("预览此版本") { onSelect(groupMembers(group).first ?? node) }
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
        if let branch = branch(for: node.branchID) {
            Divider()
            Button("切换到此分支") { onSwitchBranch(branch) }
            Button("重命名分支") { onRenameBranch(branch) }
        }
    }

    private func number(of id: Int) -> Int {
        revisions.first(where: { $0.id == id })?.number ?? 0
    }
}