package domain

import "fmt"

// VersionGraph is the read-only snapshot the rules need. It can be built from
// the database or hand-written in tests.
type VersionGraph struct {
	PromptID   int64          `json:"promptID,string"`
	BaseID     *int64         `json:"baseID,string"`
	Revisions  []Revision     `json:"revisions"`
	Branches   []PromptBranch `json:"branches"`
	FoldGroups []FoldGroup    `json:"foldGroups"`
}

// VersionRules holds the pure eligibility checks. An empty string means the
// action is allowed; any other value is a reason that can be shown directly to
// the user.
var VersionRules = versionRules{}

type versionRules struct{}

func (versionRules) FoldEligibility(graph VersionGraph, ids []int64) string {
	if len(ids) < 2 {
		return "至少框选两个连续版本"
	}
	seen := make(map[int64]bool, len(ids))
	for _, id := range ids {
		if seen[id] {
			return "不能重复选择版本"
		}
		seen[id] = true
	}
	selected := make([]Revision, 0, len(ids))
	for _, id := range ids {
		node, ok := findRevision(graph, id)
		if !ok {
			return "只能折叠同一分支上的正常节点"
		}
		selected = append(selected, node)
	}
	first := selected[0]
	branchID := first.BranchID
	for _, node := range selected {
		if node.PromptID != graph.PromptID || !sameIDPtr(node.BranchID, branchID) ||
			node.Archived || node.Locked || node.Pending {
			return "只能折叠同一分支上的正常节点"
		}
	}
	for _, node := range selected {
		if node.ParentID == nil || (graph.BaseID != nil && node.ID == *graph.BaseID) {
			return "起点、分叉点、分支末端和工作起点不能折叠"
		}
		for _, branch := range graph.Branches {
			if (branch.TipID != nil && *branch.TipID == node.ID) ||
				(branch.OriginID != nil && *branch.OriginID == node.ID) {
				return "起点、分叉点、分支末端和工作起点不能折叠"
			}
		}
	}
	ordered := append([]Revision(nil), selected...)
	sortByNumber(ordered)
	for i := 1; i < len(ordered); i++ {
		if ordered[i].ParentID == nil || *ordered[i].ParentID != ordered[i-1].ID {
			return "所选版本必须连续"
		}
	}
	for _, node := range ordered {
		for _, other := range graph.Revisions {
			if other.ParentID != nil && *other.ParentID == node.ID && !sameIDPtr(other.BranchID, branchID) {
				return "分叉点或已折叠版本不能再次折叠"
			}
		}
	}
	for _, group := range graph.FoldGroups {
		if !ptrEqualsID(branchID, group.BranchID) {
			continue
		}
		firstNumber := revisionNumberOr(graph, group.FirstID, int(^uint(0)>>1))
		lastNumber := revisionNumberOr(graph, group.LastID, -int(^uint(0)>>1)-1)
		for _, node := range ordered {
			if node.Number >= firstNumber && node.Number <= lastNumber {
				return "分叉点或已折叠版本不能再次折叠"
			}
		}
	}
	return ""
}

func (versionRules) ArchiveEligibility(graph VersionGraph, revisionID int64) string {
	node, ok := findPromptRevision(graph, revisionID)
	if !ok {
		return "版本不存在"
	}
	if node.Archived {
		return "这个节点已经是灰色节点"
	}
	if node.Pending {
		return "暂存节点不能变为灰色节点，请先提交或放弃暂存"
	}
	if node.Locked {
		return "已上锁的节点不能变为灰色节点"
	}
	for _, other := range graph.Revisions {
		if other.ParentID != nil && *other.ParentID == revisionID && other.Pending {
			return "这个节点下面还有未提交的暂存节点"
		}
	}
	return ""
}

func (versionRules) LockEligibility(graph VersionGraph, revisionID int64) string {
	node, ok := findPromptRevision(graph, revisionID)
	if !ok {
		return "版本不存在"
	}
	if node.Locked {
		return "这个节点已经上锁"
	}
	if node.Archived {
		return "灰色节点不能上锁"
	}
	if node.Pending {
		return "暂存节点不能上锁，请先提交"
	}
	for _, other := range graph.Revisions {
		if other.ParentID != nil && *other.ParentID == revisionID && other.Pending {
			return "这个节点下面还有未提交的暂存节点"
		}
	}
	for _, group := range graph.FoldGroups {
		if !ptrEqualsID(node.BranchID, group.BranchID) {
			continue
		}
		first, okFirst := findRevision(graph, group.FirstID)
		last, okLast := findRevision(graph, group.LastID)
		if !okFirst || !okLast {
			continue
		}
		if first.Number <= node.Number && node.Number <= last.Number {
			return "请先解除所在折叠组再上锁"
		}
	}
	return ""
}

