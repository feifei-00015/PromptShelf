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
              selected.allSatisfy({ $0.promptID == graph.promptID && $0.branchID == branchID && !$0.archived }) else {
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
        guard let node = graph.revisions.first(where: { $0.id == revisionID && !$0.archived }),
              node.parentID != nil,
              !graph.branches.contains(where: { $0.tipID == revisionID || $0.originID == revisionID }),
              !graph.revisions.contains(where: { $0.parentID == revisionID && $0.branchID != node.branchID }),
              graph.baseID != revisionID,
              !graph.foldGroups.contains(where: { group in
                  group.branchID == node.branchID &&
                  node.number >= number(of: group.firstID, in: graph, default: Int.max) &&
                  node.number <= number(of: group.lastID, in: graph, default: Int.min)
              }) else {
            return "这个节点是起点、分叉点、末端或工作起点，不能移除"
        }
        return nil
    }

    static func removeEligibility(in graph: VersionGraph, revisionID: Int?) -> String? {
        guard let revisionID, let node = graph.revisions.first(where: { $0.id == revisionID && $0.promptID == graph.promptID }) else {
            return "当前没有正式版本"
        }
        guard !node.archived else { return "灰色节点已移除，可从版本树恢复" }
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