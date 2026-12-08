package store

import (
	"strings"

	"promptshelf/internal/domain"
)

// MARK: - Folders

func (s *Store) AddFolder(name string, parentID *int64) (int64, error) {
	name = trimName(name)
	if name == "" {
		return 0, domain.InvalidInput("文件夹名称不能为空")
	}
	id, err := s.InsertFolder(name, parentID)
	if err != nil {
		return 0, err
	}
	return id, s.Reload()
}

func (s *Store) RenameFolder(id int64, name string) error {
	name = trimName(name)
	if name == "" {
		return domain.InvalidInput("文件夹名称不能为空")
	}
	if err := s.RenameFolderRecord(id, name); err != nil {
		return err
	}
	return s.Reload()
}

func (s *Store) TrashFolder(id int64) error {
	found := false
	for _, folder := range s.Folders {
		if folder.ID == id {
			found = true
			break
		}
	}
	if !found {
		return domain.InvalidInput("文件夹不存在")
	}
	all, err := s.queryAllFolders()
	if err != nil {
		return err
	}
	folderIDs := subtreeFolderIDs(id, all)
	folderSet := map[int64]bool{}
	for _, folderID := range folderIDs {
		folderSet[folderID] = true
	}
	promptIDs := []int64{}
	for _, prompt := range s.Prompts {
		if prompt.FolderID != nil && folderSet[*prompt.FolderID] {
			promptIDs = append(promptIDs, prompt.ID)
		}
	}
	at := nowSeconds()
	err = s.Database().Transaction(func() error {
		for _, promptID := range promptIDs {
			if err := s.MarkPromptTrashedInFolder(promptID, at, id); err != nil {
				return err
			}
		}
		for _, folderID := range folderIDs {
			if err := s.MarkFolderTrashed(folderID, at, id); err != nil {
				return err
			}
		}
		return nil
	})
	if err != nil {
		return err
	}
	return s.Reload()
}

func (s *Store) RestoreFolder(id int64) error {
	valid := false
	for _, folder := range s.TrashedFolders {
		if folder.ID == id && folder.TrashRootID != nil && *folder.TrashRootID == id {
			valid = true
			break
		}
	}
	if !valid {
		return domain.InvalidInput("只能恢复垃圾桶顶层的文件夹")
	}
	if err := s.Database().Transaction(func() error { return s.RestoreFolderBatch(id) }); err != nil {
		return err
	}
	return s.Reload()
}

func (s *Store) PurgeFolder(id int64) error {
	valid := false
	for _, folder := range s.TrashedFolders {
		if folder.ID == id && folder.TrashRootID != nil && *folder.TrashRootID == id {
			valid = true
			break
		}
	}
	if !valid {
		return domain.InvalidInput("只能永久删除垃圾桶中的文件夹")
	}
	batchFolderIDs := map[int64]bool{}
	for _, folder := range s.TrashedFolders {
		if folder.TrashRootID != nil && *folder.TrashRootID == id {
			batchFolderIDs[folder.ID] = true
		}
	}
	batchPromptIDs := map[int64]bool{}
	for _, prompt := range s.Prompts {
		if prompt.FolderID != nil && batchFolderIDs[*prompt.FolderID] {
			batchPromptIDs[prompt.ID] = true
		}
	}
	wasLoaded := false
	if len(s.Revisions) > 0 {
		wasLoaded = batchPromptIDs[s.Revisions[0].PromptID]
	}
	if err := s.Database().Transaction(func() error { return s.PurgeFolderBatch(id) }); err != nil {
		return err
	}
	if wasLoaded {
		_ = s.LoadRevisions(nil)
	}
	return s.Reload()
}

func (s *Store) PurgeAllTrash() error {
	var loadedPromptID *int64
	if len(s.Revisions) > 0 {
		value := s.Revisions[0].PromptID
		loadedPromptID = &value
	}
	loadedWasTrashed := false
	if loadedPromptID != nil {
		if prompt, ok := s.prompt(*loadedPromptID); ok {
			loadedWasTrashed = prompt.DeletedAt != nil
		}
	}
	if err := s.Database().Transaction(func() error { return s.PurgeAllTrashRecords() }); err != nil {
		return err
	}
	if loadedWasTrashed {
		_ = s.LoadRevisions(nil)
	}
	return s.Reload()
}

