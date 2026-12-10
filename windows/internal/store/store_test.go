package store

import (
	"database/sql"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	_ "modernc.org/sqlite"

	"promptshelf/internal/domain"
)

func openTestStore(t *testing.T, dir string) *Store {
	t.Helper()
	store, err := OpenStore(filepath.Join(dir, "prompts.sqlite"), false)
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	t.Cleanup(func() { _ = store.Close() })
	return store
}

func mustDraft(t *testing.T, store *Store, folderID *int64) int64 {
	t.Helper()
	id, err := store.CreateDraftPrompt(folderID, "")
	if err != nil {
		t.Fatalf("create draft: %v", err)
	}
	if err := store.LoadRevisions(&id); err != nil {
		t.Fatalf("load revisions: %v", err)
	}
	return id
}

func mustCommit(t *testing.T, store *Store, promptID int64, body, versionName, summary string) int64 {
	t.Helper()
	if _, err := store.SaveDraft(promptID, "标题", body, "科研", nil); err != nil {
		t.Fatalf("save draft: %v", err)
	}
	id, err := store.Commit(promptID, versionName, summary, "")
	if err != nil {
		t.Fatalf("commit: %v", err)
	}
	return id
}

func TestPromptMetadataStaysAcrossVersions(t *testing.T) {
	store := openTestStore(t, t.TempDir())
	id := mustDraft(t, store, nil)
	first := mustCommit(t, store, id, "第一版", "", "初版")
	_ = mustCommit(t, store, id, "第二版", "", "二版")
	if err := store.SaveTags(id, "共享标签"); err != nil {
		t.Fatal(err)
	}
	if err := store.SaveMetadata(id, "共享简介", "共享作者"); err != nil {
		t.Fatal(err)
	}
	if err := store.Checkout(id, first, nil); err != nil {
		t.Fatal(err)
	}
	prompt, ok := store.prompt(id)
	if !ok || prompt.Tags != "共享标签" || prompt.Summary != "共享简介" || prompt.Author != "共享作者" {
		t.Fatalf("prompt metadata changed after checkout: %+v", prompt)
	}
	if _, err := store.Commit(id, "", "仅修改标签", ""); err == nil {
		t.Fatal("tags alone must not create a version")
	}
}

func TestDraftsCommitsAndBranches(t *testing.T) {
	dir := t.TempDir()
	store := openTestStore(t, dir)
	id := mustDraft(t, store, nil)

	if _, err := store.SaveDraft(id, "标题", "草稿 A", "科研", nil); err != nil {
		t.Fatal(err)
	}
	if _, err := store.SaveDraft(id, "标题", "草稿 B", "科研", nil); err != nil {
		t.Fatal(err)
	}
	if len(store.Revisions) != 0 {
		t.Fatalf("draft saves must not create revisions")
	}
	root, err := store.Commit(id, "v1", "初稿", "")
	if err != nil {
		t.Fatalf("commit: %v", err)
	}
	if len(store.Revisions) == 0 || store.Revisions[0].Body != "草稿 B" || store.Revisions[0].Note != "初稿" {
		t.Fatalf("commit snapshot and note: %+v", store.Revisions)
	}
	if _, err := store.SaveDraft(id, "标题", "草稿 C", "科研", nil); err != nil {
		t.Fatal(err)
	}
	if _, err := store.Commit(id, "v1", "重复", ""); err == nil {
		t.Fatalf("duplicate version name must fail")
	}
	if _, err := store.SaveDraft(id, "标题", "第二稿", "科研", nil); err != nil {
		t.Fatal(err)
	}
	second, err := store.Commit(id, "v2", "第二步", "1、调整结构\n2、增加限制")
	if err != nil {
		t.Fatal(err)
	}
	if store.Revisions[0].Summary != "第二步" || !strings.Contains(store.Revisions[0].Details, "2、增加限制") {
		t.Fatalf("brief and details")
	}
	if _, err := store.Commit(id, "无改动", "", ""); err == nil {
		t.Fatalf("unchanged commit must fail")
	}
	third := mustCommit(t, store, id, "第三稿", "v3", "第三步")
	if store.Revisions[0].ParentID == nil || *store.Revisions[0].ParentID != second ||
		store.Revisions[len(store.Revisions)-1].ID != root {
		t.Fatalf("linear history")
	}
	if third == 0 {
		t.Fatal("third commit id")
	}

	for n := 1; n <= 10; n++ {
		if _, err := store.NewBranch(id, second, "实验 "+itoa(n)); err != nil {
			t.Fatalf("new branch: %v", err)
		}
		if _, err := store.SaveDraft(id, "标题", "方案 "+itoa(n), "科研", nil); err != nil {
			t.Fatal(err)
		}
		if _, err := store.Commit(id, "实验 "+itoa(n), "分支", ""); err != nil {
			t.Fatalf("commit branch: %v", err)
		}
	}
	if len(store.Branches) != 11 {
		t.Fatalf("branches = %d", len(store.Branches))
	}
	children := 0
	for _, revision := range store.Revisions {
		if revision.ParentID != nil && *revision.ParentID == second {
			children++
		}
	}
	if children != 11 {
		t.Fatalf("children of second = %d", children)
	}

	if err := store.Checkout(id, second, nil); err != nil {
		t.Fatal(err)
	}
	if store.Prompts[0].Body != "第二稿" {
		t.Fatalf("checkout body = %q", store.Prompts[0].Body)
	}
	if _, err := store.SaveDraft(id, "标题", "回退后的路线", "科研", nil); err != nil {
		t.Fatal(err)
	}
	fork, err := store.Commit(id, "回退实验", "自动分支", "")
	if err != nil {
		t.Fatal(err)
	}
	if len(store.Branches) != 12 {
		t.Fatalf("automatic fork branches = %d", len(store.Branches))
	}
	var forkRevision domain.Revision
	for _, revision := range store.Revisions {
		if revision.ID == fork {
			forkRevision = revision
		}
	}
	if forkRevision.ParentID == nil || *forkRevision.ParentID != second {
		t.Fatalf("automatic fork parent")
	}
	var forkBranch *domain.PromptBranch
	for i := range store.Branches {
		if store.Branches[i].TipID != nil && *store.Branches[i].TipID == fork {
			forkBranch = &store.Branches[i]
		}
	}
	if forkBranch == nil || forkBranch.OriginID == nil || *forkBranch.OriginID != second {
		t.Fatalf("automatic fork origin")
	}

	if err := store.Checkout(id, third, nil); err != nil {
		t.Fatal(err)
	}
	for n := 4; n <= 7; n++ {
		if _, err := store.SaveDraft(id, "标题", "主线 "+itoa(n), "科研", nil); err != nil {
			t.Fatal(err)
		}
		if _, err := store.Commit(id, "v"+itoa(n), "步骤", ""); err != nil {
			t.Fatal(err)
		}
	}
	var mainBranchID int64
	for _, branch := range store.Branches {
		if branch.OriginID == nil {
			mainBranchID = branch.ID
			break
		}
	}
	main := []domain.Revision{}
	for _, revision := range store.Revisions {
		if revision.BranchID != nil && *revision.BranchID == mainBranchID {
			main = append(main, revision)
		}
	}
	for i := 1; i < len(main); i++ {
		current := main[i]
		j := i - 1
		for j >= 0 && main[j].Number > current.Number {
			main[j+1] = main[j]
			j--
		}
		main[j+1] = current
	}

	if reason, err := store.FoldEligibility(id, []int64{main[2].ID, main[3].ID}); err != nil || reason != "" {
		t.Fatalf("valid fold selection: %q %v", reason, err)
	}
	if reason, _ := store.FoldEligibility(id, []int64{main[2].ID, main[4].ID}); reason == "" {
		t.Fatalf("noncontiguous selection accepted")
	}
	if reason, _ := store.FoldEligibility(id, []int64{root, second}); reason == "" {
		t.Fatalf("root and fork accepted")
	}
	if len(store.FoldGroups) != 0 {
		t.Fatalf("read-only fold check mutated data")
	}
	if err := store.Fold(id, []int64{main[2].ID, main[3].ID}); err != nil {
		t.Fatal(err)
	}
	if len(store.FoldGroups) != 1 || store.FoldGroups[0].Count != 2 {
		t.Fatalf("fold group = %+v", store.FoldGroups)
	}
	if reason, _ := store.FoldEligibility(id, []int64{main[2].ID, main[3].ID}); reason == "" {
		t.Fatalf("overlapping group accepted")
	}
	if err := store.Unfold(store.FoldGroups[0].ID, id); err != nil {
		t.Fatal(err)
	}

	if err := store.Archive(main[3].ID, id); err != nil {
		t.Fatal(err)
	}
	if revision, ok := store.revision(main[3].ID); !ok || !revision.Archived {
		t.Fatalf("gray node")
	}
	if err := store.Unarchive(main[3].ID, id); err != nil {
		t.Fatal(err)
	}
	tip := main[len(main)-1]
	parent := main[len(main)-2]
	if err := store.Archive(tip.ID, id); err != nil {
		t.Fatal(err)
	}
	if branch, ok := store.branchByID(mainBranchID); !ok || branch.TipID == nil || *branch.TipID != parent.ID {
		t.Fatalf("archive tip moves tip to parent")
	}
	if err := store.Unarchive(tip.ID, id); err != nil {
		t.Fatal(err)
	}
	if branch, ok := store.branchByID(mainBranchID); !ok || branch.TipID == nil || *branch.TipID != tip.ID {
		t.Fatalf("unarchive restores tip")
	}

	reopened, err := OpenStore(filepath.Join(dir, "prompts.sqlite"), false)
	if err != nil {
		t.Fatal(err)
	}
	defer reopened.Close()
	if len(reopened.Branches) != 0 {
		t.Fatalf("reopened store should not preload a graph")
	}
	if err := reopened.LoadRevisions(&id); err != nil {
		t.Fatal(err)
	}
	if len(reopened.Branches) != 12 || reopened.Prompts[0].Body != "主线 7" {
		t.Fatalf("persistence: branches=%d body=%q", len(reopened.Branches), reopened.Prompts[0].Body)
	}
	for _, revision := range reopened.Revisions {
		if revision.ID == second && !strings.Contains(revision.Details, "调整结构") {
			t.Fatalf("detailed note did not persist")
		}
	}
}

