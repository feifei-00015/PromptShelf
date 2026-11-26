import SwiftUI

struct HistoryPane: View {
    @ObservedObject var model: LibraryViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Button { model.checkoutMainLine() } label: { Image(systemName: "arrow.down.to.line") }
                    .disabled(model.selectedPrompt == nil || model.store.branches.first(where: { $0.originID == nil })?.tipID == nil)
                    .help("回到主线最新版本")
                    .accessibilityLabel("回到主线最新版本")
                Button { model.foldSelectedNodes() } label: { Image(systemName: "square.stack.3d.up") }
                    .disabled(model.foldReason != nil)
                    .help(model.foldReason ?? "折叠所选节点")
                    .accessibilityLabel("折叠所选节点")
                Button {} label: { Image(systemName: "arrow.up.right.square") }
                    .disabled(true)
                    .help("分离为新提示词 · 即将支持")
                    .accessibilityLabel("分离为新提示词，即将支持")
                Spacer()
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14).frame(height: 54)
            Divider()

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
                        model.branchName = $0.name
                        model.sheet = .renameBranch
                    },
                    onArchive: { model.archive($0) },
                    onUnarchive: { model.unarchive($0) },
                    onUnfold: { model.unfold($0) }
                )
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }
}