func (versionRules) NewBranchEligibility(graph VersionGraph, revisionID int64) string {
	node, ok := findPromptRevision(graph, revisionID)
	if !ok {
		return "版本不存在"
	}
	if node.Locked {
		return "已上锁的节点不能新建分支"
	}
	if node.Archived {
		return "灰色节点不能新建分支"
	}
	if node.Pending {
		return "暂存节点不能再次新建分支，请先提交或放弃暂存"
	}
	return ""
}

// MergeEligibility: merging copies the source node into a new node at the tip of
// the target branch. It never rewrites the source branch.
func (versionRules) MergeEligibility(graph VersionGraph, sourceID, targetBranchID int64) string {
	source, ok := findPromptRevision(graph, sourceID)
	if !ok {
		return "要合并的版本不存在"
	}
	if source.Locked {
		return "已上锁的节点不能合并"
	}
	if source.Archived {
		return "灰色节点不能合并"
	}
	if source.Pending {
		return "暂存节点不能合并，请先提交"
	}
	var target *PromptBranch
	for i := range graph.Branches {
		if graph.Branches[i].ID == targetBranchID && graph.Branches[i].PromptID == graph.PromptID {
			target = &graph.Branches[i]
			break
		}
	}
	if target == nil {
		return "目标分支不存在"
	}
	if target.ID == derefID(source.BranchID) {
		return "不能合并到节点所在的分支"
	}
	if target.TipID == nil {
		return "目标分支还没有可用的版本"
	}
	tip, ok := findRevision(graph, *target.TipID)
	if !ok {
		return "目标分支还没有可用的版本"
	}
	if tip.Locked {
		return "目标分支末端已上锁，不能继续合并"
	}
	if tip.Archived {
		return "目标分支末端是灰色节点"
	}
	if tip.Pending {
		return "目标分支末端还有未提交的暂存节点"
	}
	return ""
}

func (versionRules) RemoveEligibility(graph VersionGraph, revisionID *int64) string {
	if revisionID == nil {
		return "当前没有正式版本"
	}
	node, ok := findPromptRevision(graph, *revisionID)
	if !ok {
		return "当前没有正式版本"
	}
	if node.Archived {
		return "灰色节点已移除，可从版本树恢复"
	}
	if node.Locked {
		return "已上锁的节点不能移除"
	}
	if node.Pending {
		return "暂存节点不能移除，请放弃暂存"
	}
	if node.ParentID == nil {
		return "首个版本不能移除"
	}
	for _, branch := range graph.Branches {
		if branch.OriginID != nil && *branch.OriginID == *revisionID {
			return "分叉点不能移除"
		}
	}
	for _, other := range graph.Revisions {
		if other.ParentID != nil && *other.ParentID == *revisionID && !sameIDPtr(other.BranchID, node.BranchID) {
			return "分叉点不能移除"
		}
	}
	for _, group := range graph.FoldGroups {
		if !ptrEqualsID(node.BranchID, group.BranchID) {
			continue
		}
		first, okFirst := findRevision(graph, group.FirstID)
		last, okLast := findRevision(graph, group.LastID)
		if !okFirst || !okLast {
			continue
		}
		if first.Number <= node.Number && node.Number <= last.Number {
			return "请先解除所在折叠组"
		}
	}
	return ""
}

// NextForkName is the automatic branch name used when committing from an older
// node.
func (versionRules) NextForkName(forkingAt int, existing map[string]bool) string {
	prefix := fmt.Sprintf("从 #%d 分出 ", forkingAt)
	suffix := 1
	for existing[prefix+fmt.Sprint(suffix)] {
		suffix++
	}
	return prefix + fmt.Sprint(suffix)
}

func findRevision(graph VersionGraph, id int64) (Revision, bool) {
	for _, revision := range graph.Revisions {
		if revision.ID == id {
			return revision, true
		}
	}
	return Revision{}, false
}

func findPromptRevision(graph VersionGraph, id int64) (Revision, bool) {
	for _, revision := range graph.Revisions {
		if revision.ID == id && revision.PromptID == graph.PromptID {
			return revision, true
		}
	}
	return Revision{}, false
}

func revisionNumberOr(graph VersionGraph, id int64, fallback int) int {
	if revision, ok := findRevision(graph, id); ok {
		return revision.Number
	}
	return fallback
}

func ptrEqualsID(id *int64, value int64) bool {
	if id == nil {
		return false
	}
	return *id == value
}

func sameIDPtr(a, b *int64) bool {
	if a == nil || b == nil {
		return a == nil && b == nil
	}
	return *a == *b
}

func derefID(id *int64) int64 {
	if id == nil {
		return 0
	}
	return *id
}

func sortByNumber(revisions []Revision) {
	// Insertion sort keeps this file dependency-free and the slices are tiny.
	for i := 1; i < len(revisions); i++ {
		current := revisions[i]
		j := i - 1
		for j >= 0 && revisions[j].Number > current.Number {
			revisions[j+1] = revisions[j]
			j--
		}
		revisions[j+1] = current
	}
}