func TestWorkbenchAndQuickBallPersistence(t *testing.T) {
	dir := t.TempDir()
	store := openTestStore(t, dir)
	promptID := mustDraft(t, store, nil)
	mustCommit(t, store, promptID, "内容", "v1", "")

	board := domain.NewWorkbenchState()
	first := board.Add("")
	second := board.Add("")
	board.Fill(first, store.Prompts[0])
	board.Edit(first, "你好【网址】", []domain.PlaceholderStyle{{Location: 2, Length: 4, Color: "#5DADE2"}})
	board.Edit(second, "😀第二块", nil)
	if err := store.SaveWorkbench(board); err != nil {
		t.Fatal(err)
	}
	reopened, err := OpenStore(filepath.Join(dir, "prompts.sqlite"), false)
	if err != nil {
		t.Fatal(err)
	}
	defer reopened.Close()
	loaded, err := reopened.LoadWorkbench()
	if err != nil {
		t.Fatal(err)
	}
	if len(loaded.Cards) != 2 || loaded.Cards[0].Body != "你好【网址】" {
		t.Fatalf("workbench survives reopen: %+v", loaded.Cards)
	}

	settings, err := store.LoadQuickBall()
	if err != nil {
		t.Fatal(err)
	}
	if !settings.Enabled || len(settings.Slots) != domain.QuickBallSlotCount {
		t.Fatalf("default quick ball")
	}
	settings.SetPromptID(&promptID, 2)
	if err := store.SaveQuickBall(settings); err != nil {
		t.Fatal(err)
	}
	reopenedBall, err := reopened.LoadQuickBall()
	if err != nil {
		t.Fatal(err)
	}
	if reopenedBall.PromptIDAt(2) == nil || *reopenedBall.PromptIDAt(2) != promptID {
		t.Fatalf("quick ball slot not persisted")
	}

	savedID, err := store.SaveWorkbenchAsPrompt(board, "组合", "测试", nil)
	if err != nil {
		t.Fatal(err)
	}
	var saved *domain.Prompt
	for i := range store.Prompts {
		if store.Prompts[i].ID == savedID {
			saved = &store.Prompts[i]
		}
	}
	body, styles := board.Combined()
	if saved == nil || saved.Body != body || saved.Version != 0 || !domain.SameStyles(saved.PlaceholderStyles, styles) {
		t.Fatalf("save as independent draft")
	}

	count := len(store.Prompts)
	if err := store.Database().Exec(`CREATE TEMP TRIGGER fail_workbench_branch BEFORE INSERT ON branches
		WHEN NEW.name = 'main' BEGIN SELECT RAISE(FAIL, 'forced failure'); END`); err != nil {
		t.Fatal(err)
	}
	if _, err := store.SaveWorkbenchAsPrompt(board, "失败草稿", "", nil); err == nil {
		t.Fatalf("save should fail")
	}
	if err := store.Reload(); err != nil {
		t.Fatal(err)
	}
	if len(store.Prompts) != count {
		t.Fatalf("save as rollback: %d vs %d", len(store.Prompts), count)
	}
	if err := store.Database().Exec("DROP TRIGGER fail_workbench_branch"); err != nil {
		t.Fatal(err)
	}
}

