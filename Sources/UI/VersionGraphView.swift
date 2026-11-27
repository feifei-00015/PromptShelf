import AppKit
import SwiftUI

private func treeColor(_ hex: String) -> Color {
    let value = Int(hex.dropFirst(), radix: 16) ?? 0xE8A23A
    return Color(red: Double((value >> 16) & 255) / 255,
                 green: Double((value >> 8) & 255) / 255,
                 blue: Double(value & 255) / 255)
}

private struct NodePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.965 : 1)
            .opacity(configuration.isPressed ? 0.88 : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

private struct GraphItem: Identifiable {
    let revision: Revision
    let group: FoldGroup?
    let inExpandedGroup: Bool
    let x: CGFloat
    let y: CGFloat
    let showsVersionLabel: Bool
    var id: Int { revision.id }
}

private struct LaneMetrics {
    let branches: [PromptBranch]
    let startX: CGFloat
    let gap: CGFloat
    let showsVersionLabel: Bool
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
    @StateObject private var hoverCard = HoverCardController()
    @State private var hoveredID: Int?
    @State private var hoverCandidateID: Int?
    @State private var hoverWorkItem: DispatchWorkItem?
    @State private var dragStart: CGPoint?
    @State private var dragCurrent: CGPoint?

    private let rowHeight: CGFloat = 40
    private let topInset: CGFloat = 24
    private let branchHeaderHeight: CGFloat = 28
    private let sideInset: CGFloat = 20
    private let nodeSize: CGFloat = 14
    private let selectionColor = treeColor("#E8A23A")
    private let laneColors: [Color] = [
        treeColor("#5DADE2"), treeColor("#66BB88"), treeColor("#BF85D5"),
        treeColor("#E8A23A"), treeColor("#E87686"), treeColor("#4DB6AC"),
        treeColor("#9575CD"), treeColor("#FFB74D")
    ]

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

    private func displayBranchName(_ branch: PromptBranch) -> String {
        if branch.originID == nil && (branch.name == "main" || branch.name.isEmpty) {
            return "主线"
        }
        return branch.name
    }

    private func branchName(for branchID: Int?) -> String {
        guard let branch = orderedBranches.first(where: { $0.id == branchID }) else { return "分支" }
        return displayBranchName(branch)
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

    private func laneMetrics(width: CGFloat) -> LaneMetrics {
        let laneBranches = orderedBranches.filter { branch in
            revisions.contains { $0.branchID == branch.id }
        }
        let branches = laneBranches.isEmpty ? orderedBranches : laneBranches
        let branchCount = max(branches.count, 1)
        let startX = sideInset
        let versionLabelWidth: CGFloat = 24
        let gap: CGFloat
        if branchCount == 1 {
            gap = 0
        } else {
            let available = max(1, width - startX - versionLabelWidth - 10)
            gap = min(56, max(12, available / CGFloat(branchCount - 1)))
        }
        return LaneMetrics(branches: branches,
                           startX: startX,
                           gap: gap,
                           showsVersionLabel: branchCount == 1 || gap >= 34)
    }

    private func depth(of revision: Revision, cache: inout [Int: Int]) -> Int {
        if let value = cache[revision.id] { return value }
        guard let parentID = revision.parentID,
              let parent = revisions.first(where: { $0.id == parentID }) else {
            cache[revision.id] = 0
            return 0
        }
        let value = depth(of: parent, cache: &cache) + 1
        cache[revision.id] = value
        return value
    }

    /// 同一层级的主线和支线放在同一行，圆圈横向对齐；
    /// 折叠组只保留最早的那个节点，其余成员的连线会沿 parentID 走到代表节点。
    private func layout(width: CGFloat, metrics: LaneMetrics) -> [GraphItem] {
        let ordered = revisions.sorted { a, b in
            if a.number != b.number { return a.number < b.number }
            return a.id < b.id
        }
        var depths: [Int: Int] = [:]
        for revision in revisions {
            _ = depth(of: revision, cache: &depths)
        }

        var result: [GraphItem] = []
        for revision in ordered {
            if let group = group(for: revision), !expandedGroups.contains(group.id), revision.id != group.firstID {
                continue
            }
            let lane = metrics.branches.firstIndex(where: { $0.id == revision.branchID }) ?? 0
            let isRepresentative = group(for: revision).map { $0.firstID == revision.id } ?? false
            let itemGroup = isRepresentative ? group(for: revision) : nil
            result.append(GraphItem(
                revision: revision,
                group: itemGroup,
                inExpandedGroup: group(for: revision).map { expandedGroups.contains($0.id) } ?? false,
                x: metrics.startX + CGFloat(lane) * metrics.gap,
                y: topInset + CGFloat(depths[revision.id] ?? 0) * rowHeight,
                showsVersionLabel: metrics.showsVersionLabel
            ))
        }
        return result
    }

    private func branchHeader(metrics: LaneMetrics) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(metrics.branches.enumerated()), id: \.element.id) { index, branch in
                let laneX = metrics.startX + CGFloat(index) * metrics.gap
                let width = max(28, metrics.gap - 8)
                Button {
                    onRenameBranch(branch)
                } label: {
                    Text(displayBranchName(branch))
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(color(for: branch.id))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(width: width, alignment: .leading)
                }
                .buttonStyle(.plain)
                .help("点击重命名「\(branch.name)」")
                .position(x: laneX - 8 + width / 2, y: branchHeaderHeight / 2)
            }
        }
        .frame(height: branchHeaderHeight)
        .overlay(alignment: .bottom) { Divider().opacity(0.5) }
    }

    var body: some View {
        GeometryReader { geometry in
            let metrics = laneMetrics(width: geometry.size.width)
            let graphItems = layout(width: geometry.size.width, metrics: metrics)
            let contentHeight = (graphItems.map(\.y).max() ?? topInset) + topInset + 20
            VStack(spacing: 0) {
                branchHeader(metrics: metrics)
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
                        if let dragStart, let dragCurrent {
                            let rect = selectionRect(from: dragStart, to: dragCurrent)
                            Rectangle().fill(Color.accentColor.opacity(0.12))
                                .overlay(Rectangle().stroke(Color.accentColor.opacity(0.65)))
                                .frame(width: rect.width, height: rect.height)
                                .position(x: rect.midX, y: rect.midY)
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(width: geometry.size.width,
                           height: max(contentHeight, geometry.size.height - branchHeaderHeight),
                           alignment: .topLeading)
                }
            }
        }
        .onDisappear {
            hoverCard.hide()
            hoverWorkItem?.cancel()
        }
        .onChange(of: revisions.map(\.id)) { _, _ in
            hoverCard.hide()
            hoveredID = nil
            hoverCandidateID = nil
            hoverWorkItem?.cancel()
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
                // 全部用水平/垂直直线：分支先在自己的轨道向上走，
                // 到分叉点附近横移到父节点轨道，再接到父节点。
                let bendY = parent.y + rowHeight * 0.5
                path.move(to: CGPoint(x: item.x, y: item.y))
                path.addLine(to: CGPoint(x: item.x, y: bendY))
                path.addLine(to: CGPoint(x: parent.x, y: bendY))
                path.addLine(to: CGPoint(x: parent.x, y: parent.y))
            }
            let isMain = branch(for: item.revision.branchID)?.originID == nil
            context.stroke(
                path,
                with: .color(dashed ? .gray.opacity(0.5) : branchColor.opacity(dashed ? 0.5 : 0.55)),
                style: StrokeStyle(lineWidth: isMain ? 1.8 : 1.6, lineCap: .round, lineJoin: .miter, dash: dashed ? [3, 3] : [])
            )
        }
    }

    private func nodeView(_ item: GraphItem) -> some View {
        let revision = item.revision
        let selected = revision.id == selectedID
        let hovered = hoveredID == revision.id
        let isBase = revision.id == baseID
        let isGroup = item.group != nil || item.inExpandedGroup
        let branchColor = color(for: revision.branchID)
        let foldSelected = selectedFoldIDs.contains(revision.id)
        let diameter: CGFloat = selected ? 18 : (isGroup ? 16 : (revision.archived ? 11 : nodeSize))
        let nodeCenterX: CGFloat = 16
        let rowWidth: CGFloat = item.showsVersionLabel ? 48 : 32

        return Button {
            hoverWorkItem?.cancel()
            hoverCandidateID = nil
            hoveredID = nil
            hoverCard.hide()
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
            ZStack(alignment: .leading) {
                if selected {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(selectionColor.opacity(0.13))
                        .frame(width: rowWidth - 4, height: 28)
                        .offset(x: 2)
                } else if hovered {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                        .frame(width: rowWidth - 4, height: 28)
                        .offset(x: 2)
                } else if foldSelected {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.accentColor.opacity(0.12))
                        .frame(width: rowWidth - 4, height: 28)
                        .offset(x: 2)
                } else if isBase {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(branchColor.opacity(0.05))
                        .frame(width: rowWidth - 4, height: 28)
                        .offset(x: 2)
                }

                if selected {
                    if isGroup {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(selectionColor)
                            .frame(width: 18, height: 18)
                            .shadow(color: selectionColor.opacity(0.35), radius: 4)
                            .offset(x: nodeCenterX - 9)
                        Image(systemName: "square.stack.3d.up.fill")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 18, height: 18)
                            .offset(x: nodeCenterX - 9)
                    } else {
                        Circle().fill(selectionColor)
                            .frame(width: diameter, height: diameter)
                            .shadow(color: selectionColor.opacity(0.35), radius: 4)
                            .offset(x: nodeCenterX - diameter / 2)
                        Circle().fill(.white)
                            .frame(width: 4, height: 4)
                            .offset(x: nodeCenterX - 2)
                    }
                } else if revision.archived {
                    Circle().fill(Color.secondary.opacity(0.45))
                        .frame(width: diameter, height: diameter)
                        .offset(x: nodeCenterX - diameter / 2)
                } else if isGroup {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(branchColor)
                        .frame(width: 16, height: 16)
                        .offset(x: nodeCenterX - 8)
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 16, height: 16)
                        .offset(x: nodeCenterX - 8)
                } else {
                    Circle().fill(branchColor)
                        .frame(width: diameter, height: diameter)
                        .offset(x: nodeCenterX - diameter / 2)
                    if isBase {
                        Circle().fill(.white)
                            .frame(width: 3, height: 3)
                            .offset(x: nodeCenterX - 1.5)
                    }
                }

                if item.showsVersionLabel {
                    Text("v\(revision.number)")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(selected ? selectionColor
                                         : revision.archived ? Color.secondary : Color.primary.opacity(0.72))
                        .frame(width: 24, alignment: .leading)
                        .offset(x: 24)
                }
            }
            .frame(width: rowWidth, height: rowHeight, alignment: .leading)
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.12), value: hovered)
            .animation(.easeOut(duration: 0.15), value: selected)
        }
        .buttonStyle(NodePressStyle())
        .contentShape(Rectangle())
        .accessibilityLabel(accessibilityText(for: item))
        .onHover { hovering in
            if hovering {
                scheduleHover(for: item)
            } else {
                endHover(for: revision.id)
            }
        }
        .contextMenu { nodeMenu(item) }
        .position(x: item.x - nodeCenterX + rowWidth / 2, y: item.y)
    }

    private func accessibilityText(for item: GraphItem) -> String {
        let revision = item.revision
        let summary = revision.summary.isEmpty ? "无备注" : revision.summary
        let time = revision.createdAt.formatted(date: .abbreviated, time: .shortened)
        let group = item.group.map { "，折叠 \($0.count) 个版本" } ?? ""
        return "v\(revision.number)，\(branchName(for: revision.branchID))，\(summary)，\(time)\(group)"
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
                Text("· v\(revision.number)")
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
            VStack(alignment: .leading, spacing: 10) {
                ForEach(members) { node in
                    VStack(alignment: .leading, spacing: 3) {
                        Text("v\(node.number)  \(node.summary.isEmpty ? "无备注" : node.summary)")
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
    }

    private func groupMembers(_ group: FoldGroup) -> [Revision] {
        revisions
            .filter { $0.branchID == group.branchID && $0.number >= number(of: group.firstID) && $0.number <= number(of: group.lastID) }
            .sorted { $0.number < $1.number }
    }

    /// 悬停片刻再弹卡片。立刻弹窗会在鼠标掠过时频繁创建 NSPopover，
    /// 既闪烁，也会让点击像是被一层窗口挡了一下。
    private func scheduleHover(for item: GraphItem) {
        hoverWorkItem?.cancel()
        hoverCandidateID = item.id
        let work = DispatchWorkItem {
            guard hoverCandidateID == item.id else { return }
            hoveredID = item.id
            hoverCard.show(cardView(item), near: NSEvent.mouseLocation)
        }
        hoverWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    private func endHover(for id: Int) {
        hoverWorkItem?.cancel()
        if hoverCandidateID == id { hoverCandidateID = nil }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            if hoveredID == id && hoverCandidateID != id {
                hoveredID = nil
                hoverCard.hide()
            }
        }
    }

    private func cardView(_ item: GraphItem) -> AnyView {
        AnyView(
            detailCard(item)
                .padding(14)
                .frame(width: 248, alignment: .leading)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                )
        )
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