func subtreeFolderIDs(rootedAt int64, all []domain.Folder) []int64 {
	result := []int64{}
	queue := []int64{rootedAt}
	for len(queue) > 0 {
		current := queue[0]
		queue = queue[1:]
		result = append(result, current)
		for _, folder := range all {
			if folder.ParentID != nil && *folder.ParentID == current {
				queue = append(queue, folder.ID)
			}
		}
	}
	return result
}

func (s *Store) MoveFolder(id int64, parentID *int64) error {
	found := false
	for _, folder := range s.Folders {
		if folder.ID == id {
			found = true
			break
		}
	}
	if !found {
		return domain.InvalidInput("文件夹不存在")
	}
	if parentID != nil {
		if *parentID == id {
			return domain.InvalidInput("不能把文件夹移动到自身")
		}
		cursor := parentID
		for cursor != nil {
			if *cursor == id {
				return domain.InvalidInput("不能把文件夹移动到自己的子文件夹")
			}
			var next *int64
			for _, folder := range s.Folders {
				if folder.ID == *cursor {
					next = folder.ParentID
					break
				}
			}
			if next == nil {
				break
			}
			cursor = next
		}
	}
	if err := s.MoveFolderRecord(id, parentID); err != nil {
		return err
	}
	return s.Reload()
}

// MARK: - Prompts and drafts

func (s *Store) CreateDraftPrompt(folderID *int64, defaultTitle string) (int64, error) {
	if defaultTitle == "" {
		defaultTitle = "未命名提示词"
	}
	id, err := s.CreatePrompt(folderID, defaultTitle)
	if err != nil {
		return 0, err
	}
	return id, s.Reload()
}