func TestFolderTrash(t *testing.T) {
	dir := t.TempDir()
	store := openTestStore(t, dir)
	project, err := store.AddFolder("项目", nil)
	if err != nil {
		t.Fatal(err)
	}
	draftFolder, err := store.AddFolder("草稿", &project)
	if err != nil {
		t.Fatal(err)
	}
	folderPrompt, err := store.CreateDraftPrompt(&draftFolder, "")
	if err != nil {
		t.Fatal(err)
	}
	if err := store.LoadRevisions(&folderPrompt); err != nil {
		t.Fatal(err)
	}
	mustCommit(t, store, folderPrompt, "内容", "", "")

	if err := store.TrashFolder(project); err != nil {
		t.Fatal(err)
	}
	for _, folder := range store.Folders {
		if folder.ID == project || folder.ID == draftFolder {
			t.Fatalf("folder still visible")
		}
	}
	foundRoot := false
	for _, folder := range store.TrashedFolders {
		if folder.ID == project && folder.TrashRootID != nil && *folder.TrashRootID == project {
			foundRoot = true
		}
	}
	if !foundRoot {
		t.Fatalf("trash root missing")
	}
	trashedPrompt := false
	for _, prompt := range store.Prompts {
		if prompt.ID == folderPrompt {
			trashedPrompt = prompt.DeletedAt != nil && prompt.TrashFolderID != nil && *prompt.TrashFolderID == project
		}
	}
	if !trashedPrompt {
		t.Fatalf("prompt not trashed with folder")
	}
	if err := store.RestorePrompt(folderPrompt); err == nil {
		t.Fatalf("prompt in trashed folder must not restore alone")
	}
	if err := store.RestoreFolder(project); err != nil {
		t.Fatal(err)
	}
	if err := store.TrashFolder(project); err != nil {
		t.Fatal(err)
	}
	if err := store.PurgeFolder(project); err != nil {
		t.Fatal(err)
	}
	for _, folder := range store.TrashedFolders {
		if folder.ID == project {
			t.Fatalf("folder not purged")
		}
	}
	for _, prompt := range store.Prompts {
		if prompt.ID == folderPrompt {
			t.Fatalf("prompt in folder not purged")
		}
	}

	originFolder, err := store.AddFolder("论文", nil)
	if err != nil {
		t.Fatal(err)
	}
	originPrompt, err := store.CreateDraftPrompt(&originFolder, "")
	if err != nil {
		t.Fatal(err)
	}
	if err := store.LoadRevisions(&originPrompt); err != nil {
		t.Fatal(err)
	}
	mustCommit(t, store, originPrompt, "x", "", "")
	if err := store.TrashPrompt(originPrompt); err != nil {
		t.Fatal(err)
	}
	if err := store.RestorePrompt(originPrompt); err != nil {
		t.Fatal(err)
	}
	for _, prompt := range store.Prompts {
		if prompt.ID == originPrompt && (prompt.FolderID == nil || *prompt.FolderID != originFolder) {
			t.Fatalf("prompt did not return to original folder")
		}
	}
	if err := store.TrashPrompt(originPrompt); err != nil {
		t.Fatal(err)
	}
	if err := store.TrashFolder(originFolder); err != nil {
		t.Fatal(err)
	}
	if err := store.PurgeAllTrash(); err != nil {
		t.Fatal(err)
	}
	for _, prompt := range store.Prompts {
		if prompt.DeletedAt != nil {
			t.Fatalf("trashed prompt after purge all")
		}
	}
	if len(store.TrashedFolders) != 0 {
		t.Fatalf("trashed folders after purge all")
	}
}

func TestFolderTrashBatchKeepsChild(t *testing.T) {
	store := openTestStore(t, t.TempDir())
	parent, _ := store.AddFolder("父", nil)
	child, _ := store.AddFolder("子", &parent)
	inside, _ := store.CreateDraftPrompt(&child, "子里的提示词")
	if _, err := store.SaveDraft(inside, "子里的提示词", "x", "", nil); err != nil {
		t.Fatal(err)
	}
	if err := store.TrashFolder(child); err != nil {
		t.Fatal(err)
	}
	if err := store.TrashFolder(parent); err != nil {
		t.Fatal(err)
	}
	for _, folder := range store.TrashedFolders {
		if folder.ID == child && (folder.TrashRootID == nil || *folder.TrashRootID != child) {
			t.Fatalf("second parent deletion rewrote child batch")
		}
	}
	if err := store.RestoreFolder(child); err != nil {
		t.Fatalf("child folder must still restore alone: %v", err)
	}
	for _, folder := range store.TrashedFolders {
		if folder.ID == child {
			t.Fatalf("child folder still trashed")
		}
	}
}

