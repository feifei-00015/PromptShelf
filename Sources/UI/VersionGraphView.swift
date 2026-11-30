import AppKit
import SwiftUI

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
/// 分支决定节点的 x 轨道、层级（深度）决定 y；同层级的主线与支线共用一行，不再有横向滚动。
struct VersionGraphView: View {
    @Environment(\.appAccent) private var accent
    let revisions: [Revision]
    let branches: [PromptBranch]
    let foldGroups: [FoldGroup]
    let baseID: Int?
    let selectedID: Int?
    let mergeHighlightID: Int?
    @Binding var expandedGroups: Set<Int>
    @Binding var selectedFoldIDs: Set<Int>
    let onSelect: (Revision) -> Void
    let onRenameRevision: (Revision) -> Void
    let onNewBranch: (Revision) -> Void
    let onMerge: (Revision) -> Void
    let onLock: (Revision) -> Void
    let onUnlock: (Revision) -> Void
    let onArchive: (Revision) -> Void
    let onUnarchive: (Revision) -> Void
    let onPurgeArchived: (Revision) -> Void
    let onDiscardPending: (Revision) -> Void
    let onFoldSelection: () -> Void
    let onUnfold: (FoldGroup) -> Void
    @StateObject private var hoverCard = HoverCardController()
    @State private var hoveredID: Int?
    @State private var hoverCandidateID: Int?
    @State private var hoverWorkItem: DispatchWorkItem?
    @State private var mergePulse = false

    private let rowHeight: CGFloat = 40
    private let topInset: CGFloat = 24
    private let branchHeaderHeight: CGFloat = 28
    private let sideInset: CGFloat = 20
    private let nodeSize: CGFloat = 14
    private let selectionColor = Color(hex: "#E8A23A")

    private var orderedBranches: [PromptBranch] {
        branches.sorted { a, b in
            if a.originID == nil { return true }
            if b.originID == nil { return false }
            return a.id < b.id
        }
    }

    private func color(for branchID: Int?) -> Color {
        guard let branch = orderedBranches.first(where: { $0.id == branchID }) else { return .blue }
        return BranchPalette.branchColor(forBranchID: branch.id, isMain: branch.originID == nil)
    }

    private func displayBranchName(_ branch: PromptBranch) -> String {
        if branch.originID == nil && (branch.name == "main" || branch.name.isEmpty) {
            return AppLocalization.string("主线")
        }
        return branch.name
    }

