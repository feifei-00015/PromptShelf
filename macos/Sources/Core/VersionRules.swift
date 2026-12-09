import Foundation

/// 判断版本操作资格所需的只读快照。不依赖数据库与界面，可直接构造测试数据。
struct VersionGraph {
    let promptID: Int
    let baseID: Int?
    let revisions: [Revision]
    let branches: [PromptBranch]
    let foldGroups: [FoldGroup]
}

/// 版本树的纯规则：只读判断，返回 `nil` 表示允许，否则返回可直接展示给用户的原因。
enum VersionRules {
    static func foldEligibility(in graph: VersionGraph, ids: [Int]) -> String? {
        guard ids.count >= 2 else { return "至少框选两个连续版本" }
        guard Set(ids).count == ids.count else { return "不能重复选择版本" }
        let selected = ids.compactMap { id in graph.revisions.first { $0.id == id } }
        guard selected.count == ids.count, let branchID = selected.first?.branchID,
              selected.allSatisfy({ $0.promptID == graph.promptID && $0.branchID == branchID
                  && !$0.archived && !$0.locked && !$0.pending }) else {
            return "只能折叠同一分支上的正常节点"
        }
        guard !selected.contains(where: { node in
            node.parentID == nil || node.id == graph.baseID ||
            graph.branches.contains(where: { $0.tipID == node.id || $0.originID == node.id })
        }) else {
            return "起点、分叉点、分支末端和工作起点不能折叠"
        }
        let ordered = selected.sorted { $0.number < $1.number }
        for pair in zip(ordered, ordered.dropFirst()) where pair.1.parentID != pair.0.id {
            return "所选版本必须连续"
        }
        let hitsOtherBranchChild = ordered.contains { node in
            graph.revisions.contains { $0.parentID == node.id && $0.branchID != branchID }
        }
        let hitsExistingGroup = graph.foldGroups.contains { group in
            group.branchID == branchID && ordered.contains { node in
                node.number >= number(of: group.firstID, in: graph, default: Int.max) &&
                node.number <= number(of: group.lastID, in: graph, default: Int.min)
            }
        }
        guard !hitsOtherBranchChild, !hitsExistingGroup else {
            return "分叉点或已折叠版本不能再次折叠"
        }
        return nil
    }

    static func archiveEligibility(in graph: VersionGraph, revisionID: Int) -> String? {
        guard let node = graph.revisions.first(where: { $0.id == revisionID && $0.promptID == graph.promptID }) else {
            return "版本不存在"
        }
        guard !node.archived else { return "这个节点已经是灰色节点" }
        guard !node.pending else { return "暂存节点不能变为灰色节点，请先提交或放弃暂存" }
        guard !node.locked else { return "已上锁的节点不能变为灰色节点" }
        // 分叉点也允许变灰：分支和子节点仍然挂在它下面，显示为灰色节点；
        // 彻底删除时会统一把子版本和分支起点接到它的父节点上。
        guard !graph.revisions.contains(where: { $0.parentID == revisionID && $0.pending }) else {
            return "这个节点下面还有未提交的暂存节点"
        }
        return nil
    }

    static func lockEligibility(in graph: VersionGraph, revisionID: Int) -> String? {
        guard let node = graph.revisions.first(where: { $0.id == revisionID && $0.promptID == graph.promptID }) else {
            return "版本不存在"
        }
        guard !node.locked else { return "这个节点已经上锁" }
        guard !node.archived else { return "灰色节点不能上锁" }
        guard !node.pending else { return "暂存节点不能上锁，请先提交" }
        let hasPendingChild = graph.revisions.contains { $0.parentID == revisionID && $0.pending }
        guard !hasPendingChild else { return "这个节点下面还有未提交的暂存节点" }
        let inFoldGroup = graph.foldGroups.contains { group in
            guard group.branchID == node.branchID,
                  let first = graph.revisions.first(where: { $0.id == group.firstID }),
                  let last = graph.revisions.first(where: { $0.id == group.lastID }) else { return false }
            return first.number <= node.number && node.number <= last.number
        }
        guard !inFoldGroup else { return "请先解除所在折叠组再上锁" }
        return nil
    }

    static func newBranchEligibility(in graph: VersionGraph, revisionID: Int) -> String? {
        guard let node = graph.revisions.first(where: { $0.id == revisionID && $0.promptID == graph.promptID }) else {
            return "版本不存在"
        }
        guard !node.locked else { return "已上锁的节点不能新建分支" }
        guard !node.archived else { return "灰色节点不能新建分支" }
        guard !node.pending else { return "暂存节点不能再次新建分支，请先提交或放弃暂存" }
        return nil
    }

    /// 合并只能发生在线性历史之间：把选中的支线节点复制成目标分支末端的新节点。
    static func mergeEligibility(in graph: VersionGraph, sourceID: Int, targetBranchID: Int) -> String? {
        guard let source = graph.revisions.first(where: { $0.id == sourceID && $0.promptID == graph.promptID }) else {
            return "要合并的版本不存在"
        }
        guard !source.locked else { return "已上锁的节点不能合并" }
        guard !source.archived else { return "灰色节点不能合并" }
        guard !source.pending else { return "暂存节点不能合并，请先提交" }
        guard let target = graph.branches.first(where: { $0.id == targetBranchID && $0.promptID == graph.promptID }) else {
            return "目标分支不存在"
        }
        guard target.id != source.branchID else { return "不能合并到节点所在的分支" }
        guard let tipID = target.tipID,
              let tip = graph.revisions.first(where: { $0.id == tipID }) else {
            return "目标分支还没有可用的版本"
        }
        guard !tip.locked else { return "目标分支末端已上锁，不能继续合并" }
        guard !tip.archived else { return "目标分支末端是灰色节点" }
        guard !tip.pending else { return "目标分支末端还有未提交的暂存节点" }
        return nil
    }

    static func removeEligibility(in graph: VersionGraph, revisionID: Int?) -> String? {
        guard let revisionID, let node = graph.revisions.first(where: { $0.id == revisionID && $0.promptID == graph.promptID }) else {
            return "当前没有正式版本"
        }
        guard !node.archived else { return "灰色节点已移除，可从版本树恢复" }
        guard !node.locked else { return "已上锁的节点不能移除" }
        guard !node.pending else { return "暂存节点不能移除，请放弃暂存" }
        guard node.parentID != nil else { return "首个版本不能移除" }
        guard !graph.branches.contains(where: { $0.originID == revisionID }) &&
              !graph.revisions.contains(where: { $0.parentID == revisionID && $0.branchID != node.branchID }) else {
            return "分叉点不能移除"
        }
        guard !graph.foldGroups.contains(where: { group in
            guard group.branchID == node.branchID,
                  let first = graph.revisions.first(where: { $0.id == group.firstID }),
                  let last = graph.revisions.first(where: { $0.id == group.lastID }) else { return false }
            return first.number <= node.number && node.number <= last.number
        }) else { return "请先解除所在折叠组" }
        return nil
    }

    /// 从旧版本继续修改并提交时，自动分支的命名规则。
    static func nextForkName(forkingAt number: Int, existing: Set<String>) -> String {
        let prefix = "从 #\(number) 分出 "
        var suffix = 1
        while existing.contains(prefix + String(suffix)) { suffix += 1 }
        return prefix + String(suffix)
    }

    private static func number(of id: Int, in graph: VersionGraph, default fallback: Int) -> Int {
        graph.revisions.first(where: { $0.id == id })?.number ?? fallback
    }
}