func TestMergeLockAndPending(t *testing.T) {
	store := openTestStore(t, t.TempDir())
	mergePrompt := mustDraft(t, store, nil)
	mergeRoot := mustCommit(t, store, mergePrompt, "主线一", "", "主线起点")
	mergeMainTip := mustCommit(t, store, mergePrompt, "主线二", "", "主线末端")
	mainBranchID := int64(0)
	for _, branch := range store.Branches {
		if branch.OriginID == nil {
			mainBranchID = branch.ID
		}
	}
	sideBranchID, err := store.NewBranch(mergePrompt, mergeRoot, "支线")
	if err != nil {
		t.Fatal(err)
	}
	mergeStyle := domain.PlaceholderStyle{Location: 0, Length: 4, Color: "#66BB88"}
	if _, err := store.SaveDraft(mergePrompt, "支线标题", "支线内容", "支线", []domain.PlaceholderStyle{mergeStyle}); err != nil {
		t.Fatal(err)
	}
	sideTip, err := store.Commit(mergePrompt, "支线版", "支线备注", "支线详情")
	if err != nil {
		t.Fatal(err)
	}
	if revision, ok := store.revision(sideTip); !ok || revision.BranchID == nil || *revision.BranchID != sideBranchID {
		t.Fatalf("side tip branch")
	}
	if reason, _ := store.MergeEligibility(mergePrompt, sideTip, sideBranchID); reason == "" {
		t.Fatalf("merge into own branch accepted")
	}
	mergedID, err := store.Merge(mergePrompt, sideTip, mainBranchID)
	if err != nil {
		t.Fatal(err)
	}
	merged, _ := store.revision(mergedID)
	if merged.BranchID == nil || *merged.BranchID != mainBranchID {
		t.Fatalf("merge branch")
	}
	if merged.ParentID == nil || *merged.ParentID != mergeMainTip {
		t.Fatalf("merge parent")
	}
	if merged.MergedFromID == nil || *merged.MergedFromID != sideTip {
		t.Fatalf("merge source")
	}
	if merged.Body != "支线内容" || merged.Title != "支线标题" || merged.Tags != "支线" {
		t.Fatalf("merge content")
	}
	if merged.Summary != "支线备注" || merged.Details != "支线详情" ||
		!domain.SameStyles(merged.PlaceholderStyles, []domain.PlaceholderStyle{mergeStyle}) {
		t.Fatalf("merge notes and styles")
	}
	if branch, _ := store.branchByID(mainBranchID); branch.TipID == nil || *branch.TipID != mergedID {
		t.Fatalf("merge advances main tip")
	}
	if branch, _ := store.branchByID(sideBranchID); branch.TipID == nil || *branch.TipID != sideTip {
		t.Fatalf("merge keeps side tip")
	}
	if prompt, _ := store.prompt(mergePrompt); prompt.BaseID == nil || *prompt.BaseID != mergedID ||
		prompt.BranchID == nil || *prompt.BranchID != mainBranchID {
		t.Fatalf("merge moves head")
	}
	if err := store.RenameRevision(mergePrompt, mergedID, "并入版"); err != nil {
		t.Fatal(err)
	}
	if err := store.RenameRevision(mergePrompt, mergeMainTip, "并入版"); err == nil {
		t.Fatalf("duplicate revision name accepted")
	}

	if err := store.Lock(mergedID, mergePrompt); err != nil {
		t.Fatal(err)
	}
	if revision, _ := store.revision(mergedID); !revision.Locked {
		t.Fatalf("lock")
	}
	if reason, _ := store.FoldEligibility(mergePrompt, []int64{mergedID}); reason == "" {
		t.Fatalf("unexpected fold eligibility")
	}
	if _, err := store.NewBranch(mergePrompt, mergedID, "锁后分支"); err == nil {
		t.Fatalf("locked node created a branch")
	}
	if err := store.RenameRevision(mergePrompt, mergedID, "锁后改名"); err == nil {
		t.Fatalf("locked node renamed")
	}
	if err := store.Archive(mergedID, mergePrompt); err == nil {
		t.Fatalf("locked node archived")
	}
	if err := store.RemoveVersion(mergePrompt, mergedID); err == nil {
		t.Fatalf("locked node removed")
	}
	if err := store.Checkout(mergePrompt, mergedID, nil); err == nil {
		t.Fatalf("locked node checked out")
	}
	if _, err := store.Merge(mergePrompt, mergedID, sideBranchID); err == nil {
		t.Fatalf("locked node merged")
	}
	if _, err := store.SaveDraft(mergePrompt, "支线标题", "上锁后的修改", "支线", nil); err != nil {
		t.Fatal(err)
	}
	if _, err := store.Commit(mergePrompt, "", "锁后提交", ""); err == nil {
		t.Fatalf("locked base committed")
	}
	if err := store.Unlock(mergedID, mergePrompt); err != nil {
		t.Fatal(err)
	}

	if err := store.Archive(sideTip, mergePrompt); err != nil {
		t.Fatal(err)
	}
	if err := store.PurgeArchivedRevision(mergePrompt, sideTip); err != nil {
		t.Fatal(err)
	}
	if merged, _ := store.revision(mergedID); merged.MergedFromID != nil {
		t.Fatalf("merge reference not cleared")
	}
	if err := store.Checkout(mergePrompt, mergedID, nil); err != nil {
		t.Fatal(err)
	}
	if _, err := store.SaveDraft(mergePrompt, "支线标题", "并回主线后", "主线", nil); err != nil {
		t.Fatal(err)
	}
	afterMerge, err := store.Commit(mergePrompt, "", "合并后继续", "")
	if err != nil {
		t.Fatal(err)
	}
	if revision, _ := store.revision(afterMerge); revision.ParentID == nil || *revision.ParentID != mergedID {
		t.Fatalf("after merge stays on main")
	}

	receiverBranch, err := store.NewBranch(mergePrompt, mergeRoot, "接收分支")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := store.SaveDraft(mergePrompt, "支线标题", "接收分支内容", "支线", nil); err != nil {
		t.Fatal(err)
	}
	receiverTip, err := store.Commit(mergePrompt, "", "接收末端", "")
	if err != nil {
		t.Fatal(err)
	}
	crossMerge, err := store.Merge(mergePrompt, afterMerge, receiverBranch)
	if err != nil {
		t.Fatal(err)
	}
	crossNode, _ := store.revision(crossMerge)
	if crossNode.BranchID == nil || *crossNode.BranchID != receiverBranch ||
		crossNode.ParentID == nil || *crossNode.ParentID != receiverTip {
		t.Fatalf("cross branch merge position")
	}
	if crossNode.MergedFromID == nil || *crossNode.MergedFromID != afterMerge {
		t.Fatalf("cross branch merge source")
	}
}