    private func branchName(for branchID: Int?) -> String {
        guard let branch = orderedBranches.first(where: { $0.id == branchID }) else { return AppLocalization.string("分支") }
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
        let versionLabelWidth: CGFloat = 34
        let gap: CGFloat
        if branchCount == 1 {
            gap = 0
        } else {
            let available = max(1, width - startX - versionLabelWidth - 10)
            gap = min(72, max(12, available / CGFloat(branchCount - 1)))
        }
        return LaneMetrics(branches: branches,
                           startX: startX,
                           gap: gap,
                           showsVersionLabel: branchCount == 1 || gap >= 58)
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
                Text(displayBranchName(branch))
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(color(for: branch.id))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: width, alignment: .leading)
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
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        ZStack(alignment: .topLeading) {
                            Canvas { context, _ in drawConnections(in: &context, items: graphItems) }
                                .allowsHitTesting(false)
                            ForEach(graphItems) { item in
                                nodeView(item).id(item.id)
                            }
                        }
                        .frame(width: geometry.size.width,
                               height: max(contentHeight, geometry.size.height - branchHeaderHeight),
                               alignment: .topLeading)
                    }
                    .onChange(of: selectedID) { _, id in
                        guard let id else { return }
                        DispatchQueue.main.async {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                proxy.scrollTo(id, anchor: .center)
                            }
                        }
                    }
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
        .task(id: mergeHighlightID) {
            guard mergeHighlightID != nil else {
                mergePulse = false
                return
            }
            withAnimation(.spring(response: 0.38, dampingFraction: 0.52)) {
                mergePulse = true
            }
            try? await Task.sleep(for: .milliseconds(950))
            withAnimation(.easeOut(duration: 0.5)) {
                mergePulse = false
            }
        }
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
            let ghost = item.revision.pending
            let dashed = item.revision.archived || parent.revision.archived || ghost
            let branchColor = color(for: item.revision.branchID)
            var path = Path()
            if abs(item.x - parent.x) < 0.5 {
                path.move(to: CGPoint(x: item.x, y: item.y))
                path.addLine(to: CGPoint(x: parent.x, y: parent.y))
            } else {
                // 从分叉节点下缘直接横向出去，再向下接到子节点。
                // 最前面这一小段藏在节点圆点下面，所以视觉上是贴着节点横着分叉。
                let forkY = parent.y + 8
                path.move(to: CGPoint(x: parent.x, y: parent.y))
                path.addLine(to: CGPoint(x: parent.x, y: forkY))
                path.addLine(to: CGPoint(x: item.x, y: forkY))
                path.addLine(to: CGPoint(x: item.x, y: item.y))
            }
            let isMain = branch(for: item.revision.branchID)?.originID == nil
            let lineColor: Color
            if item.revision.archived || parent.revision.archived {
                lineColor = .gray.opacity(0.5)
            } else {
                lineColor = branchColor.opacity(ghost ? 0.4 : 0.55)
            }
            context.stroke(
                path,
                with: .color(lineColor),
                style: StrokeStyle(lineWidth: isMain ? 1.8 : 1.6, lineCap: .round, lineJoin: .miter, dash: dashed ? [3, 3] : [])
            )
        }

        // 合并虚线：从被并入的支线节点连到目标分支上的新节点。
        for item in items {
            guard let sourceID = item.revision.mergedFromID,
                  let source = visible[sourceID] else { continue }
            let sourceColor = source.revision.archived ? Color.gray : color(for: source.revision.branchID)
            let start = CGPoint(x: source.x, y: source.y + 6)
            let end = CGPoint(x: item.x, y: item.y - 6)
            let middleY = (start.y + end.y) / 2
            var path = Path()
            path.move(to: start)
            path.addCurve(to: end,
                          control1: CGPoint(x: start.x, y: middleY),
                          control2: CGPoint(x: end.x, y: middleY))
            context.stroke(
                path,
                with: .color(sourceColor.opacity(0.8)),
                style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round, dash: [4, 3])
            )
        }
    }

    private func nodeView(_ item: GraphItem) -> some View {
        let revision = item.revision
        let selected = revision.id == selectedID
        let hovered = hoveredID == revision.id
        let isGroup = item.group != nil || item.inExpandedGroup
        let branchColor = color(for: revision.branchID)
        let mergedSource = mergeSource(of: revision)
        let mergedColor = mergedSource.map { $0.archived ? Color.gray : color(for: $0.branchID) } ?? branchColor
        let isMerge = mergedSource != nil
        let isPending = revision.pending
        let foldSelected = selectedFoldIDs.contains(revision.id)
        let diameter: CGFloat = selected ? 18 : (isGroup ? 16 : (revision.archived ? 11 : nodeSize))
        let nodeCenterX: CGFloat = 16
        let rowWidth: CGFloat = item.showsVersionLabel ? 60 : 32
        let highlighted = revision.id == mergeHighlightID

        return Button {
            if commandKeyDown {
                toggleFoldSelection(revision.id)
                return
            }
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
                        .fill(accent.opacity(0.12))
                        .frame(width: rowWidth - 4, height: 28)
                        .offset(x: 2)
                }

                if highlighted && mergePulse {
                    Circle()
                        .stroke(mergedColor.opacity(0.55), lineWidth: 2)
                        .frame(width: diameter + 12, height: diameter + 12)
                        .offset(x: nodeCenterX - (diameter + 12) / 2)
                        .blur(radius: 0.4)
                }

                if isPending {
                    pendingNode(color: branchColor, diameter: diameter)
                        .overlay {
                            if selected {
                                Circle().stroke(selectionColor, lineWidth: 2)
                            }
                        }
                        .shadow(color: selected ? selectionColor.opacity(0.35) : .clear, radius: 4)
                        .offset(x: nodeCenterX - diameter / 2)
                } else if selected {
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
                        if isMerge {
                            mergedNode(target: branchColor, source: mergedColor, diameter: diameter)
                                .overlay(Circle().stroke(selectionColor, lineWidth: 2))
                                .shadow(color: selectionColor.opacity(0.35), radius: 4)
                                .offset(x: nodeCenterX - diameter / 2)
                        } else {
                            Circle().fill(selectionColor)
                                .frame(width: diameter, height: diameter)
                                .shadow(color: selectionColor.opacity(0.35), radius: 4)
                                .offset(x: nodeCenterX - diameter / 2)
                        }
                        if revision.locked {
                            lockIcon(diameter: diameter, centerX: nodeCenterX, color: .white)
                        } else if !isMerge {
                            Circle().fill(.white)
                                .frame(width: 4, height: 4)
                                .offset(x: nodeCenterX - 2)
                        }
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
                    if isMerge {
                        mergedNode(target: branchColor, source: mergedColor, diameter: diameter)
                            .offset(x: nodeCenterX - diameter / 2)
                    } else {
                        Circle().fill(branchColor)
                            .frame(width: diameter, height: diameter)
                            .offset(x: nodeCenterX - diameter / 2)
                    }
                    if revision.locked {
                        lockIcon(diameter: diameter, centerX: nodeCenterX, color: .white)
                    }
                }

                if item.showsVersionLabel {
                    Group {
                        if isPending {
                            Text("暂存")
                        } else {
                            Text(verbatim: versionDisplayName(revision))
                        }
                    }
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(selected ? selectionColor
                                     : foldSelected ? accent
                                     : isPending ? branchColor.opacity(0.85)
                                     : revision.archived ? Color.secondary : Color.primary.opacity(0.72))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: 34, alignment: .leading)
                    .offset(x: 24)
                }
            }
            .frame(width: rowWidth, height: rowHeight, alignment: .leading)
            .contentShape(Rectangle())
            .scaleEffect(highlighted && mergePulse ? 1.16 : 1)
            .animation(.spring(response: 0.38, dampingFraction: 0.52), value: mergePulse)
            .animation(.easeOut(duration: 0.12), value: hovered)
            .animation(.easeOut(duration: 0.15), value: selected)
        }
        .buttonStyle(NodePressStyle())
        .contentShape(Rectangle())
        .accessibilityLabel(accessibilityText(for: item))
        .accessibilityHint("按住 Command 点击可多选；多选后可折叠")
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

    private func pendingNode(color: Color, diameter: CGFloat) -> some View {
        ZStack {
            Circle().fill(color.opacity(0.14))
            Circle().strokeBorder(color.opacity(0.8),
                                  style: StrokeStyle(lineWidth: 1.2, dash: [3, 2]))
            Image(systemName: "pencil")
                .font(.system(size: max(6, diameter * 0.42), weight: .bold))
                .foregroundStyle(color)
        }
        .frame(width: diameter, height: diameter)
    }

    private func mergedNode(target: Color, source: Color, diameter: CGFloat) -> some View {
        Circle()
            .fill(LinearGradient(stops: [
                .init(color: target, location: 0),
                .init(color: target, location: 0.5),
                .init(color: source, location: 0.5),
                .init(color: source, location: 1)
            ], startPoint: .leading, endPoint: .trailing))
            .frame(width: diameter, height: diameter)
            .overlay(Circle().strokeBorder(Color.white.opacity(0.4), lineWidth: 0.6))
    }

    private func lockIcon(diameter: CGFloat, centerX: CGFloat, color: Color) -> some View {
        Image(systemName: "lock.fill")
            .font(.system(size: max(6.5, diameter * 0.48), weight: .bold))
            .foregroundStyle(color)
            .frame(width: diameter, height: diameter)
            .offset(x: centerX - diameter / 2)
    }

    private func mergeSource(of revision: Revision) -> Revision? {
        guard let id = revision.mergedFromID else { return nil }
        return revisions.first { $0.id == id }
    }

    private func versionDisplayName(_ revision: Revision) -> String {
        let name = revision.versionName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "v\(revision.number)" : name
    }

    private var commandKeyDown: Bool {
        NSApp.currentEvent?.modifierFlags.contains(.command) == true
            || NSEvent.modifierFlags.contains(.command)
    }

    private func toggleFoldSelection(_ id: Int) {
        hoverWorkItem?.cancel()
        hoverCandidateID = nil
        hoveredID = nil
        hoverCard.hide()
        if selectedFoldIDs.contains(id) {
            selectedFoldIDs.remove(id)
        } else {
            selectedFoldIDs.insert(id)
        }
    }

    private func accessibilityText(for item: GraphItem) -> String {
        let revision = item.revision
        let summary = revision.summary.isEmpty
            ? AppLocalization.string("无备注") : revision.summary
        let time = revision.createdAt.formatted(date: .abbreviated, time: .shortened)
        let group = item.group.map {
            AppLocalization.format("，折叠 %lld 个版本", $0.count)
        } ?? ""
        let locked = revision.locked ? AppLocalization.string("，已上锁") : ""
        let pending = revision.pending ? AppLocalization.string("，暂存节点") : ""
        let merge = mergeSource(of: revision).map {
            AppLocalization.format("，并入自%@的v%lld",
                                   branchName(for: $0.branchID), $0.number)
        } ?? ""
        return AppLocalization.format(
            "v%lld，%@，%@，%@%@%@%@%@",
            revision.number, branchName(for: revision.branchID), summary,
            time, group, locked, pending, merge)
    }

    @ViewBuilder
    private func detailCard(_ item: GraphItem) -> some View {
        if let group = item.group, !item.inExpandedGroup {
            groupCard(group)
        } else {
            revisionCard(item.revision, showsVersionMeta: !item.showsVersionLabel)
        }
    }

    private func revisionCard(_ revision: Revision, showsVersionMeta: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if revision.summary.isEmpty {
                    Text("无备注")
                } else {
                    Text(verbatim: revision.summary)
                }
            }
            .font(.system(size: 15, weight: .semibold))
            .lineLimit(4)
            .textSelection(.enabled)

            if showsVersionMeta {
                let numberLabel = "v\(revision.number)"
                let name = revision.versionName.trimmingCharacters(in: .whitespacesAndNewlines)
                let versionLabel = (name.isEmpty || name.caseInsensitiveCompare(numberLabel) == .orderedSame)
                    ? numberLabel : "\(numberLabel) · \(name)"
                Text(versionLabel)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            HStack(spacing: 4) {
                Text(revision.createdAt, format: .dateTime.year().month().day().hour().minute())
                Text("· \(branchName(for: revision.branchID))")
                    .foregroundStyle(color(for: revision.branchID))
                if revision.id == baseID {
                    Text("· 当前")
                        .foregroundStyle(.orange)
                }
                if revision.archived {
                    Text("· 灰色")
                }
                if revision.locked {
                    Text("· 已上锁")
                        .foregroundStyle(.orange)
                }
                if revision.pending {
                    Text("· 暂存")
                        .foregroundStyle(.blue)
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)

            if let source = mergeSource(of: revision) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.triangle.merge")
                    Text("并入自 \(branchName(for: source.branchID)) · \(versionDisplayName(source))")
                }
                .font(.caption2)
                .foregroundStyle(color(for: source.branchID))
                .lineLimit(2)
            }

            if revision.pending {
                Label("虚节点 · 提交后才会变为正式节点", systemImage: "circle.dashed")
                    .font(.caption2)
                    .foregroundStyle(.blue)
            }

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
                        let memberName = node.versionName.trimmingCharacters(in: .whitespacesAndNewlines)
                        Group {
                            if memberName.isEmpty && node.summary.isEmpty {
                                Text("无备注")
                            } else if memberName.isEmpty {
                                Text(verbatim: node.summary)
                            } else if node.summary.isEmpty {
                                Text(verbatim: memberName)
                            } else {
                                Text(verbatim: "\(memberName)  \(node.summary)")
                            }
                        }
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
        if selectedFoldIDs.count >= 2, selectedFoldIDs.contains(node.id),
           item.group == nil, !node.pending {
            Button("折叠所选 \(selectedFoldIDs.count) 个节点") { onFoldSelection() }
            Divider()
        }
        if node.pending {
            Button("放弃暂存", role: .destructive) { onDiscardPending(node) }
        } else if let group = item.group {
            Button(expandedGroups.contains(group.id) ? LocalizedStringKey("收起版本组") : LocalizedStringKey("展开版本组")) {
                if expandedGroups.contains(group.id) {
                    expandedGroups.remove(group.id)
                } else {
                    expandedGroups.insert(group.id)
                }
            }
            Button("解除折叠") { onUnfold(group) }
        } else if node.archived {
            Button("恢复灰色节点") { onUnarchive(node) }
            Divider()
            Button("彻底删除", role: .destructive) { onPurgeArchived(node) }
        } else if node.locked {
            Button("解锁节点") { onUnlock(node) }
        } else {
            Button("重命名节点版本") { onRenameRevision(node) }
            Button("变为灰色节点") { onArchive(node) }
                .help("移到灰色节点，之后可从灰色节点彻底删除")
            Divider()
            Button("新建分支") { onNewBranch(node) }
            Button("合并分支") { onMerge(node) }
            Divider()
            Button("节点上锁") { onLock(node) }
        }
    }

    private func number(of id: Int) -> Int {
        revisions.first(where: { $0.id == id })?.number ?? 0
    }
}