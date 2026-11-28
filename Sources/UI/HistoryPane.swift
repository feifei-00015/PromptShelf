import SwiftUI

struct HistoryPane: View {
    @ObservedObject var model: LibraryViewModel

    var body: some View {
        VStack(spacing: 0) {
            if model.selectedFoldIDs.count >= 2 {
                selectionBar
            }

            if model.selectedPrompt == nil || model.selectedPrompt?.deletedAt != nil {
                Spacer()
            } else if model.store.revisions.isEmpty {
                Text("首次提交后显示版本树")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(12)
            } else {
                VersionGraphView(
                    revisions: model.store.revisions,
                    branches: model.store.branches,
                    foldGroups: model.store.foldGroups,
                    baseID: model.selectedPrompt?.baseID,
                    selectedID: model.revisionID,
                    expandedGroups: $model.expandedGroups,
                    selectedFoldIDs: $model.selectedFoldIDs,
                    onSelect: { model.chooseRevision($0) },
                    onCheckout: { model.requestRoute(.revision($0.id)) },
                    onNewBranch: { model.showNewBranch(from: $0.id) },
                    onSwitchBranch: { model.requestRoute(.branch($0.id)) },
                    onRenameBranch: {
                        model.renamedBranchID = $0.id
                        model.branchName = ($0.originID == nil && $0.name == "main") ? "主线" : $0.name
                        model.sheet = .renameBranch
                    },
                    onArchive: { model.archive($0) },
                    onUnarchive: { model.unarchive($0) },
                    onPurgeArchived: { model.requestPurgeArchived($0) },
                    onUnfold: { model.unfold($0) }
                )
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var selectionBar: some View {
        HStack(spacing: 8) {
            Text("已选 \(model.selectedFoldIDs.count) 个版本")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if model.foldReason == nil {
                Button("折叠这 \(model.selectedFoldIDs.count) 个") {
                    model.foldSelectedNodes()
                }
                .buttonStyle(.borderless)
            } else if model.foldableSelection.count >= 2 {
                Button("折叠中间 \(model.foldableSelection.count) 个") {
                    model.foldSelection(model.foldableSelection)
                }
                .buttonStyle(.borderless)
                .help("起点、分叉点、末端和当前版本要保留，只折叠中间连续的版本")
            } else {
                Text(model.foldReason ?? "所选版本不能折叠")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .help(model.foldReason ?? "")
            }
            Button {
                model.selectedFoldIDs.removeAll()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("取消选择")
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(Color.accentColor.opacity(0.06))
    }
}