func TestForkPointCanBeArchivedAndPurged(t *testing.T) {
	store := openTestStore(t, t.TempDir())
	forkPrompt := mustDraft(t, store, nil)
	forkRoot := mustCommit(t, store, forkPrompt, "根", "根", "")
	forkMiddle := mustCommit(t, store, forkPrompt, "中间", "中间", "")
	forkTip := mustCommit(t, store, forkPrompt, "主末", "主末", "")
	branchA, err := store.NewBranch(forkPrompt, forkMiddle, "分叉A")
	if err != nil {
		t.Fatal(err)
	}
	mustCommit(t, store, forkPrompt, "A 内容", "A", "")
	branchATip := store.Prompts[0].BaseID
	branchB, err := store.NewBranch(forkPrompt, forkMiddle, "分叉B")
	if err != nil {
		t.Fatal(err)
	}
	mustCommit(t, store, forkPrompt, "B 内容", "B", "")
	branchBTip := store.Prompts[0].BaseID

	if reason := domain.VersionRules.ArchiveEligibility(store.Graph(forkPrompt), forkMiddle); reason != "" {
		t.Fatalf("fork point should be archivable: %q", reason)
	}
	if err := store.Archive(forkMiddle, forkPrompt); err != nil {
		t.Fatal(err)
	}
	branchCount := len(store.Branches)
	if err := store.PurgeArchivedRevision(forkPrompt, forkMiddle); err != nil {
		t.Fatal(err)
	}
	if _, ok := store.revision(forkMiddle); ok {
		t.Fatalf("fork point not deleted")
	}
	for _, id := range []int64{forkTip, *branchATip, *branchBTip} {
		if revision, ok := store.revision(id); !ok || revision.ParentID == nil || *revision.ParentID != forkRoot {
			t.Fatalf("child %d not reconnected", id)
		}
	}
	for _, id := range []int64{branchA, branchB} {
		if branch, ok := store.branchByID(id); !ok || branch.OriginID == nil || *branch.OriginID != forkRoot {
			t.Fatalf("branch %d origin not reconnected", id)
		}
	}
	if len(store.Branches) != branchCount {
		t.Fatalf("purging fork deleted branches")
	}
}

func TestPendingGhostNode(t *testing.T) {
	store := openTestStore(t, t.TempDir())
	prompt := mustDraft(t, store, nil)
	if _, err := store.SaveDraft(prompt, "虚节点", "根内容", "暂存", nil); err != nil {
		t.Fatal(err)
	}
	root, err := store.Commit(prompt, "根版本", "根", "")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := store.SaveDraft(prompt, "虚节点", "主末内容", "暂存", nil); err != nil {
		t.Fatal(err)
	}
	mainTip, err := store.Commit(prompt, "主末", "主末", "")
	if err != nil {
		t.Fatal(err)
	}
	mainBranchID := int64(0)
	for _, branch := range store.Branches {
		if branch.OriginID == nil {
			mainBranchID = branch.ID
		}
	}
	pendingBranchID, err := store.NewBranch(prompt, root, "虚节点分支")
	if err != nil {
		t.Fatal(err)
	}
	loaded, _ := store.prompt(prompt)
	if loaded.BaseID == nil {
		t.Fatal("new branch did not move working base")
	}
	pendingID := *loaded.BaseID
	pendingNode, ok := store.revision(pendingID)
	if !ok || !pendingNode.Pending {
		t.Fatalf("ghost node missing")
	}
	if pendingNode.ParentID == nil || *pendingNode.ParentID != root ||
		pendingNode.BranchID == nil || *pendingNode.BranchID != pendingBranchID {
		t.Fatalf("ghost node position")
	}
	if pendingNode.Body != "根内容" || pendingNode.Title != "虚节点" {
		t.Fatalf("ghost node copied content")
	}
	if branch, _ := store.branchByID(pendingBranchID); branch.TipID == nil || *branch.TipID != pendingID {
		t.Fatalf("ghost node is branch tip")
	}

	savedPending, err := store.SaveDraft(prompt, "虚节点", "虚节点修改", "暂存", nil)
	if err != nil || savedPending == nil || *savedPending != pendingID {
		t.Fatalf("save draft pending id: %v %v", savedPending, err)
	}
	if revision, _ := store.revision(pendingID); revision.Body != "虚节点修改" || !revision.Pending {
		t.Fatalf("draft did not update ghost node in place")
	}

	graph := store.Graph(prompt)
	if domain.VersionRules.NewBranchEligibility(graph, pendingID) == "" {
		t.Fatalf("ghost node allowed to branch")
	}
	if reason := domain.VersionRules.LockEligibility(graph, pendingID); reason != "暂存节点不能上锁，请先提交" {
		t.Fatalf("ghost lock reason = %q", reason)
	}
	if domain.VersionRules.ArchiveEligibility(graph, pendingID) == "" {
		t.Fatalf("ghost node archivable")
	}
	if domain.VersionRules.RemoveEligibility(graph, &pendingID) == "" {
		t.Fatalf("ghost node removable")
	}
	if domain.VersionRules.MergeEligibility(graph, pendingID, mainBranchID) == "" {
		t.Fatalf("ghost node merge source")
	}

	solidifiedID, err := store.Commit(prompt, "虚节点提交", "转正", "提交后变实")
	if err != nil {
		t.Fatal(err)
	}
	if solidifiedID != pendingID {
		t.Fatalf("solidify changed id")
	}
	solidified, _ := store.revision(pendingID)
	if solidified.Pending || solidified.VersionName != "虚节点提交" ||
		solidified.Summary != "转正" || solidified.Details != "提交后变实" {
		t.Fatalf("solidify content")
	}
	if branch, _ := store.branchByID(pendingBranchID); branch.TipID == nil || *branch.TipID != pendingID {
		t.Fatalf("solidified tip")
	}
	afterSolid := mustCommit(t, store, prompt, "转正后继续", "继续", "继续")
	if revision, _ := store.revision(afterSolid); revision.ParentID == nil || *revision.ParentID != pendingID {
		t.Fatalf("commit after solidify")
	}

	branchesBefore := len(store.Branches)
	if _, err := store.NewBranch(prompt, pendingID, "待放弃分支"); err != nil {
		t.Fatal(err)
	}
	loaded, _ = store.prompt(prompt)
	discardID := *loaded.BaseID
	if revision, _ := store.revision(discardID); !revision.Pending {
		t.Fatalf("second ghost node missing")
	}
	returnID, err := store.DiscardPending(prompt, discardID)
	if err != nil {
		t.Fatal(err)
	}
	if _, ok := store.revision(discardID); ok {
		t.Fatalf("discard kept ghost node")
	}
	if len(store.Branches) != branchesBefore {
		t.Fatalf("discard did not delete empty branch: %d vs %d", len(store.Branches), branchesBefore)
	}
	if returnID != afterSolid {
		t.Fatalf("discard return id = %d, want %d", returnID, afterSolid)
	}

	columns := []string{}
	rows, err := store.Database().Query("PRAGMA table_info(revisions)")
	if err != nil {
		t.Fatal(err)
	}
	for rows.Next() {
		var cid int
		var name, columnType string
		var notNull, pk int
		var defaultValue sql.NullString
		if err := rows.Scan(&cid, &name, &columnType, &notNull, &defaultValue, &pk); err != nil {
			t.Fatal(err)
		}
		columns = append(columns, name)
	}
	rows.Close()
	for _, want := range []string{"locked", "merged_from_id", "pending"} {
		found := false
		for _, column := range columns {
			if column == want {
				found = true
			}
		}
		if !found {
			t.Fatalf("missing column %s", want)
		}
	}
	version, err := store.Database().QueryInt("PRAGMA user_version")
	if err != nil {
		t.Fatal(err)
	}
	if version != 15 {
		t.Fatalf("schema version = %d", version)
	}
	_ = mainTip
}

