import SwiftUI

struct HistoryPane: View {
    @ObservedObject var session: EditorSession
    @Environment(\.appAccent) private var accent

    var body: some View {
        VStack(spacing: 0) {
            if session.selectedPrompt?.deletedAt == nil, session.selectedFoldIDs.count >= 2 {
                selectionBar
            }

            if let prompt = session.selectedPrompt {
                if prompt.deletedAt != nil {
                    ContentUnavailableView("提示词在垃圾桶中", systemImage: "trash",
                                           description: Text("恢复提示词后可以继续查看版本树。"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if session.revisions.isEmpty {
                    ContentUnavailableView("还没有版本", systemImage: "arrow.triangle.branch",
                                           description: Text("首次提交后会在这里显示版本树。"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VersionGraphView(
                        revisions: session.revisions,
                        branches: session.branches,
                        foldGroups: session.foldGroups,
                        baseID: session.selectedPrompt?.baseID,
                        draftNodeID: session.draftNodeID,
                        selectedID: session.revisionID,
                        mergeHighlightID: session.mergeHighlightID,
                        expandedGroups: $session.expandedGroups,
                        selectedFoldIDs: $session.selectedFoldIDs,
                        onSelect: { session.chooseRevision($0) },
                        onRenameRevision: { session.showRenameRevision($0) },
                        onNewBranch: { session.showNewBranch(from: $0.id) },
                        onMerge: { session.showMerge(from: $0) },
                        onLock: { session.lock($0) },
                        onUnlock: { session.unlock($0) },
                        onArchive: { session.archive($0) },
                        onUnarchive: { session.unarchive($0) },
                        onPurgeArchived: { session.requestPurgeArchived($0) },
                        onDiscardPending: { session.requestDiscardPending($0) },
                        onFoldSelection: { session.foldSelectedNodes() },
                        onUnfold: { session.unfold($0) }
                    )
                }
            } else {
                ContentUnavailableView("提示词已不存在", systemImage: "doc.text",
                                       description: Text("这个窗格对应的提示词已被删除。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .confirmationDialog("彻底删除这个灰色节点？", isPresented: Binding(
            get: { session.confirmPurgeRevisionID != nil },
            set: { if !$0 { session.confirmPurgeRevisionID = nil } })) {
            Button("彻底删除", role: .destructive) {
                if let id = session.confirmPurgeRevisionID { session.purgeArchivedRevision(id) }
            }
            Button("取消", role: .cancel) { session.confirmPurgeRevisionID = nil }
        } message: {
            Text("子版本和分支起点会接回父节点，删除后无法恢复。")
        }
        .confirmationDialog("放弃这个暂存节点？", isPresented: Binding(
            get: { session.confirmDiscardPendingID != nil },
            set: { if !$0 { session.confirmDiscardPendingID = nil } })) {
            Button("放弃暂存", role: .destructive) {
                if let id = session.confirmDiscardPendingID { session.discardPending(id) }
            }
            Button("取消", role: .cancel) { session.confirmDiscardPendingID = nil }
        } message: {
            Text("这个虚节点和它暂存的内容会被删除，只属于它的空分支也会一起移除。")
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 8) {
            Text("已选 \(session.selectedFoldIDs.count) 个版本")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if session.foldReason == nil {
                Button("折叠节点") {
                    session.foldSelectedNodes()
                }
                .buttonStyle(.borderless)
                .help("折叠已选的 \(session.selectedFoldIDs.count) 个连续节点")
            } else if session.foldableSelection.count >= 2 {
                Button("折叠中间 \(session.foldableSelection.count) 个节点") {
                    session.foldSelection(session.foldableSelection)
                }
                .buttonStyle(.borderless)
                .help("起点、分叉点、末端和当前版本要保留，只折叠中间连续的版本")
            } else {
                Text(LocalizedStringKey(session.foldReason ?? "所选版本不能折叠"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .help(LocalizedStringKey(session.foldReason ?? ""))
            }
            Button {
                session.selectedFoldIDs.removeAll()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("取消选择")
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(accent.opacity(0.06))
    }
}