// SaveDraft persists the working draft. If the working base is a ghost node,
// its content is updated too and its id is returned so the UI can keep the
// node selected.
func (s *Store) SaveDraft(promptID int64, title, body, tags string,
	styles []domain.PlaceholderStyle) (*int64, error) {
	prompt, ok := s.prompt(promptID)
	if !ok {
		return nil, domain.InvalidInput("提示词不存在")
	}
	normalizedTags := domain.NormalizeTags(tags)
	pendingID, err := s.PendingRevisionID(promptID, prompt.BaseID)
	if err != nil {
		return nil, err
	}
	savedAt := nowSeconds()
	err = s.Database().Transaction(func() error {
		if err := s.UpdateDraft(promptID, title, body, normalizedTags, styles, savedAt); err != nil {
			return err
		}
		if pendingID != nil {
			return s.UpdateRevisionContent(*pendingID, title, body, normalizedTags, styles)
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	if err := s.Reload(); err != nil {
		return nil, err
	}
	if pendingID != nil && len(s.Revisions) > 0 && s.Revisions[0].PromptID == promptID {
		if err := s.LoadRevisions(&promptID); err != nil {
			return nil, err
		}
	}
	return pendingID, nil
}

func (s *Store) SaveMetadata(promptID int64, summary, author string) error {
	if _, ok := s.prompt(promptID); !ok {
		return domain.InvalidInput("提示词不存在")
	}
	if err := s.UpdateMetadata(promptID, summary, author); err != nil {
		return err
	}
	return s.Reload()
}

func (s *Store) SaveTags(promptID int64, tags string) error {
	if _, ok := s.prompt(promptID); !ok {
		return domain.InvalidInput("提示词不存在")
	}
	if err := s.UpdateTags(promptID, domain.NormalizeTags(tags)); err != nil {
		return err
	}
	return s.Reload()
}

func (s *Store) MovePrompt(promptID int64, folderID *int64) error {
	if err := s.MovePromptRecord(promptID, folderID); err != nil {
		return err
	}
	return s.Reload()
}

func (s *Store) TrashPrompt(id int64) error {
	if err := s.TrashPromptRecord(id, nowSeconds()); err != nil {
		return err
	}
	return s.Reload()
}

func (s *Store) RestorePrompt(id int64) error {
	prompt, ok := s.prompt(id)
	if !ok || prompt.DeletedAt == nil {
		return domain.InvalidInput("提示词不在垃圾桶中")
	}
	if prompt.TrashFolderID != nil {
		return domain.InvalidInput("请先恢复它所在的文件夹")
	}
	if err := s.RestorePromptRecord(id); err != nil {
		return err
	}
	return s.Reload()
}

func (s *Store) DeletePrompt(id int64) error {
	prompt, ok := s.prompt(id)
	if !ok || prompt.DeletedAt == nil {
		return domain.InvalidInput("只能永久删除垃圾桶中的提示词")
	}
	wasLoaded := false
	if len(s.Revisions) > 0 && s.Revisions[0].PromptID == id {
		wasLoaded = true
	}
	if len(s.Branches) > 0 && s.Branches[0].PromptID == id {
		wasLoaded = true
	}
	if err := s.DeletePromptRecord(id); err != nil {
		return err
	}
	if wasLoaded {
		_ = s.LoadRevisions(nil)
	}
	return s.Reload()
}

// MARK: - Commits and branches

func (s *Store) Commit(promptID int64, versionName, summary, details string) (int64, error) {
	if err := s.ensureGraph(promptID); err != nil {
		return 0, err
	}
	prompt, ok := s.prompt(promptID)
	if !ok {
		return 0, domain.InvalidInput("提示词不存在")
	}
	var base *domain.Revision
	if prompt.BaseID != nil {
		if revision, found := s.revision(*prompt.BaseID); found {
			base = &revision
		}
	}
	if base != nil && base.Locked {
		return 0, domain.InvalidInput("当前工作起点已上锁，请先解锁或从节点新建分支")
	}
	title := strings.TrimSpace(prompt.Title)
	if title == "" {
		return 0, domain.InvalidInput("提交前请填写标题")
	}
	name := strings.TrimSpace(versionName)
	if name != "" {
		existing, err := s.RevisionID(promptID, name)
		if err != nil {
			return 0, err
		}
		if existing != nil {
			return 0, domain.InvalidInput("版本名已存在")
		}
	}

	if base != nil && base.Pending {
		// The ghost node is an explicit branch node: committing it makes it real
		// even when its content equals its origin.
		var newID int64
		at := nowSeconds()
		err := s.Database().Transaction(func() error {
			if err := s.SolidifyPending(base.ID, title, prompt.Body, prompt.Tags, name,
				summary, details, prompt.PlaceholderStyles, at); err != nil {
				return err
			}
			if base.BranchID != nil {
				return s.UpdateBranchTip(*base.BranchID, base.ID)
			}
			return nil
		})
		if err != nil {
			return 0, err
		}
		newID = base.ID
		if err := s.Reload(); err != nil {
			return 0, err
		}
		if err := s.LoadRevisions(&promptID); err != nil {
			return 0, err
		}
		return newID, nil
	}

	if base != nil && base.Title == title && base.Body == prompt.Body &&
		domain.SameStyles(base.PlaceholderStyles, prompt.PlaceholderStyles) {
		return 0, domain.InvalidInput("内容与工作起点相同，无需提交")
	}

	var newID int64
	at := nowSeconds()
	err := s.Database().Transaction(func() error {
		branchID := prompt.BranchID
		tip := s.branchTip(branchID)
		if !samePtr(prompt.BaseID, tip) && prompt.BaseID != nil {
			forkNumber := 0
			if forkBase, found := s.revision(*prompt.BaseID); found {
				forkNumber = forkBase.Number
			}
			existing := map[string]bool{}
			for _, branch := range s.Branches {
				existing[branch.Name] = true
			}
			name := domain.VersionRules.NextForkName(forkNumber, existing)
			created, err := s.insertBranchTx(promptID, name, prompt.BaseID, prompt.BaseID)
			if err != nil {
				return err
			}
			branchID = &created
		}
		number, err := s.NextNumber(promptID)
		if err != nil {
			return err
		}
		revisionID, err := s.insertRevisionTx(promptID, number, title, prompt.Body, prompt.Tags,
			at, prompt.BaseID, branchID, name, summary, details, prompt.PlaceholderStyles,
			false, nil, false)
		if err != nil {
			return err
		}
		if branchID != nil {
			if err := s.UpdateBranchTip(*branchID, revisionID); err != nil {
				return err
			}
		}
		if err := s.UpdateHeadAfterCommit(promptID, revisionID, branchID); err != nil {
			return err
		}
		newID = revisionID
		return nil
	})
	if err != nil {
		return 0, err
	}
	if err := s.Reload(); err != nil {
		return 0, err
	}
	if err := s.LoadRevisions(&promptID); err != nil {
		return 0, err
	}
	return newID, nil
}

func (s *Store) branchTip(branchID *int64) *int64 {
	if branchID == nil {
		return nil
	}
	for _, branch := range s.Branches {
		if branch.ID == *branchID {
			return branch.TipID
		}
	}
	return nil
}

func (s *Store) branchByID(branchID int64) (domain.PromptBranch, bool) {
	for _, branch := range s.Branches {
		if branch.ID == branchID {
			return branch, true
		}
	}
	return domain.PromptBranch{}, false
}

func (s *Store) NewBranch(promptID, fromRevisionID int64, name string) (int64, error) {
	clean := trimName(name)
	if clean == "" {
		return 0, domain.InvalidInput("分支名称不能为空")
	}
	if err := s.ensureGraph(promptID); err != nil {
		return 0, err
	}
	if reason := domain.VersionRules.NewBranchEligibility(s.Graph(promptID), fromRevisionID); reason != "" {
		return 0, domain.InvalidInput(reason)
	}
	source, ok := s.revision(fromRevisionID)
	if !ok || source.PromptID != promptID {
		return 0, domain.InvalidInput("版本不存在")
	}
	var branchID int64
	at := nowSeconds()
	err := s.Database().Transaction(func() error {
		created, err := s.insertBranchTx(promptID, clean, &fromRevisionID, &fromRevisionID)
		if err != nil {
			return err
		}
		branchID = created
		number, err := s.NextNumber(promptID)
		if err != nil {
			return err
		}
		pendingID, err := s.insertRevisionTx(promptID, number, source.Title, source.Body,
			source.Tags, at, &source.ID, &branchID, "", source.Summary, source.Details,
			source.PlaceholderStyles, false, nil, true)
		if err != nil {
			return err
		}
		if err := s.AdvanceNextNumber(promptID); err != nil {
			return err
		}
		if err := s.UpdateBranchTip(branchID, pendingID); err != nil {
			return err
		}
		return s.CheckoutDraft(promptID, pendingID, &branchID, at)
	})
	if err != nil {
		return 0, err
	}
	if err := s.Reload(); err != nil {
		return 0, err
	}
	if err := s.LoadRevisions(&promptID); err != nil {
		return 0, err
	}
	return branchID, nil
}

// DiscardPending deletes the ghost node created by a new branch and the empty
// branch that only contained it, then returns to the source branch tip.
func (s *Store) DiscardPending(promptID, revisionID int64) (int64, error) {
	if err := s.ensureGraph(promptID); err != nil {
		return 0, err
	}
	var node *domain.Revision
	for i := range s.Revisions {
		if s.Revisions[i].ID == revisionID && s.Revisions[i].PromptID == promptID && s.Revisions[i].Pending {
			node = &s.Revisions[i]
			break
		}
	}
	if node == nil {
		return 0, domain.InvalidInput("暂存节点不存在")
	}
	branch, ok := s.branchByID(derefInt(node.BranchID))
	if !ok || branch.TipID == nil || *branch.TipID != revisionID {
		return 0, domain.InvalidInput("只能放弃分支末端的暂存节点")
	}
	for _, revision := range s.Revisions {
		if revision.ParentID != nil && *revision.ParentID == revisionID {
			return 0, domain.InvalidInput("暂存节点下面还有版本")
		}
	}
	if node.ParentID == nil {
		return 0, domain.InvalidInput("找不到暂存节点的来源版本")
	}
	parent, ok := s.revision(*node.ParentID)
	if !ok {
		return 0, domain.InvalidInput("找不到暂存节点的来源版本")
	}
	branchOnlyHasPending := true
	for _, revision := range s.Revisions {
		if revision.BranchID != nil && node.BranchID != nil && *revision.BranchID == *node.BranchID &&
			revision.ID != revisionID {
			branchOnlyHasPending = false
			break
		}
	}
	returnID := parent.ID
	if parent.BranchID != nil {
		if parentBranch, ok := s.branchByID(*parent.BranchID); ok && parentBranch.TipID != nil {
			returnID = *parentBranch.TipID
		}
	}
	returnRevision := parent
	for _, revision := range s.Revisions {
		if revision.ID == returnID {
			returnRevision = revision
			break
		}
	}
	at := nowSeconds()
	err := s.Database().Transaction(func() error {
		if err := s.DeleteRevision(revisionID); err != nil {
			return err
		}
		if branchOnlyHasPending && node.BranchID != nil {
			if err := s.DeleteBranch(*node.BranchID); err != nil {
				return err
			}
		} else if node.BranchID != nil {
			if err := s.SetBranchTip(*node.BranchID, &parent.ID); err != nil {
				return err
			}
		}
		return s.CheckoutDraft(promptID, returnRevision.ID, returnRevision.BranchID, at)
	})
	if err != nil {
		return 0, err
	}
	if err := s.Reload(); err != nil {
		return 0, err
	}
	if err := s.LoadRevisions(&promptID); err != nil {
		return 0, err
	}
	return returnRevision.ID, nil
}

func derefInt(value *int64) int64 {
	if value == nil {
		return 0
	}
	return *value
}

func (s *Store) RenameRevision(promptID, revisionID int64, name string) error {
	if err := s.ensureGraph(promptID); err != nil {
		return err
	}
	var node *domain.Revision
	for i := range s.Revisions {
		if s.Revisions[i].ID == revisionID && s.Revisions[i].PromptID == promptID {
			node = &s.Revisions[i]
			break
		}
	}
	if node == nil {
		return domain.InvalidInput("版本不存在")
	}
	if node.Locked {
		return domain.InvalidInput("已上锁的节点不能重命名")
	}
	if node.Archived {
		return domain.InvalidInput("灰色节点不能重命名")
	}
	if node.Pending {
		return domain.InvalidInput("暂存节点不能重命名，提交时再填写版本名")
	}
	clean := trimName(name)
	if clean != "" {
		existing, err := s.RevisionID(promptID, clean)
		if err != nil {
			return err
		}
		if existing != nil && *existing != revisionID {
			return domain.InvalidInput("版本名已存在")
		}
	}
	if err := s.RenameRevisionRecord(revisionID, clean); err != nil {
		return err
	}
	return s.LoadRevisions(&promptID)
}

func (s *Store) Lock(revisionID, promptID int64) error {
	if err := s.ensureGraph(promptID); err != nil {
		return err
	}
	if reason := domain.VersionRules.LockEligibility(s.Graph(promptID), revisionID); reason != "" {
		return domain.InvalidInput(reason)
	}
	if err := s.SetLocked(revisionID, true); err != nil {
		return err
	}
	return s.LoadRevisions(&promptID)
}

func (s *Store) Unlock(revisionID, promptID int64) error {
	if err := s.ensureGraph(promptID); err != nil {
		return err
	}
	found := false
	for _, revision := range s.Revisions {
		if revision.ID == revisionID && revision.PromptID == promptID && revision.Locked {
			found = true
			break
		}
	}
	if !found {
		return domain.InvalidInput("节点未上锁")
	}
	if err := s.SetLocked(revisionID, false); err != nil {
		return err
	}
	return s.LoadRevisions(&promptID)
}

func (s *Store) MergeEligibility(promptID, sourceID, targetBranchID int64) (string, error) {
	if err := s.ensureGraph(promptID); err != nil {
		return "", err
	}
	return domain.VersionRules.MergeEligibility(s.Graph(promptID), sourceID, targetBranchID), nil
}

// Merge copies the source node into a new node at the target branch tip and
// records the dashed source. The source branch tip stays where it was.
func (s *Store) Merge(promptID, sourceID, targetBranchID int64) (int64, error) {
	if reason, err := s.MergeEligibility(promptID, sourceID, targetBranchID); err != nil {
		return 0, err
	} else if reason != "" {
		return 0, domain.InvalidInput(reason)
	}
	source, ok := s.revision(sourceID)
	if !ok || source.PromptID != promptID {
		return 0, domain.InvalidInput("无法合并所选版本")
	}
	target, ok := s.branchByID(targetBranchID)
	if !ok || target.TipID == nil || target.PromptID != promptID {
		return 0, domain.InvalidInput("无法合并所选版本")
	}
	at := nowSeconds()
	var newID int64
	err := s.Database().Transaction(func() error {
		number, err := s.NextNumber(promptID)
		if err != nil {
			return err
		}
		revisionID, err := s.insertRevisionTx(promptID, number, source.Title, source.Body,
			source.Tags, at, target.TipID, &targetBranchID, "", source.Summary, source.Details,
			source.PlaceholderStyles, false, &sourceID, false)
		if err != nil {
			return err
		}
		if err := s.UpdateBranchTip(targetBranchID, revisionID); err != nil {
			return err
		}
		if err := s.UpdateHeadAfterCommit(promptID, revisionID, &targetBranchID); err != nil {
			return err
		}
		if err := s.CheckoutDraft(promptID, revisionID, &targetBranchID, at); err != nil {
			return err
		}
		newID = revisionID
		return nil
	})
	if err != nil {
		return 0, err
	}
	if err := s.Reload(); err != nil {
		return 0, err
	}
	if err := s.LoadRevisions(&promptID); err != nil {
		return 0, err
	}
	return newID, nil
}

func (s *Store) Checkout(promptID, revisionID int64, branchID *int64) error {
	if err := s.ensureGraph(promptID); err != nil {
		return err
	}
	var revision *domain.Revision
	for i := range s.Revisions {
		if s.Revisions[i].ID == revisionID && !s.Revisions[i].Archived {
			revision = &s.Revisions[i]
			break
		}
	}
	if revision == nil {
		return domain.InvalidInput("版本不可用")
	}
	if revision.Locked {
		return domain.InvalidInput("已上锁的节点不能作为工作起点")
	}
	targetBranch := revision.BranchID
	if branchID != nil {
		targetBranch = branchID
	}
	if err := s.Database().Transaction(func() error {
		return s.CheckoutDraft(promptID, revisionID, targetBranch, nowSeconds())
	}); err != nil {
		return err
	}
	if err := s.Reload(); err != nil {
		return err
	}
	return s.LoadRevisions(&promptID)
}

// MARK: - Folding and gray nodes

func (s *Store) FoldEligibility(promptID int64, ids []int64) (string, error) {
	if err := s.ensureGraph(promptID); err != nil {
		return "", err
	}
	return domain.VersionRules.FoldEligibility(s.Graph(promptID), ids), nil
}

func (s *Store) Fold(promptID int64, ids []int64) error {
	if reason, err := s.FoldEligibility(promptID, ids); err != nil {
		return err
	} else if reason != "" {
		return domain.InvalidInput(reason)
	}
	ordered := make([]domain.Revision, 0, len(ids))
	for _, id := range ids {
		if revision, ok := s.revision(id); ok {
			ordered = append(ordered, revision)
		}
	}
	// Sort by number.
	for i := 1; i < len(ordered); i++ {
		current := ordered[i]
		j := i - 1
		for j >= 0 && ordered[j].Number > current.Number {
			ordered[j+1] = ordered[j]
			j--
		}
		ordered[j+1] = current
	}
	if len(ordered) == 0 || ordered[0].BranchID == nil {
		return domain.InvalidInput("无法折叠所选版本")
	}
	if err := s.InsertFoldGroup(promptID, *ordered[0].BranchID, ordered[0].ID,
		ordered[len(ordered)-1].ID, len(ids)); err != nil {
		return err
	}
	return s.LoadRevisions(&promptID)
}

func (s *Store) Unfold(groupID, promptID int64) error {
	if err := s.DeleteFoldGroup(groupID); err != nil {
		return err
	}
	return s.LoadRevisions(&promptID)
}

func (s *Store) Archive(revisionID, promptID int64) error {
	if err := s.ensureGraph(promptID); err != nil {
		return err
	}
	if reason := domain.VersionRules.ArchiveEligibility(s.Graph(promptID), revisionID); reason != "" {
		return domain.InvalidInput(reason)
	}
	var node *domain.Revision
	for i := range s.Revisions {
		if s.Revisions[i].ID == revisionID && s.Revisions[i].PromptID == promptID {
			node = &s.Revisions[i]
			break
		}
	}
	if node == nil {
		return domain.InvalidInput("版本不存在")
	}
	ancestor := s.nearestActiveAncestor(node)
	if ancestor == nil {
		return domain.InvalidInput("首个版本不能变为灰色节点")
	}
	isTip := false
	if branch, ok := s.branchByID(derefInt(node.BranchID)); ok && branch.TipID != nil && *branch.TipID == revisionID {
		isTip = true
	}
	prompt, _ := s.prompt(promptID)
	isBase := prompt.BaseID != nil && *prompt.BaseID == revisionID
	removedGroups := s.groupsContaining(*node)
	err := s.Database().Transaction(func() error {
		for _, group := range removedGroups {
			if err := s.DeleteFoldGroup(group.ID); err != nil {
				return err
			}
		}
		if err := s.SetArchived(revisionID, true); err != nil {
			return err
		}
		if isTip && node.BranchID != nil {
			if err := s.SetBranchTip(*node.BranchID, ancestor); err != nil {
				return err
			}
		}
		if isBase {
			return s.SetBaseRevision(promptID, ancestor)
		}
		return nil
	})
	if err != nil {
		return err
	}
	if err := s.Reload(); err != nil {
		return err
	}
	return s.LoadRevisions(&promptID)
}

func (s *Store) Unarchive(revisionID, promptID int64) error {
	if err := s.ensureGraph(promptID); err != nil {
		return err
	}
	var node *domain.Revision
	for i := range s.Revisions {
		if s.Revisions[i].ID == revisionID && s.Revisions[i].PromptID == promptID && s.Revisions[i].Archived {
			node = &s.Revisions[i]
			break
		}
	}
	if node == nil {
		return domain.InvalidInput("灰色节点不存在")
	}
	ancestor := s.nearestActiveAncestor(node)
	restoreTip := false
	if ancestor != nil {
		if branch, ok := s.branchByID(derefInt(node.BranchID)); ok && branch.TipID != nil && *branch.TipID == *ancestor {
			restoreTip = true
		}
	}
	prompt, _ := s.prompt(promptID)
	restoreBase := ancestor != nil && prompt.BaseID != nil && *prompt.BaseID == *ancestor
	err := s.Database().Transaction(func() error {
		if err := s.SetArchived(revisionID, false); err != nil {
			return err
		}
		if restoreTip && node.BranchID != nil {
			if err := s.UpdateBranchTip(*node.BranchID, revisionID); err != nil {
				return err
			}
		}
		if restoreBase {
			return s.SetBaseRevision(promptID, &revisionID)
		}
		return nil
	})
	if err != nil {
		return err
	}
	if err := s.Reload(); err != nil {
		return err
	}
	return s.LoadRevisions(&promptID)
}

func (s *Store) PurgeArchivedRevision(promptID, revisionID int64) error {
	if err := s.ensureGraph(promptID); err != nil {
		return err
	}
	var node *domain.Revision
	for i := range s.Revisions {
		if s.Revisions[i].ID == revisionID && s.Revisions[i].PromptID == promptID && s.Revisions[i].Archived {
			node = &s.Revisions[i]
			break
		}
	}
	if node == nil {
		return domain.InvalidInput("灰色节点不存在")
	}
	if node.Locked {
		return domain.InvalidInput("已上锁的节点不能彻底删除")
	}
	ancestor := s.nearestActiveAncestor(node)
	if ancestor == nil {
		return domain.InvalidInput("首个版本不能彻底删除")
	}
	isTip := false
	if branch, ok := s.branchByID(derefInt(node.BranchID)); ok && branch.TipID != nil && *branch.TipID == revisionID {
		isTip = true
	}
	prompt, _ := s.prompt(promptID)
	isBase := prompt.BaseID != nil && *prompt.BaseID == revisionID
	removedGroups := s.groupsContaining(*node)
	err := s.Database().Transaction(func() error {
		for _, group := range removedGroups {
			if err := s.DeleteFoldGroup(group.ID); err != nil {
				return err
			}
		}
		if isTip && node.BranchID != nil {
			if err := s.SetBranchTip(*node.BranchID, ancestor); err != nil {
				return err
			}
		}
		if isBase {
			if err := s.SetBaseRevision(promptID, ancestor); err != nil {
				return err
			}
		}
		if err := s.ClearMergeReferences(revisionID); err != nil {
			return err
		}
		return s.DeleteRevisionAndReparent(promptID, revisionID, node.ParentID)
	})
	if err != nil {
		return err
	}
	if err := s.Reload(); err != nil {
		return err
	}
	return s.LoadRevisions(&promptID)
}

func (s *Store) nearestActiveAncestor(node *domain.Revision) *int64 {
	current := node.ParentID
	for current != nil {
		var revision *domain.Revision
		for i := range s.Revisions {
			if s.Revisions[i].ID == *current {
				revision = &s.Revisions[i]
				break
			}
		}
		if revision == nil {
			return nil
		}
		if !revision.Archived {
			return current
		}
		current = revision.ParentID
	}
	return nil
}

func (s *Store) groupsContaining(node domain.Revision) []domain.FoldGroup {
	result := []domain.FoldGroup{}
	for _, group := range s.FoldGroups {
		if !samePtr(node.BranchID, &group.BranchID) && (node.BranchID == nil || *node.BranchID != group.BranchID) {
			continue
		}
		first, okFirst := s.revision(group.FirstID)
		last, okLast := s.revision(group.LastID)
		if !okFirst || !okLast {
			continue
		}
		if first.Number <= node.Number && node.Number <= last.Number {
			result = append(result, group)
		}
	}
	return result
}

func (s *Store) RemoveVersionEligibility(promptID int64, revisionID *int64) (string, error) {
	if err := s.ensureGraph(promptID); err != nil {
		return "", err
	}
	return domain.VersionRules.RemoveEligibility(s.Graph(promptID), revisionID), nil
}

func (s *Store) RemoveVersion(promptID, revisionID int64) error {
	if reason, err := s.RemoveVersionEligibility(promptID, &revisionID); err != nil {
		return err
	} else if reason != "" {
		return domain.InvalidInput(reason)
	}
	node, ok := s.revision(revisionID)
	if !ok {
		return domain.InvalidInput("当前没有正式版本")
	}
	parentID := node.ParentID
	for parentID != nil {
		parent, ok := s.revision(*parentID)
		if !ok {
			break
		}
		if !parent.Archived {
			break
		}
		parentID = parent.ParentID
	}
	if parentID == nil {
		return domain.InvalidInput("找不到可恢复的上一版本")
	}
	at := nowSeconds()
	err := s.Database().Transaction(func() error {
		if err := s.SetArchived(revisionID, true); err != nil {
			return err
		}
		if err := s.MoveBranchTipIfNeeded(node.BranchID, revisionID, *parentID); err != nil {
			return err
		}
		return s.CheckoutDraft(promptID, *parentID, node.BranchID, at)
	})
	if err != nil {
		return err
	}
	if err := s.Reload(); err != nil {
		return err
	}
	return s.LoadRevisions(&promptID)
}

// MARK: - Save as prompt draft

func (s *Store) SaveWorkbenchAsPrompt(value domain.WorkbenchState, title, tags string,
	folderID *int64) (int64, error) {
	body, styles := value.Combined()
	return s.SavePromptDraft(title, body, tags, folderID, styles)
}

func (s *Store) SavePromptDraft(title, body, tags string, folderID *int64,
	styles []domain.PlaceholderStyle) (int64, error) {
	clean := strings.TrimSpace(title)
	if clean == "" {
		return 0, domain.InvalidInput("请填写标题")
	}
	if body == "" {
		return 0, domain.InvalidInput("没有可保存的内容")
	}
	id, err := s.CreateDraftPromptRecord(clean, body, tags, folderID, styles, nowSeconds())
	if err != nil {
		return 0, err
	}
	return id, s.Reload()
}