func TestRootCannotBeArchived(t *testing.T) {
	store := openTestStore(t, t.TempDir())
	prompt := mustDraft(t, store, nil)
	first := mustCommit(t, store, prompt, "第一版", "v1", "初稿")
	if err := store.Archive(first, prompt); err == nil {
		t.Fatalf("first version must not become gray")
	}
	mustCommit(t, store, prompt, "第二版", "v2", "再提交")
	roots := 0
	for _, revision := range store.Revisions {
		if revision.ParentID == nil {
			roots++
		}
	}
	if roots != 1 {
		t.Fatalf("root count = %d", roots)
	}
}

func TestOldDatabaseMigration(t *testing.T) {
	dir := t.TempDir()
	oldURL := filepath.Join(dir, "old.sqlite")
	handle, err := sql.Open("sqlite", oldURL)
	if err != nil {
		t.Fatal(err)
	}
	_, err = handle.Exec(`CREATE TABLE folders (id INTEGER PRIMARY KEY, parent_id INTEGER, name TEXT NOT NULL);
		CREATE TABLE prompts (id INTEGER PRIMARY KEY, folder_id INTEGER);
		CREATE TABLE revisions (id INTEGER PRIMARY KEY, prompt_id INTEGER NOT NULL, number INTEGER NOT NULL,
			title TEXT NOT NULL, body TEXT NOT NULL, tags TEXT NOT NULL DEFAULT '', created_at REAL NOT NULL,
			UNIQUE(prompt_id, number));
		INSERT INTO prompts(id) VALUES (1);
		INSERT INTO revisions(prompt_id,number,title,body,tags,created_at) VALUES
			(1,1,'旧标题','旧内容','',1),(1,2,'旧标题','新内容','',2);`)
	if err != nil {
		t.Fatal(err)
	}
	handle.Close()

	store, err := OpenStore(oldURL, false)
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	if err := store.LoadRevisions(int64Ptr(1)); err != nil {
		t.Fatal(err)
	}
	if len(store.Revisions) != 2 || store.Revisions[0].ParentID == nil ||
		*store.Revisions[0].ParentID != store.Revisions[1].ID {
		t.Fatalf("migration history")
	}
	if len(store.Prompts) != 1 || store.Prompts[0].Body != "新内容" ||
		len(store.Branches) != 1 || store.Branches[0].Name != "main" {
		t.Fatalf("migration draft and branch")
	}
	files, _ := os.ReadDir(dir)
	backupFound := false
	for _, file := range files {
		if strings.HasPrefix(file.Name(), "prompts.pre-v2-") {
			backupFound = true
		}
	}
	if !backupFound {
		t.Fatalf("migration backup missing: %v", fileNames(files))
	}
	version, _ := store.Database().QueryInt("PRAGMA user_version")
	if version != 15 {
		t.Fatalf("old fixture version = %d", version)
	}
}

func TestMigrationWithNumberHoles(t *testing.T) {
	dir := t.TempDir()
	oldURL := filepath.Join(dir, "old.sqlite")
	handle, err := sql.Open("sqlite", oldURL)
	if err != nil {
		t.Fatal(err)
	}
	_, err = handle.Exec(`CREATE TABLE folders (id INTEGER PRIMARY KEY, parent_id INTEGER, name TEXT NOT NULL);
		CREATE TABLE prompts (id INTEGER PRIMARY KEY, folder_id INTEGER);
		CREATE TABLE revisions (id INTEGER PRIMARY KEY, prompt_id INTEGER NOT NULL, number INTEGER NOT NULL,
			title TEXT NOT NULL, body TEXT NOT NULL, tags TEXT NOT NULL DEFAULT '', created_at REAL NOT NULL,
			UNIQUE(prompt_id, number));
		INSERT INTO prompts(id) VALUES (1);
		INSERT INTO revisions(prompt_id,number,title,body,tags,created_at) VALUES
			(1,1,'旧','一','',1),(1,3,'旧','三','',2);`)
	if err != nil {
		t.Fatal(err)
	}
	handle.Close()
	store, err := OpenStore(oldURL, false)
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	if _, err := store.SaveDraft(1, "旧", "新的内容", "", nil); err != nil {
		t.Fatal(err)
	}
	if _, err := store.Commit(1, "v4", "继续", ""); err != nil {
		t.Fatalf("commit after holes migration: %v", err)
	}
}

