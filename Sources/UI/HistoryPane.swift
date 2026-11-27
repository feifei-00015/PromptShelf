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