func TestSnapshotAndReopen(t *testing.T) {
	dir := t.TempDir()
	store := openTestStore(t, dir)
	prompt := mustDraft(t, store, nil)
	mustCommit(t, store, prompt, "内容", "v1", "")
	snapshotDir := filepath.Join(dir, "snapshot")
	if err := os.MkdirAll(snapshotDir, 0o755); err != nil {
		t.Fatal(err)
	}
	snapshotURL := filepath.Join(snapshotDir, "prompts.sqlite")
	if err := store.Snapshot(snapshotURL); err != nil {
		t.Fatal(err)
	}
	snapshotStore, err := OpenStore(snapshotURL, false)
	if err != nil {
		t.Fatal(err)
	}
	defer snapshotStore.Close()
	if len(snapshotStore.Prompts) != len(store.Prompts) {
		t.Fatalf("snapshot prompt count")
	}
	version, _ := snapshotStore.Database().QueryInt("PRAGMA user_version")
	if version != 15 {
		t.Fatalf("snapshot version = %d", version)
	}

	// Overwriting an existing target must replace content and clean stale WAL.
	targetDir := filepath.Join(dir, "existing")
	_ = os.MkdirAll(targetDir, 0o755)
	target := filepath.Join(targetDir, "prompts.sqlite")
	stale, err := OpenStore(target, false)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := stale.CreateDraftPrompt(nil, "旧目标"); err != nil {
		t.Fatal(err)
	}
	stale.Close()
	if err := store.Snapshot(target); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(target + "-wal"); err == nil {
		t.Fatalf("stale WAL left after snapshot")
	}
	entries, _ := os.ReadDir(targetDir)
	for _, entry := range entries {
		if strings.HasPrefix(entry.Name(), ".backup-") {
			t.Fatalf("backup temp file left: %s", entry.Name())
		}
	}
	reopened, err := OpenStore(target, false)
	if err != nil {
		t.Fatal(err)
	}
	defer reopened.Close()
	if len(reopened.Prompts) != 1 || reopened.Prompts[0].Title != "标题" {
		t.Fatalf("snapshot overwrite content = %+v", reopened.Prompts)
	}
}

func TestStylesAndCrossPromptPendingSave(t *testing.T) {
	store := openTestStore(t, t.TempDir())
	tokenPrompt := mustDraft(t, store, nil)
	token := "访问【网页网址】"
	style := domain.PlaceholderStyle{Location: 2, Length: 6, Color: "#5DADE2"}
	if _, err := store.SaveDraft(tokenPrompt, "占位符", token, "测试", []domain.PlaceholderStyle{style}); err != nil {
		t.Fatal(err)
	}
	root, err := store.Commit(tokenPrompt, "", "", "")
	if err != nil {
		t.Fatal(err)
	}
	if !domain.SameStyles(store.Revisions[0].PlaceholderStyles, []domain.PlaceholderStyle{style}) {
		t.Fatalf("placeholder style in commit")
	}
	if _, err := store.SaveDraft(tokenPrompt, "占位符", "临时修改", "测试", nil); err != nil {
		t.Fatal(err)
	}
	if err := store.Checkout(tokenPrompt, root, nil); err != nil {
		t.Fatal(err)
	}
	prompt, _ := store.prompt(tokenPrompt)
	if prompt.Body != token || !domain.SameStyles(prompt.PlaceholderStyles, []domain.PlaceholderStyle{style}) {
		t.Fatalf("placeholder style restored")
	}
	if _, err := store.SaveDraft(tokenPrompt, "占位符", token, "测试",
		[]domain.PlaceholderStyle{{Location: 2, Length: 6, Color: "#E87686"}}); err != nil {
		t.Fatal(err)
	}
	second, err := store.Commit(tokenPrompt, "", "改变占位符颜色", "")
	if err != nil {
		t.Fatalf("color-only change should commit: %v", err)
	}
	if err := store.RemoveVersion(tokenPrompt, second); err != nil {
		t.Fatal(err)
	}
	if revision, _ := store.revision(second); !revision.Archived {
		t.Fatalf("removed tip not gray")
	}
	if branch, _ := store.branchByID(*mustRevision(t, store, root).BranchID); branch.TipID == nil || *branch.TipID != root {
		t.Fatalf("removed tip did not move branch tip")
	}
	if err := store.Unarchive(second, tokenPrompt); err != nil {
		t.Fatal(err)
	}

	// Cross-prompt pending save: the ghost node content follows its draft even
	// when another prompt's graph is loaded.
	promptA := mustDraft(t, store, nil)
	mustCommit(t, store, promptA, "第一版", "v1", "初稿")
	if _, err := store.NewBranch(promptA, store.Revisions[0].ID, "试验"); err != nil {
		t.Fatal(err)
	}
	promptB := mustDraft(t, store, nil)
	if err := store.LoadRevisions(&promptB); err != nil {
		t.Fatal(err)
	}
	if _, err := store.SaveDraft(promptA, "A", "改过的内容", "", nil); err != nil {
		t.Fatal(err)
	}
	if err := store.LoadRevisions(&promptA); err != nil {
		t.Fatal(err)
	}
	found := false
	for _, revision := range store.Revisions {
		if revision.Pending && revision.Body == "改过的内容" {
			found = true
		}
	}
	if !found {
		t.Fatalf("ghost node did not follow cross-prompt save")
	}
}

func mustRevision(t *testing.T, store *Store, id int64) domain.Revision {
	t.Helper()
	revision, ok := store.revision(id)
	if !ok {
		t.Fatalf("revision %d missing", id)
	}
	return revision
}

func TestSeedData(t *testing.T) {
	dir := t.TempDir()
	seedURL := filepath.Join(dir, "prompts.sqlite")
	seeded, err := OpenStore(seedURL, true)
	if err != nil {
		t.Fatal(err)
	}
	if len(seeded.Folders) == 0 || seeded.Folders[0].Name != "示例" {
		found := false
		for _, folder := range seeded.Folders {
			if folder.Name == "示例" {
				found = true
			}
		}
		if !found {
			t.Fatalf("seed folder missing")
		}
	}
	if len(seeded.Prompts) != 2 {
		t.Fatalf("seed prompts = %d", len(seeded.Prompts))
	}
	var weekly *domain.Prompt
	for i := range seeded.Prompts {
		if seeded.Prompts[i].Title == "周报生成" {
			weekly = &seeded.Prompts[i]
		}
	}
	if weekly == nil {
		t.Fatalf("weekly example missing")
	}
	if err := seeded.LoadRevisions(&weekly.ID); err != nil {
		t.Fatal(err)
	}
	if len(seeded.Revisions) != 15 {
		t.Fatalf("weekly revisions = %d", len(seeded.Revisions))
	}
	if len(seeded.Branches) != 4 {
		t.Fatalf("weekly branches = %d", len(seeded.Branches))
	}
	if len(seeded.FoldGroups) != 2 {
		t.Fatalf("weekly fold groups = %d", len(seeded.FoldGroups))
	}
	hasArchived, hasMerged, hasLocked := false, false, false
	for _, revision := range seeded.Revisions {
		if revision.Archived {
			hasArchived = true
		}
		if revision.MergedFromID != nil {
			hasMerged = true
		}
		if revision.Locked {
			hasLocked = true
		}
	}
	if !hasArchived || !hasMerged || !hasLocked {
		t.Fatalf("seed flags archived=%v merged=%v locked=%v", hasArchived, hasMerged, hasLocked)
	}
	for _, revision := range seeded.Revisions {
		if revision.Pending {
			t.Fatalf("seed has pending node")
		}
	}
	for _, group := range seeded.FoldGroups {
		members := 0
		firstNumber, lastNumber := 0, 0
		for _, revision := range seeded.Revisions {
			if revision.ID == group.FirstID {
				firstNumber = revision.Number
			}
			if revision.ID == group.LastID {
				lastNumber = revision.Number
			}
		}
		for _, revision := range seeded.Revisions {
			if revision.BranchID != nil && *revision.BranchID == group.BranchID &&
				revision.Number >= firstNumber && revision.Number <= lastNumber {
				members++
			}
		}
		if members != group.Count {
			t.Fatalf("fold group count %d, members %d", group.Count, members)
		}
	}
	// No two nodes on one branch may share a depth.
	byID := map[int64]domain.Revision{}
	for _, revision := range seeded.Revisions {
		byID[revision.ID] = revision
	}
	depthOf := func(revision domain.Revision) int {
		depth := 0
		cursor := revision.ParentID
		for cursor != nil {
			parent, ok := byID[*cursor]
			if !ok {
				break
			}
			depth++
			cursor = parent.ParentID
		}
		return depth
	}
	occupied := map[string]string{}
	for _, revision := range seeded.Revisions {
		key := itoa(int(derefInt(revision.BranchID))) + "-" + itoa(depthOf(revision))
		if other, exists := occupied[key]; exists {
			t.Fatalf("two nodes share branch+depth: %s and %s", revision.VersionName, other)
		}
		occupied[key] = revision.VersionName
	}
	for _, branch := range seeded.Branches {
		if branch.TipID == nil {
			t.Fatalf("branch without tip")
		}
		tip, ok := byID[*branch.TipID]
		if !ok || tip.Archived {
			t.Fatalf("branch tip is not an active node")
		}
	}
	if !strings.Contains(weekly.Body, "【姓名") {
		t.Fatalf("weekly body has no placeholder")
	}

	board, err := seeded.LoadWorkbench()
	if err != nil {
		t.Fatal(err)
	}
	if len(board.Cards) != 2 {
		t.Fatalf("seed workbench cards = %d", len(board.Cards))
	}
	for _, prompt := range seeded.Prompts {
		if err := seeded.TrashPrompt(prompt.ID); err != nil {
			t.Fatal(err)
		}
	}
	if err := seeded.PurgeAllTrash(); err != nil {
		t.Fatal(err)
	}
	if len(seeded.Prompts) != 0 {
		t.Fatalf("seed prompts could not be deleted")
	}
	seeded.Close()
	reopened, err := OpenStore(seedURL, true)
	if err != nil {
		t.Fatal(err)
	}
	defer reopened.Close()
	if len(reopened.Prompts) != 0 {
		t.Fatalf("deleted examples came back")
	}
}

func TestJSONRoundTripsAndIntegrity(t *testing.T) {
	store := openTestStore(t, t.TempDir())
	prompt := mustDraft(t, store, nil)
	mustCommit(t, store, prompt, "x", "", "")
	integrity, err := store.IntegrityCheck()
	if err != nil || integrity != "ok" {
		t.Fatalf("integrity = %q %v", integrity, err)
	}
	problems, err := store.ForeignKeyCheck()
	if err != nil || len(problems) != 0 {
		t.Fatalf("foreign key problems = %v %v", problems, err)
	}

	// Workbench JSON must keep the macOS keys exactly.
	board := domain.NewWorkbenchState()
	cardID := board.Add("")
	board.Edit(cardID, "【网址】", []domain.PlaceholderStyle{{Location: 0, Length: 4, Color: "#5DADE2"}})
	if err := store.SaveWorkbench(board); err != nil {
		t.Fatal(err)
	}
	data, _, err := store.WorkbenchJSON()
	if err != nil {
		t.Fatal(err)
	}
	var raw map[string]any
	if err := json.Unmarshal([]byte(data), &raw); err != nil {
		t.Fatal(err)
	}
	if _, ok := raw["cards"]; !ok {
		t.Fatalf("workbench has no cards key: %s", data)
	}
	cards := raw["cards"].([]any)
	card := cards[0].(map[string]any)
	for _, key := range []string{"id", "name", "color", "body", "styles", "collapsed"} {
		if _, ok := card[key]; !ok {
			t.Fatalf("card missing key %s: %s", key, data)
		}
	}
	if _, ok := card["sourceID"]; !ok {
		t.Fatalf("card missing sourceID: %s", data)
	}
}

func fileNames(entries []os.DirEntry) []string {
	out := []string{}
	for _, entry := range entries {
		out = append(out, entry.Name())
	}
	return out
}

func int64Ptr(value int64) *int64 { return &value }

func itoa(value int) string {
	if value == 0 {
		return "0"
	}
	negative := value < 0
	if negative {
		value = -value
	}
	digits := ""
	for value > 0 {
		digits = string(rune('0'+value%10)) + digits
		value /= 10
	}
	if negative {
		return "-" + digits
	}
	return digits
}

func TestSchemaVersionInspectionIsReadOnly(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "fixture with space")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(dir, "prompts.sqlite")
	store, err := OpenStore(path, true)
	if err != nil {
		t.Fatal(err)
	}
	if err := store.Close(); err != nil {
		t.Fatal(err)
	}
	// Closing the last connection normally checkpoints and removes WAL, but
	// some platforms keep the file; delete leftovers so the test measures what
	// the inspection itself creates.
	_ = os.Remove(path + "-wal")
	_ = os.Remove(path + "-shm")
	version, err := SchemaVersion(path)
	if err != nil {
		t.Fatalf("schema version: %v", err)
	}
	if version != 15 {
		t.Fatalf("version = %d", version)
	}
	// Inspecting must not change data or schema.
	after, err := OpenStore(path, false)
	if err != nil {
		t.Fatalf("reopen after inspection: %v", err)
	}
	defer after.Close()
	if len(after.Prompts) != 2 {
		t.Fatalf("inspection changed prompt count: %d", len(after.Prompts))
	}
	afterVersion, err := after.Database().QueryInt("PRAGMA user_version")
	if err != nil || afterVersion != 15 {
		t.Fatalf("inspection changed user_version: %d %v", afterVersion, err)
	}
}
